"""Run the ordinary call notification through an owned iPhone Simulator and local Worker."""
from __future__ import annotations

import argparse
import base64
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from pathlib import Path
from threading import Event
from types import FrameType

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.audio_e2e import AUDIO_TEST_TARGET, build_audio_host, configure_test_run
from scripts.diagnostics_audio_e2e import check_endpoint, start_endpoint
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

SCHEME = 'RideIntercom-NotificationResponseUITests'
TESTS = {
    'connect': 'RideIntercomUITests/ColdNotificationResponseUITests/testColdNotificationConnectActionStartsSavedCaller',
    'banner': 'RideIntercomUITests/ColdNotificationResponseUITests/testColdNotificationStartsSavedCaller',
}
BUNDLE = 'com.yowamushi-inc.RideIntercom.RideIntercom'
FIXTURE = 'server/test/notification-simulator-fixture.mjs'
READY = 'Ready for local call notification'
SENDER_TEST = ('RideIntercomUITests/ColdNotificationResponseUITests/'
               'testSavedRecipientStartsCallAndSendsNotification')
MEDIA_WORKER = 'AudioE2ETests/testServeNotificationMediaOverLoopback'


def checked_step(runner: Runner, name: str, command: list[str], timeout: int = 60) -> None:
    if not runner.run(name, command, timeout=timeout):
        raise RuntimeError(f'{name} failed')


def worker_port(process: subprocess.Popen[bytes], port_file: Path) -> str:
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline and process.poll() is None:
        if port_file.is_file():
            try:
                port = json.loads(port_file.read_text())['port']
            except json.JSONDecodeError:
                time.sleep(0.05)
                continue
            if type(port) is int and 1 <= port <= 65535:
                return str(port)
            break
        time.sleep(0.05)
    raise RuntimeError('The loopback Worker did not report a valid port')


def prepare_host(runner: Runner, device: str) -> tuple[str, Path, Path]:
    destination = 'platform=iOS Simulator,id=' + device
    configuration = scheme_configuration(ROOT, SCHEME)
    settings = xcode_build_settings(ROOT, SCHEME, destination, configuration)
    if (settings['PLATFORM_NAME'] != 'iphonesimulator'
            or not settings['RIDEINTERCOM_STORAGE_NAMESPACE'].startswith('RideIntercom.Validation.')):
        raise RuntimeError('Expected a Simulator validation host')
    (runner.out / 'prepared-build-settings.json').write_text(json.dumps(settings) + '\n')
    checked_step(runner, 'prepared-build', [
        'xcodebuild', 'build-for-testing', '-project', 'RideIntercom.xcodeproj', '-scheme', SCHEME,
        '-destination', destination, '-configuration', configuration,
    ], timeout=900)
    plan = select_test_run(settings, SCHEME)
    if not runner.check_test_host(
        'prepared-host', plan, settings['RIDEINTERCOM_STORAGE_NAMESPACE'],
        needs=['prepared-build'], expected_product=settings['FULL_PRODUCT_NAME'],
    ):
        raise RuntimeError('The generated test host failed isolation checks')
    app = Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME']
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    if info.get('CFBundleIdentifier') != BUNDLE:
        raise RuntimeError('Unexpected notification test bundle identifier')
    if plan is None:
        raise RuntimeError('The shared scheme did not generate a test definition')
    return destination, app, plan


def fixture_documents(runner: Runner, label: str, device: str) -> Path:
    checked_step(runner, label + '-container', ['xcrun', 'simctl', 'get_app_container', device, BUNDLE, 'data'])
    container = Path((runner.out / f'{label}-container.log').read_text().strip()).resolve()
    if device.casefold() not in {part.casefold() for part in container.parts}:
        raise RuntimeError('The App container is outside the dedicated Simulator')
    documents = (container / 'Documents').resolve()
    if not documents.is_relative_to(container):
        raise RuntimeError('Unexpected App Documents destination')
    return documents


def install_fixture(runner: Runner, label: str, device: str, app: Path, fixture: Path) -> None:
    checked_step(runner, label + '-install', ['xcrun', 'simctl', 'install', device, str(app)])
    documents = fixture_documents(runner, label, device)
    documents.mkdir(exist_ok=True)
    descriptor = os.open(documents / 'notification-worker-fixture.json', os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, 'wb') as output, fixture.open('rb') as source:
        shutil.copyfileobj(source, output)
    checked_step(runner, label + '-microphone', ['xcrun', 'simctl', 'privacy', device, 'grant', 'microphone', BUNDLE])


def prepare_receiver_environment(runner: Runner, device: str) -> None:
    for key, value in (
        ('RIDEINTERCOM_LOCAL_TESTING', '1'),
        ('RIDEINTERCOM_ACCOUNT_FIXTURE', 'signed-in'),
        ('RIDEINTERCOM_NOTIFICATION_RESPONSE_FIXTURE', '1'),
    ):
        checked_step(runner, key, ['xcrun', 'simctl', 'spawn', device, 'launchctl', 'setenv', key, value], timeout=20)


def inject_notification(runner: Runner, device: str, port: str, work: Path, phase: str) -> None:
    with (runner.out / 'notification-injection.log').open('w') as output:
        subprocess.run(['node', FIXTURE, phase, port, str(work)], stdout=output,
                       stderr=subprocess.STDOUT, check=True, timeout=20)
        subprocess.run(['xcrun', 'simctl', 'push', device, BUNDLE, str(work / 'payload.apns')],
                       stdout=output, stderr=subprocess.STDOUT, check=True, timeout=20)


def deliver_when_ready(runner: Runner, device: str, port: str, work: Path, ended: Event,
                       sender: str | None, plan: Path) -> bool:
    log = runner.out / 'notification-ui.log'
    registrations = work / 'port.json.registrations'
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline and not ended.wait(0.2):
        if registered_device(registrations) and log.is_file() and READY in log.read_text(errors='replace'):
            phase = 'send'
            if sender is not None:
                checked_step(runner, 'sender-ui', ['xcodebuild', 'test-without-building', '-xctestrun', str(plan),
                             '-destination', 'platform=iOS Simulator,id=' + sender,
                             '-parallel-testing-enabled', 'NO', '-only-testing:' + SENDER_TEST], timeout=75)
                phase = 'read-app-call'
            inject_notification(runner, device, port, work, phase)
            return True
    return False


def registered_device(path: Path) -> bool:
    if not path.is_file():
        return False
    expected = {'status': 200, 'sandbox': True, 'expectedTopic': True}
    return any(json.loads(line) == expected for line in path.read_text().splitlines())


def run_test(runner: Runner, device: str, destination: str, port: str, work: Path, test: str,
             sender: str | None, plan: Path) -> None:
    ended = Event()
    begin = time.monotonic()
    registrations = work / 'port.json.registrations'
    if registrations.exists():
        raise RuntimeError('The Worker had a notification destination before the app started')
    with ThreadPoolExecutor(max_workers=1) as pool:
        delivery = pool.submit(deliver_when_ready, runner, device, port, work, ended, sender, plan)
        try:
            runner.xcode('notification-ui', destination, only=test, scheme=SCHEME, reuse_build='prepared',
                         verify_selection=True, timeout=180)
        finally:
            ended.set()
        delivered = delivery.result()
    verify_notification(runner, device, work, sender, delivered, begin)


def verify_notification(runner: Runner, device: str, work: Path,
                        sender: str | None, delivered: bool, begin: float) -> None:
    registered = registered_device(work / 'port.json.registrations')
    runner.record('app-device-registration', [], 'passed' if registered else 'failed', int(not registered), begin,
                  'Expected the App to register a sandbox destination for its own bundle topic')
    runner.record('notification-injected', [], 'passed' if delivered else 'failed', int(not delivered), begin)
    if not delivered:
        return
    begin = time.monotonic()
    payload = json.loads((work / 'payload.apns').read_text())
    lookup_file = work / 'port.json.lookups'
    calls = [json.loads(line) for line in lookup_file.read_text().splitlines()] if lookup_file.exists() else []
    accepted = any(entry == {'requestID': payload['requestID'], 'method': 'GET', 'status': 200} for entry in calls)
    runner.record('worker-lookup', [], 'passed' if accepted else 'failed', int(not accepted), begin,
                  'Expected a successful lookup of the injected Worker notification')
    bootstrap = json.loads((work / 'bootstrap.local.json').read_text())
    token = bootstrap['deviceToken']
    secret_values = (token, base64.b64decode(token, validate=True).hex(), bootstrap['receiver']['credential']['accessToken'])
    logs = ('worker.log', 'worker-prepare.log', 'notification-ui.log', 'notification-injection.log')
    if sender is not None:
        sends = [json.loads(line) for line in (work / 'port.json.calls').read_text().splitlines()]
        sent_once = (len(sends) == 1 and sends[0]['status'] == 200
                     and uuid.UUID(sends[0]['requestID']) == uuid.UUID(payload['requestID']))
        runner.record('app-call-notification-once', [], 'passed' if sent_once else 'failed', int(not sent_once), begin)
        # XCTest can replace a data container path while preserving its contents.
        marker = 'notification-direct-call-id'
        first = fixture_documents(runner, 'sender-after-test', sender) / marker
        second = fixture_documents(runner, 'receiver-after-test', device) / marker
        has_first, has_second = first.is_file(), second.is_file()
        same = has_first and has_second and uuid.UUID(first.read_text()) == uuid.UUID(second.read_text())
        runner.record('same-direct-call', [], 'passed' if same else 'failed', int(not same), begin,
                      f'Sender entered: {has_first}. Receiver entered: {has_second}.')
        proof_marker = 'notification-direct-call-proof'
        first_proof, second_proof = first.parent / proof_marker, second.parent / proof_marker
        same_credential = (same and first_proof.is_file() and second_proof.is_file()
                           and first_proof.stat().st_size == 32 and first_proof.read_bytes() == second_proof.read_bytes())
        runner.record('same-direct-credential', [], 'passed' if same_credential else 'failed',
                      int(not same_credential), begin, 'Only the result of the credential comparison is retained.')
        sender_input = json.loads((work / 'sender.local.json').read_text())
        secret_values += (sender_input['local']['rawKey'], sender_input['local']['credential']['accessToken'],
                          bootstrap['receiver']['rawKey'], bootstrap['grant']['capability'])
        logs += ('sender-ui.log',)
    log_text = '\n'.join((runner.out / name).read_text(errors='replace') for name in logs)
    clean = not any(secret in log_text for secret in secret_values)
    runner.record('notification-test-output', [], 'passed' if clean else 'failed', int(not clean), begin,
                  'The synthetic token and receiver credential must stay out of test logs')


def start_media_worker(runner: Runner, cleanup: ExitStack, work: Path) -> None:
    destination = 'platform=macOS'
    settings, source = build_audio_host(runner, 'mac', destination, 'Debug')
    token = str(uuid.uuid4()).upper()
    plan = configure_test_run(source, 'notification-media-' + uuid.uuid4().hex, 'mac',
                              settings['RIDEINTERCOM_STORAGE_NAMESPACE'],
                              {'AUDIO_E2E_NOTIFICATION_MEDIA': '1', 'AUDIO_E2E_NOTIFICATION_MEDIA_TOKEN': token},
                              [MEDIA_WORKER])
    cleanup.callback(plan.unlink, missing_ok=True)
    plan.chmod(0o600)
    log = runner.out / 'notification-media-worker.log'
    command = ['xcodebuild', 'test-without-building', '-xctestrun', str(plan), '-destination', destination,
               '-parallel-testing-enabled', 'NO', '-only-testing:' + AUDIO_TEST_TARGET + '/' + MEDIA_WORKER]
    with log.open('wb') as output:
        process = subprocess.Popen(command, stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
    cleanup.callback(stop_process_tree, process, process_snapshot().get(process.pid))
    end = time.monotonic() + 70
    while process.poll() is None and time.monotonic() < end:
        match = re.search(r'^RIDE_NOTIFICATION_MEDIA_LISTENER (\d+)$', log.read_text(errors='replace'), re.MULTILINE)
        if match:
            for name in ('bootstrap.local.json', 'sender.local.json'):
                path = work / name
                data = json.loads(path.read_text())
                data['media'] = {'port': int(match[1]), 'token': token}
                path.write_text(json.dumps(data))
            return
        time.sleep(0.2)
    raise RuntimeError('The loopback WebRTC worker did not start')


def media_plan(source: Path, cleanup: ExitStack, *, sending: bool) -> Path:
    plan = source.parent / ('notification-media-ui-' + uuid.uuid4().hex + '.xctestrun')
    data = plistlib.loads(source.read_bytes())
    target = next(target for config in data['TestConfigurations'] for target in config['TestTargets']
                  if target['BlueprintName'] == 'RideIntercomUITests')
    env = target.setdefault('EnvironmentVariables', {})
    env['RIDEINTERCOM_NOTIFICATION_MEDIA_UI'] = '1'
    if sending:
        env['RIDEINTERCOM_NOTIFICATION_MEDIA_SENDER'] = '1'
    with plan.open('xb') as output:
        plistlib.dump(data, output)
    cleanup.callback(plan.unlink, missing_ok=True)
    return plan


def verify_media(runner: Runner, role: str, device: str) -> None:
    documents = fixture_documents(runner, role + '-render', device)
    observation = documents.parent / 'tmp/background-call-standard-open.json'
    rows = json.loads(observation.read_text()) if observation.is_file() else []
    matching = [row for row in rows if row['availableRoutes'] == ['webRTC'] and row['authenticatedPeers'] == 1
                and row['mediaStarted'] and row['usesNativeOutput'] and row['nativeOutput'] is not None]
    received = max((row['nativeOutput']['remoteToneDuration'] for row in matching), default=0.0)
    passed = received > 0.5
    runner.record(role + '-webrtc-render', [], 'passed' if passed else 'failed', int(not passed), time.monotonic(),
                  f'Authenticated WebRTC playback of the other endpoint tone: {received:.3f} s.')


def run_media_endpoints(runner: Runner, device: str, port: str, work: Path,
                        test: str, sender: str, source: Path, cleanup: ExitStack) -> None:
    begin = time.monotonic()
    for role, endpoint in (('receiver', device), ('sender', sender)):
        checked_step(runner, role + '-media-observation',
                     ['xcrun', 'simctl', 'spawn', endpoint, 'launchctl', 'setenv',
                      'RIDEINTERCOM_BACKGROUND_OBSERVATION', '1'], timeout=20)
    receiving = start_endpoint(runner, cleanup, 'notification-ui', media_plan(source, cleanup, sending=False),
                               device, test)
    ready = runner.out / 'notification-ui.log'
    calls = work / 'port.json.calls'
    deadline = time.monotonic() + 75
    while receiving.poll() is None and time.monotonic() < deadline:
        if registered_device(work / 'port.json.registrations') and READY in ready.read_text(errors='replace'):
            break
        time.sleep(0.2)
    else:
        raise RuntimeError('The receiver did not reach notification readiness')
    sending = start_endpoint(runner, cleanup, 'sender-ui', media_plan(source, cleanup, sending=True),
                             sender, SENDER_TEST)
    deadline = time.monotonic() + 40
    while sending.poll() is None and time.monotonic() < deadline:
        if calls.is_file():
            break
        time.sleep(0.2)
    else:
        raise RuntimeError('The sender did not request a notification')
    inject_notification(runner, device, port, work, 'read-app-call')
    check_endpoint(runner, 'notification-ui', receiving, source.parent, test)
    check_endpoint(runner, 'sender-ui', sending, source.parent, SENDER_TEST)
    verify_notification(runner, device, work, sender, True, begin)
    verify_media(runner, 'sender', sender)
    verify_media(runner, 'receiver', device)


def run_with_worker(runner: Runner, device: str, test: str, sender: str | None, *, media: bool) -> None:
    with tempfile.TemporaryDirectory(prefix='notification-fixture-') as directory:
        work = Path(directory)
        with (runner.out / 'worker.log').open('wb') as log:
            worker = subprocess.Popen([
                'node', 'server/test/group-delivery-app-bridge.mjs', str(work / 'port.json'), '--simulator-notifications',
            ], stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
            owner = process_snapshot().get(worker.pid)
            try:
                port = worker_port(worker, work / 'port.json')
                mode = 'prepare' if sender is None else 'prepare-app-call'
                checked_step(runner, 'worker-prepare', ['node', FIXTURE, mode, port, str(work)])
                with ExitStack() as cleanup:
                    if media:
                        start_media_worker(runner, cleanup, work)
                    destination, app, plan = prepare_host(runner, device)
                    install_fixture(runner, 'receiver', device, app, work / 'bootstrap.local.json')
                    prepare_receiver_environment(runner, device)
                    if sender is not None:
                        install_fixture(runner, 'sender', sender, app, work / 'sender.local.json')
                    if media and sender is not None:
                        run_media_endpoints(runner, device, port, work, test, sender, plan, cleanup)
                    else:
                        run_test(runner, device, destination, port, work, test, sender, plan)
            finally:
                started = time.monotonic()
                stop_process_tree(worker, owner)
                runner.record('notification-worker-stopped', [], 'passed', 0, started)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--entry', choices=TESTS, default='connect', help='open from Connect or tap the banner')
    parser.add_argument('--app-sender', action='store_true', help='send from a saved contact on a second Simulator')
    parser.add_argument('--media', action='store_true', help='test both directions of local WebRTC playback')
    options = parser.parse_args()
    if options.media and (not options.app_sender or options.entry != 'connect'):
        parser.error('--media requires --app-sender --entry connect')
    out = options.out.resolve() if options.out is not None else None
    os.chdir(ROOT)
    os.environ.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    verify_node()
    if out is None:
        (ROOT / '.validation').mkdir(exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix='notification-response-', dir=ROOT / '.validation'))
    else:
        try:
            out.mkdir(parents=True, exist_ok=False)
        except FileExistsError:
            parser.error('--out must name a new directory')
    runner = Runner(out)
    snapshot(runner.out)
    resources = simulator_resource_root()
    try:
        with exclusive_run(resources / 'run.lock'), ExitStack() as devices:
            lease = SimulatorLease(runner, resources / 'notification.json', stage='notification-device')
            pin = None
            try:
                if not lease.cleanup('notification-previous'):
                    raise RuntimeError('The previous notification Simulator could not be recovered')
                checked_step(runner, 'runtimes', ['xcrun', 'simctl', 'list', 'runtimes', '-j'])
                runtimes = json.loads((runner.out / 'runtimes.log').read_text())['runtimes']
                runtime = latest_runtime(runtimes, 'iOS', IPHONE_DEVICE_TYPE)
                lease.reserve('RideIntercom Notification ' + uuid.uuid4().hex[:8])
                device = lease.create_reserved(runtime, IPHONE_DEVICE_TYPE)
                checked_step(runner, 'boot', ['xcrun', 'simctl', 'boot', device])
                checked_step(runner, 'ready', ['xcrun', 'simctl', 'bootstatus', device, '-b'], timeout=180)
                pin = SimulatorAudioPin(device)
                pin.pin()
                sender = None
                if options.app_sender:
                    sender_lease = SimulatorLease(runner, resources / 'notification-sender.json', stage='notification-sender')
                    devices.callback(sender_lease.cleanup, 'notification-sender-final')
                    if not sender_lease.cleanup('notification-sender-previous'):
                        raise RuntimeError('The previous sending Simulator could not be recovered')
                    sender_lease.reserve('RideIntercom Notification Sender ' + uuid.uuid4().hex[:8])
                    sender = sender_lease.create_reserved(runtime, IPHONE_DEVICE_TYPE)
                    checked_step(runner, 'sender-boot', ['xcrun', 'simctl', 'boot', sender])
                    checked_step(runner, 'sender-ready', ['xcrun', 'simctl', 'bootstatus', sender, '-b'], timeout=180)
                with ExitStack() as audio:
                    if sender is not None:
                        sender_pin = SimulatorAudioPin(sender)
                        audio.callback(sender_pin.restore)
                        sender_pin.pin()
                    run_with_worker(runner, device, TESTS[options.entry], sender, media=options.media)
            finally:
                try:
                    if pin is not None:
                        started = time.monotonic()
                        pin.restore()
                        runner.record('notification-audio-restored', [], 'passed', 0, started)
                finally:
                    lease.cleanup('notification-final')
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        runner.record('notification-run', [], 'failed', 1, time.monotonic(), type(error).__name__)
    record_unchanged_inputs(runner)
    print(f'Results: {runner.out / "results.tsv"}')
    return runner.exit_code


def terminate(_signum: int, _frame: FrameType | None) -> None:
    raise KeyboardInterrupt


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, terminate)
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
