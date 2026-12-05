"""Prepare a standard XCTest run for an already-installed iOS app and runner."""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from uuid import UUID
from xml.parsers.expat import ExpatError

APP_ID = 'com.yowamushi-inc.RideIntercom.RideIntercom'
RUNNER_ID = 'com.yowamushi-inc.RideIntercom.RideIntercomUITests.xctrunner'
RUNNER_PATH = '__TESTROOT__/Debug-Validation-iphoneos/RideIntercomUITests-Runner.app'
APP_PATH = '__TESTROOT__/Debug-Validation-iphoneos/RideIntercom.app'
TEST_BUNDLE = '__TESTHOST__/PlugIns/RideIntercomUITests.xctest'
SELECTOR = 'BackgroundCallLifecycleUITests/testStartSavedTrialGroupMuted'
TRANSMIT_SELECTOR = 'BackgroundCallLifecycleUITests/testTransmitInInstalledTrialGroup'
STATUS_SELECTOR = 'BackgroundCallLifecycleUITests/testCheckInstalledInternetService'


class RunnerUnavailableError(ValueError):
    """A fixed diagnostic for missing or unverifiable local runner artifacts."""


def read_device_info(device: str, command: str, *options: str) -> dict[str, Any]:
    try:
        output = subprocess.run(
            ['xcrun', 'devicectl', 'device', 'info', command, '--device', device, *options,
             '--timeout', '8', '--json-output', '-'],
            capture_output=True, check=True, timeout=10,
        )
        document = json.loads(output.stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}
    result = document.get('result') if isinstance(document, dict) else None
    return result if isinstance(result, dict) else {}


def installed_apps(device: str) -> dict[str, dict[str, Any]] | None:
    inventory = read_device_info(
        device, 'apps', '--include-all-apps', '--filter',
        f"bundleIdentifier IN {{'{APP_ID}', '{RUNNER_ID}'}}",
    ).get('apps')
    if isinstance(inventory, list) and all(
        isinstance(app, dict) and isinstance(app.get('bundleIdentifier'), str) for app in inventory
    ):
        return {app['bundleIdentifier']: app for app in inventory}
    return None


def installed_build(apps: dict[str, dict[str, Any]]) -> str | None:
    build = apps.get(APP_ID, {}).get('bundleVersion')
    return build if isinstance(build, str) and valid_build(build) else None


def valid_build(value: str) -> bool:
    return value.isascii() and value.isdecimal() and len(value) <= 12


def check_device(device: str) -> tuple[dict[str, str | None], int]:
    apps = installed_apps(device)
    passcode_required = read_device_info(device, 'lockState').get('passcodeRequired')
    processes = read_device_info(device, 'processes', '--search', 'RideIntercom.app/RideIntercom').get('runningProcesses')
    report = {'app': 'unknown', 'app_build': None, 'runner': 'unknown', 'lock': 'unknown', 'process': 'unknown'}
    if apps is not None:
        report['app'] = 'installed' if APP_ID in apps else 'missing'
        report['runner'] = 'installed' if RUNNER_ID in apps else 'missing'
        report['app_build'] = installed_build(apps)
    if isinstance(passcode_required, bool):
        report['lock'] = 'locked' if passcode_required else 'unlocked'
    if isinstance(processes, list) and all(isinstance(process, dict) for process in processes):
        report['process'] = 'running' if processes else 'absent'
    if 'unknown' in report.values():
        report['next_step'] = 'unknown'
        return report, 2
    if report['app'] == 'missing':
        report['next_step'] = 'app_missing'
    elif report['process'] == 'running':
        report['next_step'] = 'try_running_app'
    elif report['runner'] == 'missing':
        report['next_step'] = (
            'unlock_for_runner_and_launch' if report['lock'] == 'locked' else 'install_runner_and_launch'
        )
    else:
        report['next_step'] = 'unlock_for_launch' if report['lock'] == 'locked' else 'try_launch'
    return report, 1 if 'missing' in report.values() else 0


def verify_runner_provisioning(runner: Path, device: str | None) -> None:
    try:
        decoded = subprocess.run(
            ['/usr/bin/security', 'cms', '-D', '-i', str(runner / 'embedded.mobileprovision')],
            capture_output=True, check=True, timeout=15,
        )
        profile = plistlib.loads(decoded.stdout)
        expiration = profile['ExpirationDate']
        devices = profile['ProvisionedDevices']
        if (not isinstance(expiration, datetime) or not isinstance(devices, list)
                or not all(isinstance(value, str) for value in devices)):
            raise ValueError
    except (OSError, ValueError, KeyError, TypeError, ExpatError, subprocess.SubprocessError):
        raise RunnerUnavailableError('Cannot read the iPhoneOS test runner provisioning profile') from None
    if expiration.tzinfo is None:
        expiration = expiration.replace(tzinfo=timezone.utc)
    if expiration <= datetime.now(timezone.utc):
        raise RunnerUnavailableError('The iPhoneOS test runner provisioning profile has expired')
    if device is None:
        return
    udid = hardware_udid(device)
    if udid.casefold() not in {value.casefold() for value in devices}:
        raise RunnerUnavailableError('The iPhoneOS test runner provisioning profile does not include the target device')


def hardware_udid(device: str) -> str:
    hardware = read_device_info(device, 'details').get('hardwareProperties')
    udid = hardware.get('udid') if isinstance(hardware, dict) else None
    if not isinstance(udid, str) or not udid:
        raise RunnerUnavailableError('Cannot read the target device')
    return udid


def verify_runner(products: Path, device: str | None = None, *, selector: str = SELECTOR) -> None:
    runner = products.absolute() / RUNNER_PATH.removeprefix('__TESTROOT__/')
    test_bundle = runner / TEST_BUNDLE.removeprefix('__TESTHOST__/')
    if not test_bundle.is_dir():
        raise RunnerUnavailableError('Missing the iPhoneOS test runner or its XCTest bundle')
    try:
        subprocess.run(
            ['/usr/bin/codesign', '--verify', '--deep', '--strict', str(runner)],
            capture_output=True, check=True, timeout=15,
        )
    except (OSError, subprocess.SubprocessError):
        raise RunnerUnavailableError('Cannot verify the iPhoneOS test runner signature') from None
    try:
        symbols = subprocess.run(
            ['xcrun', 'nm', '-j', str(test_bundle / test_bundle.stem)],
            capture_output=True, check=True, timeout=15,
        )
        names = subprocess.run(
            ['xcrun', 'swift-demangle'], input=symbols.stdout, capture_output=True, check=True, timeout=15,
        )
    except (OSError, subprocess.SubprocessError):
        raise RunnerUnavailableError('Cannot inspect the iPhoneOS test runner tests') from None
    expected = f'@objc {test_bundle.stem}.{selector.replace("/", ".")}() '.encode()
    if not any(name.startswith(expected) for name in names.stdout.splitlines()):
        raise RunnerUnavailableError('The iPhoneOS test runner does not contain the required test')
    verify_runner_provisioning(runner, device)


def prepare(source: Path, destination: Path, trial_id: UUID | None, *, device: str | None = None,
            transmit: bool = False) -> None:
    if transmit and trial_id is None:
        raise ValueError('Transmission requires the UUID of an existing isolated trial')
    with source.open('rb') as stream:
        plan = plistlib.load(stream)
    configurations = plan['TestConfigurations']
    if len(configurations) != 1 or not configurations[0]['IsEnabled']:
        raise ValueError('Expected one enabled shared scheme test configuration')
    configuration = configurations[0]
    ui_targets = [target for target in configuration['TestTargets'] if target.get('IsUITestBundle') is True]
    if len(ui_targets) != 1:
        raise ValueError('Expected one iOS UI test target')
    target = ui_targets[0]
    if (target.get('BlueprintName'), target.get('TestHostBundleIdentifier'), target.get('TestHostPath'),
            target.get('TestBundlePath'), target.get('UITargetAppPath')) != (
            'RideIntercomUITests', RUNNER_ID, RUNNER_PATH, TEST_BUNDLE, APP_PATH):
        raise ValueError('Expected the generated iPhoneOS plan for RideIntercom')
    selector = STATUS_SELECTOR if trial_id is None else SELECTOR
    if transmit:
        selector = TRANSMIT_SELECTOR
    verify_runner(source.parent, device, selector=selector)

    # Keep Xcode's identity and test policies, and supply all launch inputs below.
    target = {key: target[key] for key in (
        'BlueprintName', 'BlueprintProviderName', 'BlueprintProviderRelativePath',
        'BundleIdentifiersForCrashReportEmphasis', 'ClangProfileDataDirectoryPath',
        'DefaultTestExecutionTimeAllowance', 'DiagnosticCollectionPolicy',
        'IsMemoryTaggingAddressSanitizerEnabled', 'IsUITestBundle', 'IsXCTRunnerHostedTestBundle',
        'PreferredScreenCaptureFormat', 'ProcessNamesForCrashReportCollection', 'ProductModuleName',
        'TestHostBundleIdentifier', 'TestLanguage', 'TestRegion', 'TestTimeoutsEnabled',
        'ToolchainsSettingValue', 'UITargetAppPerformanceAntipatternCheckerEnabled',
    ) if key in target}
    environment = ({'RIDEINTERCOM_CHECK_INSTALLED_INTERNET_STATUS': '1'} if trial_id is None
                   else {'RIDEINTERCOM_INSTALLED_TRIAL_ID': str(trial_id)})
    if transmit:
        environment['RIDEINTERCOM_INSTALLED_TRIAL_TRANSMIT'] = '1'
    target.update(UseDestinationArtifacts=True, TestBundleDestinationRelativePath=TEST_BUNDLE,
                  UITargetAppBundleIdentifier=APP_ID, OnlyTestIdentifiers=[selector],
                  EnvironmentVariables=environment,
                  SystemAttachmentLifetime='keepNever', UserAttachmentLifetime='keepNever')
    destination_configuration = {key: configuration[key] for key in ('IsEnabled', 'Name') if key in configuration}
    destination_configuration['TestTargets'] = [target]
    plan = {key: plan[key] for key in ('ContainerInfo', 'TestPlan', '__xctestrun_metadata__') if key in plan}
    plan['TestConfigurations'] = [destination_configuration]
    with destination.open('xb') as stream:
        plistlib.dump(plan, stream)


def run_internet_status(plan: Path, device: str, expected_build: str, log: Path) -> int:
    udid = hardware_udid(device)
    apps = installed_apps(device) or {}
    before = installed_build(apps)
    if before != expected_build or RUNNER_ID not in apps:
        print(json.dumps({'before_build': before, 'after_build': None, 'result': 'unexpected_app_or_runner'}))
        return 2
    command = ['xcodebuild', 'test-without-building', '-xctestrun', str(plan),
               '-destination', f'platform=iOS,id={udid}', '-parallel-testing-enabled', 'NO']
    with os.fdopen(os.open(log, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as stream:
        try:
            test_code = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, check=False,
                                       timeout=120).returncode
        except subprocess.TimeoutExpired:
            test_code = None
    after = installed_build(installed_apps(device) or {})
    if after != before:
        status, exit_code = 'build_unverified', 2
    elif test_code is None:
        status, exit_code = 'test_timed_out', 2
    elif test_code:
        status, exit_code = 'test_failed', test_code
    else:
        with log.open('rb') as stream:
            authorized = any(line.strip() == b'RIDE_INSTALLED_INTERNET_AUTHORIZED' for line in stream)
        status, exit_code = ('authorized', 0) if authorized else ('result_unverified', 2)
    print(json.dumps({'before_build': before, 'after_build': after, 'result': status}))
    return exit_code


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check-device', metavar='DESTINATION',
                        help='read the installed bundles, lock state, and RideCom process via Xcode')
    parser.add_argument('--device', metavar='DESTINATION',
                        help='check the runner provisioning profile against this device before writing the plan')
    parser.add_argument('--internet-status', action='store_true',
                        help='check Internet service without opening a trial call')
    parser.add_argument('--transmit', action='store_true',
                        help='prepare bounded transmission in an already-running isolated trial')
    parser.add_argument('--expected-build', help='require this installed app build before and after an Internet status test')
    parser.add_argument('--run-log', type=Path, help='explicitly run the Internet status test and save its private log here')
    parser.add_argument('source', nargs='?', type=Path, help='iPhoneOS xctestrun generated by RideIntercom build-for-testing')
    parser.add_argument('destination', nargs='?', type=Path, help='new xctestrun to create')
    parser.add_argument('trial_id', nargs='?', type=UUID, help='non-secret UUID identifying the test group for this run')
    args = parser.parse_args()
    if args.check_device is not None:
        if args.device is not None or args.internet_status or args.transmit or any(
            value is not None for value in (args.source, args.destination, args.trial_id,
                                            args.expected_build, args.run_log)
        ):
            parser.error('--check-device is separate from test plan generation')
        report, status = check_device(args.check_device)
        print(json.dumps(report))
        parser.exit(status)
    if args.source is None or args.destination is None or args.internet_status == (args.trial_id is not None):
        parser.error('expected source and destination with either trial_id or --internet-status, or --check-device')
    if args.transmit and args.trial_id is None:
        parser.error('--transmit requires trial_id')
    if args.run_log is not None:
        if not args.internet_status or args.device is None or args.expected_build is None:
            parser.error('--run-log requires --internet-status, --device, and --expected-build')
        if not valid_build(args.expected_build):
            parser.error('--expected-build must be a numeric Build from --check-device')
    elif args.expected_build is not None:
        parser.error('--expected-build requires --run-log')
    try:
        prepare(args.source, args.destination, args.trial_id, device=args.device, transmit=args.transmit)
    except RunnerUnavailableError as error:
        parser.exit(2, f'{error}. Use the products from the shared scheme build-for-testing.\n')
    except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException):
        parser.exit(2, 'Cannot prepare the installed-app test plan. Check the iPhoneOS source and new destination.\n')
    if args.run_log is not None:
        try:
            parser.exit(run_internet_status(args.destination, args.device, args.expected_build, args.run_log))
        except (OSError, ValueError, subprocess.SubprocessError):
            parser.exit(2, 'Cannot run the installed-app status test. Check the device and new private log path.\n')


if __name__ == '__main__':
    main()
