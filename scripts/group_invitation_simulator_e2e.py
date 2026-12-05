"""Exercise encrypted group delivery between two isolated iPhone Simulators."""
from __future__ import annotations

import json
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path
from uuid import UUID, uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.notification_response_e2e import (
    BUNDLE,
    FIXTURE,
    checked_step,
    terminate,
    worker_port,
)
from scripts.simulator_audio import SimulatorAudioPin
from scripts.test_lifecycle import (
    IPHONE_DEVICE_TYPE,
    SimulatorLease,
    exclusive_run,
    latest_runtime,
    process_snapshot,
    simulator_resource_root,
    stop_process_tree,
)
from scripts.validate import (
    ROOT,
    Runner,
    record_unchanged_inputs,
    snapshot,
    verify_node,
)
from scripts.xcode_paths import (
    scheme_configuration,
    select_test_run,
    xcode_build_settings,
)

SCHEME = 'RideIntercom'
TEST = 'RideIntercomUITests/BackgroundCallLifecycleUITests/testStartSavedTrialGroupMuted'


def boot(runner: Runner, lease: SimulatorLease, label: str, runtime: str, device_type: str) -> str:
    if not lease.cleanup(label + '-previous'):
        raise RuntimeError('Previous owned Simulator could not be recovered')
    lease.reserve('RideCom Group ' + label + ' ' + uuid4().hex[:8])
    device = lease.create_reserved(runtime, device_type)
    checked_step(runner, label + '-boot', ['xcrun', 'simctl', 'boot', device])
    checked_step(runner, label + '-ready', ['xcrun', 'simctl', 'bootstatus', device, '-b'], timeout=180)
    return device


def install_fixture(runner: Runner, device: str, label: str, fixture: Path, app: Path) -> None:
    checked_step(runner, label + '-install', ['xcrun', 'simctl', 'install', device, str(app)])
    checked_step(runner, label + '-container', ['xcrun', 'simctl', 'get_app_container', device, BUNDLE, 'data'])
    container = Path((runner.out / f'{label}-container.log').read_text().strip()).resolve()
    if device.casefold() not in {part.casefold() for part in container.parts}:
        raise RuntimeError('The fixture container is outside the owned Simulator')
    documents = (container / 'Documents').resolve()
    if not documents.is_relative_to(container):
        raise RuntimeError('Unexpected fixture location')
    documents.mkdir(exist_ok=True)
    descriptor = os.open(documents / 'group-invitation-worker-fixture.json', os.O_CREAT | os.O_WRONLY | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, 'wb') as destination, fixture.open('rb') as source:
        shutil.copyfileobj(source, destination)
    checked_step(runner, label + '-microphone', ['xcrun', 'simctl', 'privacy', device, 'grant', 'microphone', BUNDLE])


def prepare_receiver_test(runner: Runner, receiver: str, group_id: UUID, stack: ExitStack) -> tuple[Path, Path]:
    destination = 'platform=iOS Simulator,id=' + receiver
    configuration = scheme_configuration(ROOT, SCHEME)
    settings = xcode_build_settings(ROOT, SCHEME, destination, configuration)
    namespace = settings['RIDEINTERCOM_STORAGE_NAMESPACE']
    if settings['PLATFORM_NAME'] != 'iphonesimulator' or not namespace.startswith('RideIntercom.Validation.'):
        raise RuntimeError('Expected an isolated Simulator test host')
    checked_step(runner, 'build', ['xcodebuild', 'build-for-testing', '-project', 'RideIntercom.xcodeproj',
                                  '-scheme', SCHEME, '-destination', destination], timeout=600)
    source = select_test_run(settings, SCHEME)
    if source is None:
        raise RuntimeError('The shared scheme did not generate a test definition')
    data = plistlib.loads(source.read_bytes())
    target = next(t for config in data['TestConfigurations'] for t in config['TestTargets']
                  if t['BlueprintName'] == 'RideIntercomUITests')
    target.setdefault('EnvironmentVariables', {})['RIDEINTERCOM_SIMULATOR_RECEIVE_GROUP_ID'] = str(group_id)
    plan = source.parent / ('group-invitation-' + uuid4().hex + '.xctestrun')
    with plan.open('xb') as output:
        plistlib.dump(data, output)
    stack.callback(plan.unlink, missing_ok=True)
    if not runner.check_test_host('host-preflight', plan, namespace):
        raise RuntimeError('The test host failed validation isolation checks')
    return plan, Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME']


def launch_sender(runner: Runner, sender: str) -> None:
    env = os.environ | {
        'SIMCTL_CHILD_RIDEINTERCOM_LOCAL_TESTING': '1',
        'SIMCTL_CHILD_RIDEINTERCOM_ACCOUNT_FIXTURE': 'signed-in',
        'SIMCTL_CHILD_RIDEINTERCOM_GROUP_INVITATION_FIXTURE': '1',
        'SIMCTL_CHILD_RIDEINTERCOM_INTERFACE_FIXTURE': 'standard',
    }
    output, errors = runner.out / 'sender.stdout', runner.out / 'sender.stderr'
    if not runner.run('sender-launch', ['xcrun', 'simctl', 'launch', f'--stdout={output}', f'--stderr={errors}',
                                        sender, BUNDLE], env=env, timeout=30):
        raise RuntimeError('The sender did not launch')
    start = time.monotonic()
    while time.monotonic() < start + 35:
        if output.is_file() and 'RIDE_SIMULATOR_GROUP_QUEUED' in output.read_text(errors='replace').splitlines():
            runner.record('encrypted-group-queued', [], 'passed', 0, start)
            return
        time.sleep(0.25)
    raise RuntimeError('The sender did not confirm a queued invitation')


def run_group_trial(runner: Runner, sender: str, receiver: str, stack: ExitStack) -> None:
    work = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix='ridecom-group-trial-')))
    log = stack.enter_context((runner.out / 'worker.log').open('wb'))
    state = work / 'port.json'
    worker = subprocess.Popen(['node', 'server/test/group-delivery-app-bridge.mjs', str(state),
                               '--simulator-notifications'], stdout=log, stderr=subprocess.STDOUT,
                              start_new_session=True)
    stack.callback(stop_process_tree, worker, process_snapshot().get(worker.pid))
    port = worker_port(worker, state)
    checked_step(runner, 'accounts', ['node', FIXTURE, 'prepare-group', port, str(work)])
    fixtures = work / 'group-invitation'
    receiving = fixtures / 'receiver.local.json'
    sending = fixtures / 'sender.local.json'
    receiver_input = json.loads(receiving.read_text())
    sender_input = json.loads(sending.read_text())
    group_id = UUID(receiver_input['groupID'])
    if UUID(sender_input['groupID']) != group_id:
        raise RuntimeError('The two fixtures must use the same trial group UUID')
    plan, app = prepare_receiver_test(runner, receiver, group_id, stack)
    install_fixture(runner, receiver, 'receiver', receiving, app)
    install_fixture(runner, sender, 'sender', sending, app)
    launch_sender(runner, sender)
    checked_step(runner, 'receiver-ui', ['xcodebuild', 'test-without-building', '-xctestrun', str(plan),
                 '-destination', 'platform=iOS Simulator,id=' + receiver, '-parallel-testing-enabled', 'NO',
                 '-only-testing:' + TEST], timeout=180)
    if 'RIDE_INSTALLED_GROUP_CALL_MUTED' not in (runner.out / 'receiver-ui.log').read_text().splitlines():
        raise RuntimeError('The receiver did not confirm that the delivered group call was muted')
    runner.record('delivered-group-call-muted', [], 'passed', 0, time.monotonic())
    secrets = [sender_input['groupSending']['capability'], 'rideintercom://join?token=']
    for value in (sender_input, receiver_input):
        secrets.extend((value['local']['rawKey'], value['local']['credential']['accessToken']))
    for name in ('worker.log', 'accounts.log', 'sender.stdout', 'sender.stderr', 'receiver-ui.log'):
        if any(secret in (runner.out / name).read_text(errors='replace') for secret in secrets):
            raise RuntimeError('A fixture credential or invitation URL entered the test output')
    runner.record('group-test-output', [], 'passed', 0, time.monotonic())


def main() -> int:
    os.chdir(ROOT)
    os.environ.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    verify_node()
    validation = ROOT / '.validation'
    validation.mkdir(exist_ok=True)
    runner = Runner(Path(tempfile.mkdtemp(prefix='simulator-group-delivery-', dir=validation)))
    snapshot(runner.out)
    resources = simulator_resource_root()
    try:
        with exclusive_run(resources / 'run.lock'), ExitStack() as devices, ExitStack() as audio:
            checked_step(runner, 'runtimes', ['xcrun', 'simctl', 'list', 'runtimes', '-j'])
            runtimes = json.loads((runner.out / 'runtimes.log').read_text())['runtimes']
            device_type = os.environ.get('SIMULATOR_DEVICE_TYPE', IPHONE_DEVICE_TYPE)
            runtime = os.environ.get('SIMULATOR_RUNTIME') or latest_runtime(runtimes, 'iOS', device_type)
            current = {}
            for label in ('sender', 'receiver'):
                lease = SimulatorLease(runner, resources / f'group-trial-{label}.json', stage='group-' + label)
                devices.callback(lease.cleanup, label + '-final')
                current[label] = boot(runner, lease, label, runtime, device_type)
                pin = SimulatorAudioPin(current[label])
                audio.callback(pin.restore)
                pin.pin()
            with ExitStack() as processes:
                run_group_trial(runner, current['sender'], current['receiver'], processes)
    except (OSError, RuntimeError, ValueError, KeyError, StopIteration, subprocess.SubprocessError) as error:
        runner.record('group-invitation-run', [], 'failed', 1, time.monotonic(), type(error).__name__)
    record_unchanged_inputs(runner)
    print(f'Results: {runner.out / "results.tsv"}')
    return runner.exit_code


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, terminate)
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
