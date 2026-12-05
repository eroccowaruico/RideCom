"""Verify that an isolated trial returns to mute after losing its XCTest runner."""
from __future__ import annotations

import json
import os
import plistlib
import signal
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
from scripts.group_invitation_simulator_e2e import boot
from scripts.notification_response_e2e import BUNDLE, checked_step, terminate
from scripts.prepare_installed_call_trial import RUNNER_ID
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


def prepare_test(runner: Runner, device: str, stack: ExitStack) -> Path:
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


def observe_runner_loss(runner: Runner, device: str, plan: Path, stack: ExitStack) -> None:
    checked_step(runner, 'container', ['xcrun', 'simctl', 'get_app_container', device, BUNDLE, 'data'])
    container = Path((runner.out / 'container.log').read_text().strip()).resolve()
    if device.casefold() not in {part.casefold() for part in container.parts}:
        raise RuntimeError('The observation is outside the owned Simulator')
    observation = container / 'tmp/background-call-standard-open.json'
    env = os.environ | {
        'SIMCTL_CHILD_RIDEINTERCOM_LOCAL_TESTING': '1',
        'SIMCTL_CHILD_RIDEINTERCOM_ACCOUNT_FIXTURE': 'signed-in',
        'SIMCTL_CHILD_RIDEINTERCOM_INTERFACE_FIXTURE': 'standard',
        'SIMCTL_CHILD_RIDEINTERCOM_BACKGROUND_OBSERVATION': '1',
        'SIMCTL_CHILD_RIDEINTERCOM_TRIAL_TRANSMISSION_DEADLINE': '1',
    }
    if not runner.run('app-launch', ['xcrun', 'simctl', 'launch', device, BUNDLE,
                      '-AppleLanguages', '(en)', '-AppleLocale', 'en_US'], env=env, timeout=30):
        raise RuntimeError('Could not launch the independent App')
    log = runner.out / 'runner.log'
    output = stack.enter_context(log.open('wb'))
    command = ['xcodebuild', 'test-without-building', '-xctestrun', str(plan),
               '-destination', 'platform=iOS Simulator,id=' + device, '-parallel-testing-enabled', 'NO',
               '-only-testing:' + TEST]
    xcode = subprocess.Popen(command, stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
    stack.callback(stop_process_tree, xcode, process_snapshot().get(xcode.pid))

    def records() -> list[CallSample]:
        try:
            return json.loads(observation.read_text())
        except (FileNotFoundError, ValueError):
            return []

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
    killed_at = time.time()
    checked_step(runner, 'terminate-runner', ['xcrun', 'simctl', 'terminate', device, RUNNER_ID])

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
    if 'RIDE_INSTALLED_TRIAL_TRANSMISSION_FINISHED' in log.read_text(errors='replace').splitlines():
        raise RuntimeError('XCTest finished the mute operation itself')
    runner.record('independent-mute-deadline', [], 'passed', 0, time.monotonic())


def main() -> int:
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
