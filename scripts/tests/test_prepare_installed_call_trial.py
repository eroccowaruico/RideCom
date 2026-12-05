from __future__ import annotations

import json
import plistlib
import subprocess
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from typing import BinaryIO
from unittest.mock import Mock, patch
from uuid import UUID

from scripts import prepare_installed_call_trial as installed_trial


class InstalledCallTrialPlanTests(unittest.TestCase):
    def setUp(self) -> None:
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.source = Path(root.name) / 'generated.xctestrun'
        self.destination = Path(root.name) / 'installed.xctestrun'
        self.trial = UUID('ca422e94-e64e-43a7-86da-8d4c98b15df7')
        self.runner = Path(root.name) / 'Debug-Validation-iphoneos' / 'RideIntercomUITests-Runner.app'
        self.test_bundle = self.runner / 'PlugIns' / 'RideIntercomUITests.xctest'
        self.target = {
            'BlueprintName': 'RideIntercomUITests',
            'IsUITestBundle': True,
            'TestHostBundleIdentifier': installed_trial.RUNNER_ID,
            'TestHostPath': installed_trial.RUNNER_PATH,
            'TestBundlePath': installed_trial.TEST_BUNDLE,
            'UITargetAppPath': installed_trial.APP_PATH,
            'DependentProductPaths': [installed_trial.RUNNER_PATH, installed_trial.APP_PATH],
            'CommandLineArguments': ['synthetic-runner-argument'],
            'TestingEnvironmentVariables': {'EXAMPLE_RUNNER_OVERRIDE': 'synthetic-runner-value'},
            'UITargetAppEnvironmentVariables': {'EXAMPLE': '1'},
            'UITargetAppCommandLineArguments': ['--example'],
            'SkipTestIdentifiers': ['OtherTests'],
            'FutureLaunchInput': ['synthetic-launch-override'],
            'TestTimeoutsEnabled': True,
        }

    def write_source(self) -> None:
        self.source.write_bytes(plistlib.dumps({
            '__xctestrun_metadata__': {'FormatVersion': 2},
            'FuturePlanInput': 'synthetic-plan-override',
            'TestConfigurations': [
                {'IsEnabled': True, 'Name': 'Default', 'FutureConfigurationInput': 'synthetic-configuration-override',
                 'TestTargets': [{'BlueprintName': 'RideIntercomTests'}, self.target]},
            ],
        }))

    @patch.object(installed_trial, 'subprocess')
    @patch.object(installed_trial, 'hardware_udid', return_value='test-device')
    @patch.object(installed_trial, 'installed_apps')
    def test_internet_status_stops_before_xcode_if_build_differs(
        self, apps: Mock, _udid: Mock, commands: Mock
    ) -> None:
        apps.return_value = {installed_trial.APP_ID: {'bundleVersion': '3374'}, installed_trial.RUNNER_ID: {}}
        log = self.destination.with_suffix('.log')
        with patch('builtins.print') as output:
            self.assertEqual(installed_trial.run_internet_status(self.destination, 'device', '2937', log), 2)
        self.assertEqual(json.loads(output.call_args.args[0])['result'], 'unexpected_app_or_runner')
        commands.run.assert_not_called()
        self.assertFalse(log.exists())

    @patch.object(installed_trial, 'hardware_udid', return_value='test-device')
    @patch.object(installed_trial, 'installed_apps')
    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_internet_status_requires_matching_build_and_authorization_result(
        self, run: Mock, apps: Mock, _udid: Mock
    ) -> None:
        before = {installed_trial.APP_ID: {'bundleVersion': '3374'}, installed_trial.RUNNER_ID: {}}
        changed = {installed_trial.APP_ID: {'bundleVersion': '3375'}, installed_trial.RUNNER_ID: {}}
        for name, after, marker, xcode_code, code, status in [
            ('success', before, True, 0, 0, 'authorized'),
            ('changed', changed, True, 0, 2, 'build_unverified'),
            ('unavailable', None, True, 0, 2, 'build_unverified'),
            ('no-marker', before, False, 0, 2, 'result_unverified'),
            ('failed', before, True, 65, 65, 'test_failed'),
            ('timed-out', before, True, None, 2, 'test_timed_out'),
        ]:
            with self.subTest(name=name):
                apps.side_effect = [before, after]

                def write_result(
                    command: list[str], *, stdout: BinaryIO, authorized: bool = marker,
                    result_code: int | None = xcode_code, **_options: object
                ) -> subprocess.CompletedProcess[bytes]:
                    if authorized:
                        stdout.write(b'RIDE_INSTALLED_INTERNET_AUTHORIZED\n')
                    if result_code is None:
                        raise subprocess.TimeoutExpired(command, 120)
                    return subprocess.CompletedProcess(command, result_code)

                run.side_effect = write_result
                log = self.destination.with_suffix(f'.{name}.log')
                with patch('builtins.print') as output:
                    self.assertEqual(installed_trial.run_internet_status(self.destination, 'device', '3374', log), code)
                report = json.loads(output.call_args.args[0])
                self.assertEqual(report['before_build'], '3374')
                self.assertEqual(report['result'], status)
                self.assertEqual(log.stat().st_mode & 0o777, 0o600)

    @patch.object(installed_trial, 'prepare')
    @patch.object(installed_trial, 'run_internet_status')
    def test_run_log_without_expected_build_never_executes_the_trial(self, run: Mock, prepare: Mock) -> None:
        args = ['prepare', '--internet-status', '--device', 'test-device', '--run-log', 'private.log',
                str(self.source), str(self.destination)]
        with patch('sys.argv', args), patch('sys.stderr'), self.assertRaises(SystemExit) as stopped:
            installed_trial.main()
        self.assertEqual(stopped.exception.code, 2)
        prepare.assert_not_called()
        run.assert_not_called()

    @staticmethod
    def verified_runner_responses() -> list:
        return [
            subprocess.CompletedProcess([], 0, b'', b''),
            subprocess.CompletedProcess([], 0, b'synthetic symbols', b''),
            subprocess.CompletedProcess([], 0, b'@objc RideIntercomUITests.BackgroundCallLifecycleUITests.'
                                        b'testStartSavedTrialGroupMuted() throws -> ()\n', b''),
        ]

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_selects_only_installed_artifacts_and_does_not_configure_product(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        original = self.source.read_bytes()
        run.side_effect = self.provisioning_responses(datetime(2099, 1, 1), ['synthetic-hardware-udid'])[:-1]
        installed_trial.prepare(self.source, self.destination, self.trial)
        signature_call, symbols_call, demangle_call, profile_call = run.call_args_list
        self.assertIn(str(self.runner), signature_call.args[0])
        self.assertIn(str(self.test_bundle / self.test_bundle.stem), symbols_call.args[0])
        self.assertEqual(demangle_call.kwargs['input'], b'synthetic symbols')
        self.assertEqual(profile_call.args[0][:3], ['/usr/bin/security', 'cms', '-D'])
        self.assertTrue(all(call.kwargs['capture_output'] for call in run.call_args_list))
        result = plistlib.loads(self.destination.read_bytes())
        self.assertEqual(result['__xctestrun_metadata__'], {'FormatVersion': 2})
        self.assertNotIn('FuturePlanInput', result)
        self.assertNotIn('FutureConfigurationInput', result['TestConfigurations'][0])
        target, = result['TestConfigurations'][0]['TestTargets']
        self.assertNotIn('FutureLaunchInput', target)
        self.assertIs(target['TestTimeoutsEnabled'], True)
        self.assertIs(target['UseDestinationArtifacts'], True)
        self.assertEqual(target['UITargetAppBundleIdentifier'], installed_trial.APP_ID)
        self.assertEqual(target['TestHostBundleIdentifier'], installed_trial.RUNNER_ID)
        self.assertEqual(target['TestBundleDestinationRelativePath'], installed_trial.TEST_BUNDLE)
        self.assertEqual(target['OnlyTestIdentifiers'], [installed_trial.SELECTOR])
        self.assertEqual(target['EnvironmentVariables'], {'RIDEINTERCOM_INSTALLED_TRIAL_ID': str(self.trial)})
        self.assertEqual(target['SystemAttachmentLifetime'], 'keepNever')
        for key in ('TestHostPath', 'TestBundlePath', 'UITargetAppPath', 'DependentProductPaths',
                    'CommandLineArguments', 'TestingEnvironmentVariables', 'UITargetAppEnvironmentVariables',
                    'UITargetAppCommandLineArguments', 'SkipTestIdentifiers'):
            self.assertNotIn(key, target)
        self.assertEqual(self.source.read_bytes(), original)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_transmit_plan_preserves_only_the_explicit_trial_and_selector(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        responses = self.provisioning_responses(datetime(2099, 1, 1), ['synthetic-hardware-udid'])[:-1]
        responses[2] = subprocess.CompletedProcess(
            [], 0, b'@objc RideIntercomUITests.BackgroundCallLifecycleUITests.'
            b'testTransmitInInstalledTrialGroup() throws -> ()\n', b'',
        )
        run.side_effect = responses
        installed_trial.prepare(self.source, self.destination, self.trial, transmit=True)
        plan = plistlib.loads(self.destination.read_bytes())
        target, = plan['TestConfigurations'][0]['TestTargets']
        self.assertEqual(target['OnlyTestIdentifiers'], [installed_trial.TRANSMIT_SELECTOR])
        self.assertIs(target['UseDestinationArtifacts'], True)
        self.assertEqual(target['EnvironmentVariables'], {
            'RIDEINTERCOM_INSTALLED_TRIAL_ID': str(self.trial), 'RIDEINTERCOM_INSTALLED_TRIAL_TRANSMIT': '1',
        })
        self.assertNotIn('UITargetAppEnvironmentVariables', target)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_internet_status_uses_only_the_installed_app_selector(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        responses = self.provisioning_responses(datetime(2099, 1, 1), ['synthetic-hardware-udid'])[:-1]
        responses[2] = subprocess.CompletedProcess(
            [], 0, b'@objc RideIntercomUITests.BackgroundCallLifecycleUITests.'
            b'testCheckInstalledInternetService() throws -> ()\n', b'',
        )
        run.side_effect = responses
        installed_trial.prepare(self.source, self.destination, None)
        plan = plistlib.loads(self.destination.read_bytes())
        target, = plan['TestConfigurations'][0]['TestTargets']
        self.assertIs(target['UseDestinationArtifacts'], True)
        self.assertEqual(target['OnlyTestIdentifiers'], [installed_trial.STATUS_SELECTOR])
        self.assertEqual(target['EnvironmentVariables'], {'RIDEINTERCOM_CHECK_INSTALLED_INTERNET_STATUS': '1'})
        self.assertNotIn('UITargetAppEnvironmentVariables', target)
        self.assertNotIn('UITargetAppCommandLineArguments', target)
        self.assertEqual(target['SystemAttachmentLifetime'], 'keepNever')

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_refuses_plan_when_the_runner_or_test_bundle_is_missing(self, run: Mock) -> None:
        self.write_source()
        for runner_exists in (False, True):
            with self.subTest(runner_exists=runner_exists):
                if runner_exists:
                    self.runner.mkdir(parents=True)
                with self.assertRaises(ValueError):
                    installed_trial.prepare(self.source, self.destination, self.trial)
                self.assertFalse(self.destination.exists())
        run.assert_not_called()

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_refuses_plan_when_the_runner_signature_cannot_be_verified(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        run.side_effect = subprocess.CalledProcessError(1, 'synthetic', stderr='synthetic-private-path')
        with self.assertRaisesRegex(ValueError, '^Cannot verify the iPhoneOS test runner signature$'):
            installed_trial.prepare(self.source, self.destination, self.trial)
        self.assertFalse(self.destination.exists())

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_refuses_signed_runner_without_the_required_xctest(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        run.return_value = subprocess.CompletedProcess([], 0, b'', b'')
        with self.assertRaisesRegex(ValueError, '^The iPhoneOS test runner does not contain the required test$'):
            installed_trial.prepare(self.source, self.destination, self.trial)
        self.assertFalse(self.destination.exists())

    def test_refuses_simulator_artifacts(self) -> None:
        self.target['TestHostPath'] = installed_trial.RUNNER_PATH.replace('iphoneos', 'iphonesimulator')
        self.write_source()
        with self.assertRaises(ValueError):
            installed_trial.prepare(self.source, self.destination, self.trial)
        self.assertFalse(self.destination.exists())

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_refuses_to_overwrite_a_plan(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        original = self.source.read_bytes()
        run.side_effect = self.provisioning_responses(datetime(2099, 1, 1), ['synthetic-hardware-udid'])[:-1]
        with self.assertRaises(FileExistsError):
            installed_trial.prepare(self.source, self.source, self.trial)
        self.assertEqual(self.source.read_bytes(), original)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_checks_the_connected_device_before_writing_the_plan(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        run.side_effect = self.provisioning_responses(datetime(2099, 1, 1), ['synthetic-hardware-udid'])
        installed_trial.prepare(self.source, self.destination, self.trial, device='synthetic-destination')
        self.assertTrue(self.destination.is_file())
        profile_call, detail_call = run.call_args_list[-2:]
        self.assertEqual(profile_call.args[0], [
            '/usr/bin/security', 'cms', '-D', '-i', str(self.runner / 'embedded.mobileprovision'),
        ])
        self.assertTrue(profile_call.kwargs['capture_output'])
        self.assertEqual(detail_call.args[0][:5], ['xcrun', 'devicectl', 'device', 'info', 'details'])
        self.assertIn('synthetic-destination', detail_call.args[0])

    def provisioning_responses(self, expiration: datetime, devices: list[str]) -> list:
        return self.verified_runner_responses() + [
            subprocess.CompletedProcess([], 0, plistlib.dumps({
                'ExpirationDate': expiration, 'ProvisionedDevices': devices,
            }), b'synthetic-profile-error'),
            subprocess.CompletedProcess([], 0, json.dumps({
                'result': {'hardwareProperties': {'udid': 'SYNTHETIC-HARDWARE-UDID'}},
            }), 'synthetic-device-error'),
        ]

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_refuses_expired_or_unlisted_profile_before_writing_the_plan(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        for expiration, devices, message in [
            (datetime(2000, 1, 1), ['synthetic-hardware-udid'], 'expired'),
            (datetime(2099, 1, 1), ['other-hardware-udid'], 'does not include'),
        ]:
            with self.subTest(message=message):
                run.side_effect = self.provisioning_responses(expiration, devices)
                with self.assertRaisesRegex(ValueError, message):
                    installed_trial.prepare(self.source, self.destination, self.trial, device='synthetic-destination')
                self.assertFalse(self.destination.exists())

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_refuses_expired_profile_without_a_connected_device(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        run.side_effect = self.provisioning_responses(datetime(2000, 1, 1), ['synthetic-hardware-udid'])[:-1]
        with self.assertRaisesRegex(ValueError, 'profile has expired'):
            installed_trial.prepare(self.source, self.destination, self.trial)
        self.assertFalse(self.destination.exists())

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_refuses_unreadable_device_or_profile_without_echoing_details(self, run: Mock) -> None:
        self.test_bundle.mkdir(parents=True)
        self.write_source()
        verified_runner = self.verified_runner_responses()
        profile = self.provisioning_responses(datetime(2099, 1, 1), ['synthetic-hardware-udid'])[-2]
        for responses, message in [
            ([profile, subprocess.TimeoutExpired('synthetic-private-device', 1)], 'Cannot read the target device'),
            ([subprocess.CompletedProcess([], 0, b'synthetic-private-profile', b'')],
             'Cannot read the iPhoneOS test runner provisioning profile'),
        ]:
            with self.subTest(message=message):
                run.side_effect = verified_runner + responses
                with self.assertRaisesRegex(ValueError, f'^{message}$'):
                    installed_trial.prepare(self.source, self.destination, self.trial, device='synthetic-destination')
                self.assertFalse(self.destination.exists())


class InstalledCallTrialDeviceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.apps = [
            {'bundleIdentifier': installed_trial.APP_ID, 'bundleVersion': '2440'},
            {'bundleIdentifier': installed_trial.RUNNER_ID, 'bundleVersion': 'not-reported'},
        ]
        self.device = 'synthetic-destination'

    def response(self, result: object) -> subprocess.CompletedProcess[str]:
        return subprocess.CompletedProcess([], 0, json.dumps({'result': result}), 'synthetic-personal-data')

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_reports_installed_artifacts_and_locked_state(self, run: Mock) -> None:
        run.side_effect = [
            self.response({'apps': self.apps}), self.response({'passcodeRequired': True}),
            self.response({'runningProcesses': [{'executable': 'synthetic-private-path'}]}),
        ]
        report, status = installed_trial.check_device(self.device)
        self.assertEqual(report, {
            'app': 'installed', 'app_build': '2440', 'runner': 'installed', 'lock': 'locked', 'process': 'running',
            'next_step': 'try_running_app',
        })
        self.assertEqual(status, 0)
        self.assertEqual(run.call_count, 3)
        self.assertIn('RideIntercom.app/RideIntercom', run.call_args_list[2].args[0])
        for call, command in zip(run.call_args_list, ('apps', 'lockState', 'processes')):
            self.assertEqual(call.args[0][:5], ['xcrun', 'devicectl', 'device', 'info', command])
            self.assertIn(self.device, call.args[0])
            self.assertTrue(call.kwargs['capture_output'])

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_missing_runner_is_visible_while_app_is_installed(self, run: Mock) -> None:
        run.side_effect = [
            self.response({'apps': self.apps[:1]}), self.response({'passcodeRequired': True}),
            self.response({'runningProcesses': []}),
        ]
        report, status = installed_trial.check_device(self.device)
        self.assertEqual(report, {
            'app': 'installed', 'app_build': '2440', 'runner': 'missing', 'lock': 'locked', 'process': 'absent',
            'next_step': 'unlock_for_runner_and_launch',
        })
        self.assertEqual(status, 1)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_unreadable_inventory_does_not_report_missing_artifacts(self, run: Mock) -> None:
        run.side_effect = [
            subprocess.TimeoutExpired('synthetic', 1), self.response({'passcodeRequired': True}),
            self.response({'runningProcesses': []}),
        ]
        report, status = installed_trial.check_device(self.device)
        self.assertEqual(report, {
            'app': 'unknown', 'app_build': None, 'runner': 'unknown', 'lock': 'locked', 'process': 'absent',
            'next_step': 'unknown',
        })
        self.assertEqual(status, 2)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_unreadable_process_state_does_not_claim_app_is_inactive(self, run: Mock) -> None:
        run.side_effect = [
            self.response({'apps': self.apps}), self.response({'passcodeRequired': True}),
            subprocess.TimeoutExpired('synthetic', 1),
        ]
        report, status = installed_trial.check_device(self.device)
        self.assertEqual(report['process'], 'unknown')
        self.assertEqual(report['next_step'], 'unknown')
        self.assertEqual(status, 2)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_installed_app_without_process_needs_unlock_even_with_runner(self, run: Mock) -> None:
        for locked, next_step in [(True, 'unlock_for_launch'), (False, 'try_launch')]:
            with self.subTest(locked=locked):
                run.side_effect = [
                    self.response({'apps': self.apps}), self.response({'passcodeRequired': locked}),
                    self.response({'runningProcesses': []}),
                ]
                report, status = installed_trial.check_device(self.device)
                self.assertEqual(report['next_step'], next_step)
                self.assertEqual(status, 0)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_running_app_can_be_tried_without_installing_a_runner_while_locked(self, run: Mock) -> None:
        run.side_effect = [
            self.response({'apps': self.apps[:1]}), self.response({'passcodeRequired': True}),
            self.response({'runningProcesses': [{}]}),
        ]
        report, status = installed_trial.check_device(self.device)
        self.assertEqual(report['next_step'], 'try_running_app')
        self.assertEqual(status, 1)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_missing_testflight_app_is_not_treated_as_launchable(self, run: Mock) -> None:
        run.side_effect = [
            self.response({'apps': self.apps[1:]}), self.response({'passcodeRequired': False}),
            self.response({'runningProcesses': []}),
        ]
        report, status = installed_trial.check_device(self.device)
        self.assertEqual(report['next_step'], 'app_missing')
        self.assertEqual(status, 1)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_missing_runner_can_be_prepared_when_unlocked(self, run: Mock) -> None:
        run.side_effect = [
            self.response({'apps': self.apps[:1]}), self.response({'passcodeRequired': False}),
            self.response({'runningProcesses': []}),
        ]
        report, status = installed_trial.check_device(self.device)
        self.assertEqual(report['next_step'], 'install_runner_and_launch')
        self.assertEqual(status, 1)

    @patch('scripts.prepare_installed_call_trial.subprocess.run')
    def test_device_text_cannot_enter_the_report(self, run: Mock) -> None:
        self.apps[0]['bundleVersion'] = 'synthetic-personal-data'
        run.side_effect = [
            self.response({'apps': self.apps}), self.response({'passcodeRequired': 'synthetic-private'}),
            self.response({'runningProcesses': 'synthetic-private-process-data'}),
        ]
        report, status = installed_trial.check_device(self.device)
        self.assertEqual(report, {
            'app': 'installed', 'app_build': None, 'runner': 'installed', 'lock': 'unknown', 'process': 'unknown',
            'next_step': 'unknown',
        })
        self.assertEqual(status, 2)
