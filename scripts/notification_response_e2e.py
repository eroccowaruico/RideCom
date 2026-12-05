"""Run the ordinary call notification through an owned iPhone Simulator and local Worker."""
from __future__ import annotations

import argparse
import base64
import json
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event
from types import FrameType

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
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


def prepare_host(runner: Runner, device: str, work: Path) -> str:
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
    if not runner.check_test_host(
        'prepared-host', select_test_run(settings, SCHEME), settings['RIDEINTERCOM_STORAGE_NAMESPACE'],
        needs=['prepared-build'], expected_product=settings['FULL_PRODUCT_NAME'],
    ):
        raise RuntimeError('The generated test host failed isolation checks')
    app = Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME']
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    if info.get('CFBundleIdentifier') != BUNDLE:
        raise RuntimeError('Unexpected notification test bundle identifier')
    checked_step(runner, 'install-validation-host', ['xcrun', 'simctl', 'install', device, str(app)])
    checked_step(runner, 'validation-container', ['xcrun', 'simctl', 'get_app_container', device, BUNDLE, 'data'])
    container = Path((runner.out / 'validation-container.log').read_text().strip()).resolve()
    if device.casefold() not in {part.casefold() for part in container.parts}:
        raise RuntimeError('The App container is outside the dedicated Simulator')
    documents = (container / 'Documents').resolve()
    if not documents.is_relative_to(container):
        raise RuntimeError('Unexpected App Documents destination')
    documents.mkdir(exist_ok=True)
    descriptor = os.open(documents / 'notification-worker-fixture.json', os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, 'wb') as output, (work / 'bootstrap.local.json').open('rb') as source:
        shutil.copyfileobj(source, output)
    for key, value in (
        ('RIDEINTERCOM_LOCAL_TESTING', '1'),
        ('RIDEINTERCOM_ACCOUNT_FIXTURE', 'signed-in'),
        ('RIDEINTERCOM_NOTIFICATION_RESPONSE_FIXTURE', '1'),
    ):
        checked_step(runner, key, ['xcrun', 'simctl', 'spawn', device, 'launchctl', 'setenv', key, value], timeout=20)
    checked_step(runner, 'microphone', ['xcrun', 'simctl', 'privacy', device, 'grant', 'microphone', BUNDLE])
    return destination


def deliver_when_ready(runner: Runner, device: str, port: str, work: Path, ended: Event) -> bool:
    log = runner.out / 'notification-ui.log'
    registrations = work / 'port.json.registrations'
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline and not ended.wait(0.2):
        if registered_device(registrations) and log.is_file() and READY in log.read_text(errors='replace'):
            with (runner.out / 'notification-injection.log').open('w') as output:
                subprocess.run(['node', FIXTURE, 'send', port, str(work)], stdout=output,
                               stderr=subprocess.STDOUT, check=True, timeout=20)
                subprocess.run(['xcrun', 'simctl', 'push', device, BUNDLE, str(work / 'payload.apns')],
                               stdout=output, stderr=subprocess.STDOUT, check=True, timeout=20)
            return True
    return False


def registered_device(path: Path) -> bool:
    if not path.is_file():
        return False
    expected = {'status': 200, 'sandbox': True, 'expectedTopic': True}
    return any(json.loads(line) == expected for line in path.read_text().splitlines())


def run_test(runner: Runner, device: str, destination: str, port: str, work: Path, test: str) -> None:
    ended = Event()
    begin = time.monotonic()
    registrations = work / 'port.json.registrations'
    if registrations.exists():
        raise RuntimeError('The Worker had a notification destination before the app started')
    with ThreadPoolExecutor(max_workers=1) as pool:
        delivery = pool.submit(deliver_when_ready, runner, device, port, work, ended)
        try:
            runner.xcode('notification-ui', destination, only=test, scheme=SCHEME, reuse_build='prepared',
                         verify_selection=True, timeout=180)
        finally:
            ended.set()
        delivered = delivery.result()
    registered = registered_device(registrations)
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
    log_text = '\n'.join((runner.out / name).read_text(errors='replace') for name in logs)
    clean = not any(secret in log_text for secret in secret_values)
    runner.record('notification-test-output', [], 'passed' if clean else 'failed', int(not clean), begin,
                  'The synthetic token and receiver credential must stay out of test logs')


def run_with_worker(runner: Runner, device: str, test: str) -> None:
    with tempfile.TemporaryDirectory(prefix='notification-fixture-') as directory:
        work = Path(directory)
        with (runner.out / 'worker.log').open('wb') as log:
            worker = subprocess.Popen([
                'node', 'server/test/group-delivery-app-bridge.mjs', str(work / 'port.json'), '--simulator-notifications',
            ], stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
            owner = process_snapshot().get(worker.pid)
            try:
                port = worker_port(worker, work / 'port.json')
                checked_step(runner, 'worker-prepare', ['node', FIXTURE, 'prepare', port, str(work)])
                destination = prepare_host(runner, device, work)
                run_test(runner, device, destination, port, work, test)
            finally:
                started = time.monotonic()
                stop_process_tree(worker, owner)
                runner.record('notification-worker-stopped', [], 'passed', 0, started)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--entry', choices=TESTS, default='connect', help='open from Connect or tap the banner')
    options = parser.parse_args()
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
        with exclusive_run(resources / 'run.lock'):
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
                run_with_worker(runner, device, TESTS[options.entry])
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
