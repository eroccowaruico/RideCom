"""Verify that an isolated trial returns to mute after losing its XCTest runner."""
from __future__ import annotations

import argparse
import json
import multiprocessing
import os
import plistlib
import signal
import socket
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable
from contextlib import ExitStack
from pathlib import Path
from typing import TypedDict, TypeVar
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.audio_e2e import (
    DUPLEX_TEST,
    build_audio_host,
    configure_test_run,
    request_mac_transmission,
    scenarios,
    verify_mac_controller_loss,
)
from scripts.diagnostics_audio_e2e import check_endpoint, start_endpoint
from scripts.diagnostics_audio_e2e import wait_for as wait_for_test_log
from scripts.group_invitation_simulator_e2e import boot
from scripts.notification_response_e2e import BUNDLE, checked_step, terminate
from scripts.prepare_installed_call_trial import RUNNER_ID, TRANSMIT_SELECTOR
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
from scripts.validate import ROOT, Runner, record_unchanged_inputs, snapshot
from scripts.xcode_paths import (
    scheme_configuration,
    select_test_run,
    xcode_build_settings,
)

SCHEME = 'RideIntercom'
TEST = 'RideIntercomUITests/BackgroundCallLifecycleUITests/testTransmitInIsolatedTrialGroup'
T = TypeVar('T')


class CallSample(TypedDict):
    processInstance: str
    processID: int
    connectionInstance: str
    muted: bool
    audioReady: bool
    testRunnerPresent: bool
    recordedAt: float
    uptime: float
    availableRoutes: list[str]
    authenticatedPeers: int


def instance(sample: CallSample) -> tuple[str, int, str]:
    return sample['processInstance'], sample['processID'], sample['connectionInstance']


def wait_for(read: Callable[[], T | None], timeout: float, message: str) -> T:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = read()
        if value is not None:
            return value
        time.sleep(0.15)
    raise RuntimeError(message)


def prepare_test(runner: Runner, device: str, stack: ExitStack, group: str | None = None,
                 *, installed_sender: bool = False) -> Path:
    destination = 'platform=iOS Simulator,id=' + device
    settings = xcode_build_settings(ROOT, SCHEME, destination, scheme_configuration(ROOT, SCHEME))
    namespace = settings['RIDEINTERCOM_STORAGE_NAMESPACE']
    if settings['PLATFORM_NAME'] != 'iphonesimulator' or not namespace.startswith('RideIntercom.Validation.'):
        raise RuntimeError('The test requires an isolated Simulator host')
    checked_step(runner, 'build', ['xcodebuild', 'build-for-testing', '-project', 'RideIntercom.xcodeproj',
                                  '-scheme', SCHEME, '-destination', destination], timeout=600)
    source = select_test_run(settings, SCHEME)
    if source is None:
        raise RuntimeError('The shared scheme did not generate a test definition')
    data = plistlib.loads(source.read_bytes())
    target = next(t for config in data['TestConfigurations'] for t in config['TestTargets']
                  if t['BlueprintName'] == 'RideIntercomUITests')
    target.setdefault('EnvironmentVariables', {})['RIDEINTERCOM_TRIAL_RUNNER_LOSS'] = '1'
    if group is not None:
        target['EnvironmentVariables']['RIDEINTERCOM_TRIAL_RUNNER_GROUP'] = group
    if installed_sender:
        target['EnvironmentVariables'].update(RIDEINTERCOM_INSTALLED_TRIAL_TRANSMIT='1',
                                              RIDEINTERCOM_INSTALLED_TRIAL_ID=str(group))
    plan = source.parent / ('trial-runner-loss-' + uuid4().hex + '.xctestrun')
    with plan.open('xb') as output:
        plistlib.dump(data, output)
    stack.callback(plan.unlink, missing_ok=True)
    if not runner.check_test_host('host-preflight', plan, namespace):
        raise RuntimeError('The generated host failed isolation checks')
    app = Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME']
    checked_step(runner, 'install', ['xcrun', 'simctl', 'install', device, str(app)])
    checked_step(runner, 'microphone', ['xcrun', 'simctl', 'privacy', device, 'grant', 'microphone', BUNDLE])
    return plan


def app_temporary_directory(device: str) -> Path:
    result = subprocess.run(['xcrun', 'simctl', 'get_app_container', device, BUNDLE, 'data'],
                            check=True, capture_output=True, timeout=20)
    container = Path(os.fsdecode(result.stdout).strip()).resolve(strict=True)
    if device.casefold() not in {part.casefold() for part in container.parts}:
        raise RuntimeError('The observation is outside the owned Simulator')
    return container / 'tmp'


def verify_installed_refusal(runner: Runner, device: str, plan: Path, stack: ExitStack,
                            records: Callable[[], list[CallSample]]) -> None:
    samples = records()
    if not samples or not samples[-1]['muted']:
        raise RuntimeError('The isolated sender must already be muted for the refusal trial')
    before = samples[-1]
    data = plistlib.loads(plan.read_bytes())
    target = next(target for config in data['TestConfigurations'] for target in config['TestTargets']
                  if target['BlueprintName'] == 'RideIntercomUITests')
    target['EnvironmentVariables']['RIDEINTERCOM_INSTALLED_TRIAL_ID'] = str(uuid4())
    refusal_plan = plan.with_name('trial-sender-refusal-' + uuid4().hex + '.xctestrun')
    with refusal_plan.open('xb') as output:
        plistlib.dump(data, output)
    stack.callback(refusal_plan.unlink, missing_ok=True)
    started = time.monotonic()
    with (runner.out / 'installed-refusal.log').open('wb') as output:
        result = subprocess.run(['xcodebuild', 'test-without-building', '-xctestrun', str(refusal_plan),
                                 '-destination', 'platform=iOS Simulator,id=' + device,
                                 '-parallel-testing-enabled', 'NO',
                                 '-only-testing:RideIntercomUITests/' + TRANSMIT_SELECTOR],
                                stdout=output, stderr=subprocess.STDOUT, timeout=60, check=False)
    log = (runner.out / 'installed-refusal.log').read_text(errors='replace')
    after = [sample for sample in records() if sample['uptime'] > before['uptime']]
    passed = (result.returncode == 65 and 'The trial audio gate is not active for the requested group' in log
              and 'RIDE_INSTALLED_TRIAL_TRANSMISSION_STARTED' not in log
              and bool(after) and all(sample['muted'] and instance(sample) == instance(before) for sample in after))
    runner.record('installed-sender-wrong-group-refused', [], 'passed' if passed else 'failed', int(not passed),
                  started, 'Expected no transmission and the same muted call after a different trial UUID.')
    if not passed:
        raise RuntimeError('The installed trial did not safely refuse the other group')


def observe_runner_loss(runner: Runner, device: str, plan: Path, stack: ExitStack,
                        paired: tuple[str, Path] | None = None, webrtc_port: int | None = None,
                        *, installed_sender: bool = False) -> None:
    temporary = app_temporary_directory(device)
    observation = temporary / 'background-call-standard-open.json'
    env = os.environ | {
        'SIMCTL_CHILD_RIDEINTERCOM_LOCAL_TESTING': '1',
        'SIMCTL_CHILD_RIDEINTERCOM_ACCOUNT_FIXTURE': 'signed-in',
        'SIMCTL_CHILD_RIDEINTERCOM_INTERFACE_FIXTURE': 'standard',
        'SIMCTL_CHILD_RIDEINTERCOM_BACKGROUND_OBSERVATION': '1',
        'SIMCTL_CHILD_RIDEINTERCOM_TRIAL_TRANSMISSION_DEADLINE': '1',
    }
    if paired is not None:
        group, control = paired
        env['SIMCTL_CHILD_RIDEINTERCOM_TRIAL_TRANSMISSION_DEADLINE'] = group
        env['SIMCTL_CHILD_RIDEINTERCOM_TRIAL_SYNTHETIC_INPUT'] = '1'
        env['SIMCTL_CHILD_RIDEINTERCOM_BACKGROUND_GROUP_INVITATION'] = (control / 'receiver-invitation.url').read_text()
    if webrtc_port is not None:
        env['SIMCTL_CHILD_RIDEINTERCOM_TRIAL_WEBRTC_PORT'] = str(webrtc_port)
    if installed_sender:
        env['SIMCTL_CHILD_RIDEINTERCOM_TRIAL_INSTALLED_SENDER'] = '1'
    if not runner.run('app-launch', ['xcrun', 'simctl', 'launch', device, BUNDLE,
                      '-AppleLanguages', '(en)', '-AppleLocale', 'en_US'], env=env, timeout=30):
        raise RuntimeError('Could not launch the independent App')
    def records() -> list[CallSample]:
        try:
            return json.loads(observation.read_text())
        except (FileNotFoundError, ValueError):
            return []

    log = runner.out / 'runner.log'
    output = stack.enter_context(log.open('wb'))
    if paired is not None:
        wait_for(lambda: (control / 'receive-ready').exists() or None, 35, 'The peer never authenticated')
    if installed_sender:
        verify_installed_refusal(runner, device, plan, stack, records)
    selector = 'RideIntercomUITests/' + TRANSMIT_SELECTOR if installed_sender else TEST
    command = ['xcodebuild', 'test-without-building', '-xctestrun', str(plan),
               '-destination', 'platform=iOS Simulator,id=' + device, '-parallel-testing-enabled', 'NO',
               '-only-testing:' + selector]
    xcode = subprocess.Popen(command, stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
    stack.callback(stop_process_tree, xcode, process_snapshot().get(xcode.pid))

    def live_observation() -> CallSample | None:
        samples = records()
        if samples and samples[-1]['muted'] is False and samples[-1]['audioReady']:
            return samples[-1]
        return None

    marker = 'RIDE_INSTALLED_TRIAL_TRANSMISSION_STARTED'
    wait_for(lambda: True if marker in log.read_text(errors='replace').splitlines() else None,
             65, 'The test runner never started the trial transmission')
    before = wait_for(live_observation, 4, 'The App did not report that the trial was unmuted')
    if before['testRunnerPresent']:
        raise RuntimeError('The observed App process must be independent of XCTest')
    if paired is not None:
        unmuted_at = float((temporary / 'trial-transmission-start.txt').read_text())
        time.sleep(max(0, unmuted_at + 1.8 - time.time()))
    killed_at = time.time()
    checked_step(runner, 'terminate-runner', ['xcrun', 'simctl', 'terminate', device, RUNNER_ID])
    if paired is not None:
        cutoff = control / 'runner-cutoff.json'
        pending = cutoff.with_suffix('.tmp')
        pending.write_text(json.dumps({'unmutedAt': unmuted_at, 'stoppedAt': time.time()}))
        pending.replace(cutoff)

    def later_observation() -> list[CallSample] | None:
        samples = records()
        if samples and samples[-1]['recordedAt'] >= killed_at + 7:
            return samples
        return None

    samples = wait_for(later_observation, 16, 'The App did not continue observing after the runner was terminated')
    after = samples[-1]
    same = instance(before) == instance(after)
    restored = next((sample for sample in samples if sample['uptime'] > before['uptime'] and sample['muted']
                     and instance(sample) == instance(before)), None)
    observed_delay = restored['uptime'] - before['uptime'] if restored is not None else None
    proof = {'sameAppAndCall': same, 'mutedAfterRunnerLoss': after['muted'],
             'audioReadyAfterRunnerLoss': after['audioReady'],
             'firstObservedRemuteSeconds': observed_delay,
             'observationSecondsAfterRunnerLoss': round(after['recordedAt'] - killed_at, 3)}
    (runner.out / 'proof.json').write_text(json.dumps(proof, indent=2) + '\n')
    if not same or not after['audioReady'] or not after['muted'] or observed_delay is None or observed_delay > 6.5:
        raise RuntimeError('The original call did not mute within the observation interval')
    if webrtc_port is not None:
        authenticated = all(row['availableRoutes'] == ['webRTC'] and row['authenticatedPeers'] == 1
                            for row in (before, after))
        runner.record('sender-webrtc-only', [], 'passed' if authenticated else 'failed',
                      int(not authenticated), time.monotonic(),
                      f"Authenticated peers before/after: {before['authenticatedPeers']}/{after['authenticatedPeers']}.")
    if 'RIDE_INSTALLED_TRIAL_TRANSMISSION_FINISHED' in log.read_text(errors='replace').splitlines():
        raise RuntimeError('XCTest finished the mute operation itself')
    runner.record('independent-mute-deadline', [], 'passed', 0, time.monotonic())
    if paired is not None:
        (control / 'sender-observed').touch()


def verify_independent_mac(runner: Runner, settings: dict[str, str], stack: ExitStack, group: str,
                           port: int, receiver_control: Path) -> tuple[subprocess.Popen[bytes], Path]:
    directory = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix='ridecom-mac-app-'))).resolve()
    contents = Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME'] / 'Contents'
    with (contents / 'Info.plist').open('rb') as bundle_info:
        executable_name = plistlib.load(bundle_info)['CFBundleExecutable']
    executable = contents / 'MacOS' / executable_name
    environment = {
        'AUDIO_E2E_MAC_STANDALONE_TRIAL': str(directory), 'AUDIO_E2E_MAC_TRIAL_PORT': str(port),
        'AUDIO_E2E_ROLE': 'a', 'AUDIO_E2E_TIMED_TRIAL': '1', 'RIDEINTERCOM_LOCAL_TESTING': '1',
        'RIDEINTERCOM_TRIAL_TRANSMISSION_DEADLINE': group,
        'LLVM_PROFILE_FILE': str(runner.out / 'standalone-mac-%p.profraw'),
    }
    with (runner.out / 'mac-app.log').open('wb') as output:
        app = subprocess.Popen([str(executable)], env=environment, stdout=output,
                               stderr=subprocess.STDOUT, start_new_session=True)
    stack.callback(stop_process_tree, app, process_snapshot().get(app.pid))
    wait_for(lambda: (receiver_control / 'receive-ready').exists() or None, 40, 'Receiver is not authenticated')
    wait_for(lambda: (directory / 'ready').exists() or None, 12, 'Independent Mac App is not ready')
    # Authentication can precede the first stable render window. Keep both
    # endpoints muted while their newly connected media graphs settle.
    time.sleep(1)
    controller = multiprocessing.get_context('spawn').Process(target=request_mac_transmission, args=(directory,))
    controller.start()
    try:
        def stop_controller() -> bool | None:
            verify_mac_controller_loss(directory, controller)
            return (directory / 'stopped').exists() or None
        wait_for(stop_controller, 7, 'Mac send controller was not stopped')
    finally:
        if controller.is_alive():
            controller.kill()
        controller.join(timeout=2)
    after_stop = time.time()
    unmuted_at = float((directory / 'started-wall').read_text())
    if not 1.35 <= after_stop - unmuted_at <= 2.75 or app.poll() is not None:
        raise RuntimeError('Mac App did not survive the transmit controller')
    cutoff = receiver_control / 'runner-cutoff.json'
    pending = cutoff.with_suffix('.tmp')
    pending.write_text(json.dumps({'unmutedAt': unmuted_at, 'stoppedAt': after_stop}))
    pending.replace(cutoff)
    wait_for(lambda: (directory / 'remuted').exists() or None, 10, 'Mac App did not resume mute')
    if app.poll() is not None:
        raise RuntimeError('Mac App left the call before measurement completed')
    (receiver_control / 'sender-observed').touch()
    runner.record('mac-app-independent-deadline', [], 'passed', 0, time.monotonic())
    return app, directory


def verify_paired_render(runner: Runner, sender: str | None, receiver: str, stack: ExitStack, transport: str,
                         *, installed_sender: bool = False) -> None:
    group = str(uuid4())
    destination = 'platform=iOS Simulator,id=' + receiver
    settings, source = build_audio_host(runner, 'ios', destination, 'Debug')
    environment = {'AUDIO_E2E_RUN': group, 'AUDIO_E2E_ROLE': 'b', 'AUDIO_E2E_TRANSPORT': transport,
                   'AUDIO_E2E_STANDALONE_RECEIVER': '1', 'AUDIO_E2E_STANDALONE_TRIAL_SENDER': '1',
                   'AUDIO_E2E_SCENARIOS': json.dumps(scenarios('smoke', 8))}
    port = None
    if transport == 'webrtc':
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as reservation:
            reservation.bind(('127.0.0.1', 0))
            port = reservation.getsockname()[1]
        environment['AUDIO_E2E_WORKER_URL'] = f'http://127.0.0.1:{port}'
    receiver_plan = configure_test_run(source, 'trial-runner-receive-' + group, 'ios',
                                       settings['RIDEINTERCOM_STORAGE_NAMESPACE'], environment)
    stack.callback(receiver_plan.unlink, missing_ok=True)
    if not runner.check_test_host('receiver-host', receiver_plan, settings['RIDEINTERCOM_STORAGE_NAMESPACE']):
        raise RuntimeError('The receiver must use the isolated validation host')
    sender_plan = prepare_test(runner, sender, stack, group, installed_sender=installed_sender) if sender else None
    mac_settings = None
    if sender is None:
        mac_settings, mac_source = build_audio_host(runner, 'mac', 'platform=macOS,arch=arm64', 'Debug')
        if not runner.check_test_host('mac-host', mac_source, mac_settings['RIDEINTERCOM_STORAGE_NAMESPACE']):
            raise RuntimeError('The Mac executable must be built for isolated validation')
    checked_step(runner, 'install-receiver', ['xcrun', 'simctl', 'install', receiver,
                 str(Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME'])])
    checked_step(runner, 'receiver-microphone', ['xcrun', 'simctl', 'privacy', receiver, 'grant', 'microphone', BUNDLE])
    selector = 'RideIntercomAudioE2ETests/' + DUPLEX_TEST
    process = start_endpoint(runner, stack, 'receiver', receiver_plan, receiver, selector)
    wait_for_test_log(runner.out / 'receiver.log', 'AUDIO_E2E_NATIVE_READY', process)
    control = app_temporary_directory(receiver) / f'RideIntercom.AudioE2E.{group}.b'
    wait_for(lambda: (control / 'receiver-invitation.url').exists() or None, 60, 'The peer never prepared its invite')
    mac_app = None
    if sender and sender_plan:
        observe_runner_loss(runner, sender, sender_plan, stack, (group, control), port,
                            installed_sender=installed_sender)
    elif mac_settings and port:
        mac_app = verify_independent_mac(runner, mac_settings, stack, group, port, control)
    check_endpoint(runner, 'receiver', process, Path(settings['BUILD_DIR']), selector)
    if mac_app is not None:
        app, directory = mac_app
        (directory / 'finish').touch()
        if app.wait(timeout=10) != 0:
            raise RuntimeError('Independent Mac App did not shut down cleanly')
        runner.record('mac-app-finish', [], 'passed', 0, time.monotonic())


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--paired-render', action='store_true',
                        help='Also verify the remote native render before and after the sender runner stops.')
    parser.add_argument('--transport', choices=['local', 'webrtc'], default='local')
    parser.add_argument('--installed-sender', action='store_true',
                        help='use the same explicit sender selector as the iPhoneOS validation plan')
    parser.add_argument('--mac-standalone', action='store_true',
                        help='launch the Mac sender App without an XCTest host')
    options = parser.parse_args()
    if options.transport == 'webrtc' and not options.paired_render:
        parser.error('--transport webrtc requires --paired-render')
    if options.installed_sender and (not options.paired_render or options.transport != 'local'):
        parser.error('--installed-sender requires the paired near-distance trial')
    if options.mac_standalone and (not options.paired_render or options.transport != 'webrtc'):
        parser.error('--mac-standalone requires --paired-render --transport webrtc')
    os.chdir(ROOT)
    os.environ.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    validation = ROOT / '.validation'
    validation.mkdir(exist_ok=True)
    runner = Runner(Path(tempfile.mkdtemp(prefix='trial-transmission-', dir=validation)))
    snapshot(runner.out)
    resources = simulator_resource_root()
    try:
        with exclusive_run(resources / 'run.lock'), ExitStack() as stack:
            checked_step(runner, 'runtimes', ['xcrun', 'simctl', 'list', 'runtimes', '-j'])
            runtimes = json.loads((runner.out / 'runtimes.log').read_text())['runtimes']
            device_type = os.environ.get('SIMULATOR_DEVICE_TYPE', IPHONE_DEVICE_TYPE)
            runtime = os.environ.get('SIMULATOR_RUNTIME') or latest_runtime(runtimes, 'iOS', device_type)
            lease = SimulatorLease(runner, resources / 'trial-runner-loss.json', stage='trial-runner-loss')
            stack.callback(lease.cleanup, 'final')
            device = boot(runner, lease, 'trial', runtime, device_type)
            audio = SimulatorAudioPin(device)
            stack.callback(audio.restore)
            audio.pin()
            if options.mac_standalone:
                verify_paired_render(runner, None, device, stack, options.transport)
            elif options.paired_render:
                receiver_lease = SimulatorLease(
                    runner, resources / 'trial-runner-loss-receiver.json', stage='trial-runner-loss-receiver')
                stack.callback(receiver_lease.cleanup, 'receiver-final')
                receiver = boot(runner, receiver_lease, 'receiver', runtime, device_type)
                receiver_audio = SimulatorAudioPin(receiver)
                stack.callback(receiver_audio.restore)
                receiver_audio.pin()
                verify_paired_render(runner, device, receiver, stack, options.transport,
                                     installed_sender=options.installed_sender)
            else:
                plan = prepare_test(runner, device, stack)
                observe_runner_loss(runner, device, plan, stack)
    except (OSError, RuntimeError, ValueError, KeyError, StopIteration, subprocess.SubprocessError) as error:
        runner.record('trial-transmission-run', [], 'failed', 1, time.monotonic(), type(error).__name__)
    record_unchanged_inputs(runner)
    print(f'Results: {runner.out / "results.tsv"}')
    return runner.exit_code


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, terminate)
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
