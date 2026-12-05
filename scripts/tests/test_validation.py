"""Exercise the real local runner without Xcode, devices, or network access."""
from __future__ import annotations

import importlib.util
import json
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from collections.abc import Generator, Sequence
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('validation', Path(__file__).resolve().parents[1] / 'validate.py')


class ValidationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if SPEC is None or SPEC.loader is None:
            raise ImportError('Unable to load validation runner')
        cls.module = importlib.util.module_from_spec(SPEC)
        SPEC.loader.exec_module(cls.module)
        from scripts import xcode_paths
        cls.paths = xcode_paths

    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.runner = self.module.Runner(Path(self.temporary.name) / 'run', timeout=1)

    def test_ipad_scheme_and_cli_select_the_same_cases(self) -> None:
        import xml.etree.ElementTree as ET

        schemes = self.module.ROOT / 'RideIntercom.xcodeproj/xcshareddata/xcschemes'
        regular_test, = ET.parse(schemes / 'RideIntercom.xcscheme').getroot().findall('TestAction')
        ipad_test, = ET.parse(schemes / f'{self.module.IPAD_SCHEME}.xcscheme').getroot().findall('TestAction')
        self.assertEqual(ipad_test.get('buildConfiguration'), regular_test.get('buildConfiguration'))
        regular_ui = next(target for target in regular_test.findall('Testables/TestableReference')
                          if target.findall('BuildableReference[@BlueprintName="RideIntercomUITests"]'))
        ipad_ui, = ipad_test.findall('Testables/TestableReference')
        self.assertEqual(len(ipad_ui.findall('BuildableReference[@BlueprintName="RideIntercomUITests"]')), 1)
        skipped = {item.get('Identifier') for item in regular_ui.findall('SkippedTests/Test')}
        selected = {item.get('Identifier') for item in ipad_ui.findall('SelectedTests/Test')}
        self.assertEqual(selected, {f'{test.split("/", 1)[1]}()' for test in self.module.IPAD_TESTS})
        self.assertTrue({f'{test.split("/", 1)[1]}()' for test in self.module.IPAD_ONLY_TESTS} <= skipped)

    def test_recovery_scheme_is_excluded_from_normal_ui_tests(self) -> None:
        import xml.etree.ElementTree as ET

        schemes = self.module.ROOT / 'RideIntercom.xcodeproj/xcshareddata/xcschemes'
        regular = ET.parse(schemes / 'RideIntercom.xcscheme')
        recovery = ET.parse(schemes / f'{self.module.RECOVERY_SCHEME}.xcscheme')
        tests_path = 'TestAction/Testables/TestableReference'
        normal_ui = next(target for target in regular.findall(tests_path)
                         if target.findall('BuildableReference[@BlueprintName="RideIntercomUITests"]'))
        identifier = self.module.RECOVERY_TEST.split('/', 1)[1] + '()'
        self.assertIn(identifier, {test.get('Identifier') for test in normal_ui.findall('SkippedTests/Test')})
        dedicated_target, = recovery.findall(tests_path)
        self.assertEqual(len(dedicated_target.findall('BuildableReference[@BlueprintName="RideIntercomUITests"]')), 1)
        self.assertEqual([test.get('Identifier') for test in dedicated_target.findall('SelectedTests/Test')],
                         [identifier])
        action, = recovery.findall('TestAction')
        self.assertEqual(action.get('buildConfiguration'), 'Debug-Validation')

    def test_storekit_plan_selects_local_catalog_and_isolated_fixture(self) -> None:
        import xml.etree.ElementTree as ET
        root = Path(__file__).resolve().parents[2]
        scheme = ET.parse(root / 'RideIntercom.xcodeproj/xcshareddata/xcschemes/RideIntercom-StoreKitTests.xcscheme')
        reference = scheme.find('TestAction/TestPlans/TestPlanReference')
        self.assertIsNotNone(reference)
        if reference is None:
            raise AssertionError('Missing test plan reference')
        plan_path = root / reference.attrib['reference'].removeprefix('container:')
        plan = json.loads(plan_path.read_text())
        options = plan['defaultOptions']
        catalog = plan_path.parent / options['storeKitConfiguration']['identifier']
        self.assertEqual(catalog.resolve(), (root / 'RideIntercomTests/Fixtures/LocalPurchases.storekit').resolve())
        self.assertTrue(catalog.is_file())
        environment = {v['key']: v['value'] for v in options['environmentVariableEntries']}
        self.assertEqual(environment['RIDEINTERCOM_LOCAL_TESTING'], '1')
        self.assertEqual(environment['RIDEINTERCOM_ACCOUNT_FIXTURE'], 'signed-out')
        target = plan['testTargets'][0]['target']
        self.assertEqual(target['name'], 'RideIntercomTests')
        self.assertEqual(target['identifier'], '93F300D82F93829D0046716D')
        self.assertEqual(target['containerPath'], 'container:RideIntercom.xcodeproj')

    def test_failure_blocks_dependent_but_not_independent_stage(self) -> None:
        self.assertFalse(self.runner.run('prepare', [sys.executable, '-c', 'raise SystemExit(3)']))
        marker = Path(self.temporary.name) / 'should-not-exist'
        self.assertFalse(self.runner.run('dependent', [sys.executable, '-c', f'open({str(marker)!r}, "w").close()'], needs=['prepare']))
        self.assertTrue(self.runner.run('independent', [sys.executable, '-c', 'print("ok")']))
        self.assertFalse(marker.exists())
        self.assertEqual(self.runner.results['dependent']['status'], 'blocked')
        self.assertNotEqual(self.runner.exit_code, 0)

    def test_missing_command_and_output_collision_are_failures(self) -> None:
        self.assertFalse(self.runner.run('missing', ['/no/such/rideintercom-command']))
        with self.assertRaises(FileExistsError):
            self.module.Runner(self.runner.out)

    def test_iphone_test_stage_has_its_own_limit_unless_one_is_requested(self) -> None:
        self.assertEqual(self.module.ios_tests_timeout({}), self.module.IOS_TESTS_SECONDS)
        self.assertGreater(self.module.IOS_TESTS_SECONDS, 8484)
        self.assertIsNone(self.module.ios_tests_timeout({'VALIDATION_TIMEOUT_SECONDS': '600'}))

    def test_explicit_iphone_ui_target_keeps_the_full_suite_timeout(self) -> None:
        ui_target = 'RideIntercomUITests'
        suite = 'RideIntercomTests/GroupRecoveryTests'
        cases = [
            ([], False, {}, self.module.IOS_TESTS_SECONDS),
            ([ui_target], False, {}, self.module.IOS_TESTS_SECONDS),
            ([ui_target], True, {}, self.module.IOS_TESTS_SECONDS),
            ([ui_target], True, {'VALIDATION_TIMEOUT_SECONDS': '600'}, None),
            ([suite], True, {}, None),
        ]
        with patch.object(self.module, 'SimulatorLease') as lease, \
             patch.object(self.module, 'boot_simulator'), \
             patch.object(self.runner, 'run', return_value=True), \
             patch.object(self.module, 'SimulatorAudioPin') as audio_pin, \
             patch.object(self.runner, 'xcode') as xcode:
            lease.return_value.prepare.return_value = 'test-phone'
            audio_pin.return_value.pin.return_value = 'fixture-audio'
            for tests, focused, environment, expected in cases:
                with self.subTest(tests=tests, focused=focused, environment=environment):
                    with patch.dict('os.environ', environment, clear=True):
                        self.module.run_iphone_tests(self.runner, 'fixture-runtime', tests, [], focused)
                    self.assertEqual(xcode.call_args.kwargs['timeout'], expected)

    def test_selected_ios_suites_keep_recovery_and_regular_width_on_their_own_stages(self) -> None:
        contact = 'RideIntercomTests/ContactReplyTests'
        design = 'RideIntercomUITests/DesignSystemCallUITests'
        recovery = 'RideIntercomUITests/RideIntercomUITests/testCorruptGroupStoreRecovery'
        ipad = self.module.IPAD_ONLY_TESTS[0]
        adaptive = 'RideIntercomUITests/AdaptiveInterfaceUITests/testListsAndSettingsKeepReadableWidth'
        partition = self.module.ios_test_selection
        self.assertEqual(partition([contact, design, recovery]), ([contact, design], [recovery], [ipad], []))
        self.assertEqual(partition([ipad + '()']), ([], [], [ipad], []))
        self.assertEqual(partition([contact]), ([contact], [], [], []))
        self.assertEqual(partition([adaptive]), ([adaptive], [], [adaptive], []))
        self.assertEqual(partition([contact, 'RideIntercomUITests/AdaptiveInterfaceUITests']),
                         ([contact, 'RideIntercomUITests/AdaptiveInterfaceUITests'], [], [adaptive], []))

    def test_iphone_audio_scheme_uses_the_same_preset_as_cli(self) -> None:
        import xml.etree.ElementTree as ET

        scheme = self.module.ROOT / 'RideIntercom.xcodeproj/xcshareddata/xcschemes/RideIntercom-iPhoneAudio.xcscheme'
        launch, = ET.parse(scheme).getroot().findall('LaunchAction')
        self.assertEqual([arg.attrib['argument'] for arg in launch.findall('CommandLineArguments/CommandLineArgument')
                          if arg.get('isEnabled') == 'YES'], ['python3', '-u', 'scripts/validate.py', 'ios-audio'])
        self.assertEqual(launch.get('customWorkingDirectory'), '$(SRCROOT)')

        def command(stage: str, argv: list[str], **_: object) -> bool:
            return self.runner.record(stage, argv, 'passed', 0, time.monotonic())

        with patch.object(sys, 'argv', ['validate.py', 'ios-audio']), \
             patch.object(self.module, 'Runner', return_value=self.runner), \
             patch.object(self.module, 'snapshot', side_effect=lambda out: (out / 'inputs.json').write_text('{}')), \
             patch.object(self.runner, 'run', side_effect=command), \
             patch.object(self.module, 'run_simulator_tests') as simulate, patch.dict(os.environ):
            self.assertEqual(self.module.main(), 0)
        selected = [self.module.UNAVAILABLE_INPUT_SUITE, *self.module.SIMULATOR_AUDIO_TESTS]
        simulate.assert_called_once_with(self.runner, 'ios-audio', selected)
        self.assertNotIn('node-toolchain', self.runner.results)
        self.assertNotIn('documentation', self.runner.results)
        self.assertNotIn('node --version', self.runner.results['environment']['command'][-1])
        self.assertEqual(self.module.ios_test_selection(selected),
                         (self.module.SIMULATOR_AUDIO_TESTS, [], [], [self.module.UNAVAILABLE_INPUT_SUITE]))

    def test_iphone_audio_rejects_unrelated_selectors(self) -> None:
        args = ['validate.py', 'ios-audio', '--only-testing', 'RideIntercomTests/GroupSettingsTests']
        with patch.object(sys, 'argv', args), \
             patch.object(self.module.argparse.ArgumentParser, 'error', side_effect=ValueError) as reject, \
             self.assertRaises(ValueError):
            self.module.main()
        reject.assert_called_once_with('ios-audio only accepts selectors for its audio tests')

    def test_unavailable_input_scheme_matches_the_normal_test_exclusion(self) -> None:
        import xml.etree.ElementTree as ET

        schemes = self.module.ROOT / 'RideIntercom.xcodeproj/xcshareddata/xcschemes'
        regular = ET.parse(schemes / 'RideIntercom.xcscheme')
        dedicated = ET.parse(schemes / f'{self.module.UNAVAILABLE_INPUT_SCHEME}.xcscheme')
        targets = 'TestAction/Testables/TestableReference'
        app_targets = 'BuildableReference[@BlueprintName="RideIntercomTests"]'
        normal_app = next(target for target in regular.findall(targets) if target.findall(app_targets))
        suite = self.module.UNAVAILABLE_INPUT_SUITE.split('/', 1)[1]
        skipped = {test.get('Identifier') for test in normal_app.findall('SkippedTests/Test')}
        self.assertIn(suite, skipped)
        self.assertNotIn('ColdNotificationResponseUITests', skipped)
        dedicated_app, = dedicated.findall(targets)
        self.assertEqual(len(dedicated_app.findall(app_targets)), 1)
        self.assertEqual([test.get('Identifier') for test in dedicated_app.findall('SelectedTests/Test')], [suite])

    def test_iphone_input_unavailable_runs_before_pinning_even_when_normal_audio_is_selected(self) -> None:
        target = 'RideIntercomTests'
        disabled = target + '/NativeCallStartFailureTests'
        method = disabled + '/disabledNativeInputBecomesAnAudioFailureAndTheCallCanStillEnd(mode:)'
        partition = self.module.ios_test_selection
        self.assertEqual(partition([method]), ([], [], [], [method]))
        self.assertEqual(partition([target]), ([target], [], [], [disabled]))
        with patch.object(self.module, 'SimulatorLease') as lease, \
             patch.object(self.module, 'boot_simulator'), \
             patch.object(self.runner, 'run', return_value=True), \
             patch.object(self.module, 'SimulatorAudioPin') as audio_pin, \
             patch.object(self.runner, 'xcode') as xcode:
            lease.return_value.prepare.return_value = 'test-phone'
            audio_pin.return_value.pin.return_value = 'fixture-audio'

            def run_suite(stage: str, destination: str, **kwargs: object) -> None:
                if stage == 'ios-input-unavailable':
                    audio_pin.assert_not_called()
                    self.assertEqual(kwargs['only'], [disabled])
                    self.assertEqual(kwargs['scheme'], self.module.UNAVAILABLE_INPUT_SCHEME)
                    self.runner.results[stage + '-build'] = {'status': 'passed'}
                    self.runner.results[stage + '-acceptance'] = {'status': 'failed'}
                else:
                    audio_pin.return_value.pin.assert_called_once()
                    self.assertEqual(kwargs['needs'],
                                     ['simulator-ready', 'simulator-appearance', 'webrtc-artifact',
                                      'simulator-audio-device'])
                    self.assertIsNone(kwargs['reuse_build'])

            xcode.side_effect = run_suite
            self.module.run_iphone_tests(self.runner, 'fixture-runtime', [target], [], True,
                                         unavailable_input_tests=[disabled])
            self.assertEqual([call.args[0] for call in xcode.call_args_list], ['ios-input-unavailable', 'ios-tests'])
            audio_pin.return_value.restore.assert_called_once()

    def test_mixed_iphone_ui_run_is_independent_of_app_result(self) -> None:
        app = 'RideIntercomTests/InputDiscontinuityTests'
        ui = 'RideIntercomUITests/RideIntercomUITestsLaunchTests'
        with patch.object(self.module, 'SimulatorLease') as lease, \
             patch.object(self.module, 'boot_simulator') as boot, \
             patch.object(self.runner, 'run', return_value=True), \
             patch.object(self.runner, 'xcode') as xcode:
            lease.return_value.prepare.return_value = 'test-phone'

            def run_batch(stage: str, destination: str, **kwargs: object) -> None:
                if stage == 'ios-tests':
                    self.assertEqual(kwargs['only'], [app])
                    self.runner.results[stage + '-build'] = {'status': 'passed'}
                    self.runner.record(stage + '-acceptance', [], 'failed', 1, time.monotonic())
                elif stage == 'ios-ui-tests':
                    self.assertEqual(kwargs['only'], [ui])
                    self.assertEqual(kwargs['reuse_build'], 'ios-tests')
                    self.assertEqual(kwargs['needs'], ['simulator-ready', 'simulator-appearance', 'webrtc-artifact',
                                                      'simulator-ui-ready', 'simulator-ui-appearance'])
                    self.runner.record(stage + '-acceptance', [], 'failed', 1, time.monotonic())
                else:
                    self.assertEqual(kwargs['only'], [self.module.RECOVERY_TEST])
                    self.assertEqual(kwargs['scheme'], self.module.RECOVERY_SCHEME)
                    self.assertNotIn('reuse_build', kwargs)
                    self.assertEqual(kwargs['needs'], ['simulator-ready', 'simulator-appearance', 'webrtc-artifact',
                                                      'simulator-recovery-ready', 'simulator-recovery-appearance'])

            xcode.side_effect = run_batch
            self.module.run_iphone_tests(self.runner, 'fixture-runtime', [app, ui], [self.module.RECOVERY_TEST], True)
            self.assertEqual([call.args[0] for call in xcode.call_args_list],
                             ['ios-tests', 'ios-ui-tests', 'ios-recovery'])
            self.assertEqual([call.args[2] for call in boot.call_args_list],
                             ['simulator', 'simulator-ui', 'simulator-recovery'])
            self.assertEqual(self.runner.exit_code, 1)

    def test_ios_targets_continue_after_test_failure_when_the_phone_simulator_was_released(self) -> None:
        from contextlib import nullcontext

        runner = self.runner
        (runner.out / 'simulator-runtimes.log').write_text('{"runtimes":[]}')
        runner.record('webrtc-artifact', [], 'passed', 0, time.monotonic())
        runner.record('ios-tests-host-preflight', [], 'passed', 0, time.monotonic())
        runner.record('ios-tests-acceptance', [], 'passed', 0, time.monotonic())
        runner.record('ios-ui-tests-acceptance', [], 'failed', 1, time.monotonic())
        with (patch.object(self.module, 'simulator_resource_root', return_value=runner.out),
              patch.object(self.module, 'exclusive_run', return_value=nullcontext()),
              patch.object(self.module, 'latest_runtime', side_effect=lambda _runtimes, platform, *_: platform),
              patch.object(self.module, 'run_iphone_tests', return_value=True) as iphone,
              patch.object(self.module, 'run_watch_tests') as watch,
              patch.object(self.module, 'SimulatorLease') as lease,
              patch.object(self.module, 'boot_simulator'),
              patch.object(runner, 'run', return_value=True),
              patch.object(runner, 'xcode') as xcode):
            lease.return_value.prepare.return_value = 'test-ipad'
            lease.return_value.cleanup.return_value = True
            self.module.run_simulator_tests(runner, 'ios', [])
            xcode.assert_called_once_with('ipad-tests', 'platform=iOS Simulator,id=test-ipad', only=self.module.IPAD_TESTS,
                                         needs=['webrtc-artifact', 'ipad-ready'], scheme=self.module.IPAD_SCHEME,
                                         verify_selection=False)
            watch.assert_called_once_with(runner, 'watchOS', [])
            self.assertEqual(runner.exit_code, 1)

            xcode.reset_mock()
            watch.reset_mock()
            iphone.return_value = False
            self.module.run_simulator_tests(runner, 'ios', [])
            xcode.assert_not_called()
            watch.assert_not_called()

    def test_iphone_audio_restore_failure_still_releases_the_owned_simulator(self) -> None:
        with patch.object(self.module, 'SimulatorLease') as lease, \
             patch.object(self.module, 'boot_simulator'), \
             patch.object(self.runner, 'run', return_value=True), \
             patch.object(self.module, 'SimulatorAudioPin') as audio_pin, \
             patch.object(self.runner, 'xcode'):
            lease.return_value.prepare.return_value = 'test-phone'
            audio_pin.return_value.pin.return_value = 'fixture-audio'
            audio_pin.return_value.restore.side_effect = subprocess.TimeoutExpired(['fixture'], 1)
            self.module.run_iphone_tests(self.runner, 'fixture-runtime', ['RideIntercomUITests'], [], False)
            lease.return_value.cleanup.assert_called_once_with('simulator-final')

        self.assertEqual(self.runner.results['simulator-audio-restore']['status'], 'failed')
        self.assertEqual(self.runner.exit_code, 1)

    def test_focused_live_audio_requires_simulator_audio_preparation(self) -> None:
        suite = 'RideIntercomTests/FiniteAudioCheckDeliveryTests'
        cases = [
            ('RideIntercomUITests/DesignSystemDiagnosticsUITests/testTXShowsLiveIsolationWithEffectsClosed', True),
            ('RideIntercomUITests/RideIntercomUITests/testReceiveMixShowsLiveIsolationAcrossCallSettings', True),
            (suite, True),
            (suite + '/nativeRecordingCheckUsesThePreparedGraphForTwoCycles()', True),
            (suite + '/nativeCallCaptureContinuesAfterPipelinePreparationAndRestart()', True),
            (suite + '/finiteRecordingSurvivesActorDelayAndTrimsAtFiveSeconds()', False),
        ]
        for selector, needs_audio in cases:
            with self.subTest(selector=selector), \
                 patch.object(self.module, 'SimulatorLease') as lease, \
                 patch.object(self.module, 'boot_simulator'), \
                 patch.object(self.runner, 'run', return_value=True), \
                 patch.object(self.module, 'SimulatorAudioPin') as audio_pin, \
                 patch.object(self.runner, 'xcode') as xcode:
                lease.return_value.prepare.return_value = 'test-phone'
                audio_pin.return_value.pin.return_value = 'fixture-audio'
                self.module.run_iphone_tests(self.runner, 'fixture-runtime', [selector], [], True)
                self.assertEqual(audio_pin.return_value.pin.call_count, int(needs_audio))
                self.assertEqual(audio_pin.return_value.restore.call_count, int(needs_audio))
                self.assertEqual('simulator-audio-device' in xcode.call_args.kwargs['needs'], needs_audio)

    def test_selected_results_identify_missing_selectors_and_unexpected_tests(self) -> None:
        cases = [{'nodeType': 'Test Case', 'nodeIdentifier': identifier, 'result': 'Passed'}
                 for identifier in ['ContactTests/reply(retrying:)', 'ContactTests/accept()', 'OtherTests/unrelated()']]
        result = {'testNodes': [{'nodeType': 'Test Plan', 'children': [
            {'nodeType': 'Unit test bundle', 'name': 'RideIntercomTests', 'children': [
                {'nodeType': 'Test Suite', 'children': cases}
            ]}
        ]}]}
        missing = 'RideIntercomTests/ContactTests/missing'
        selected = ['RideIntercomTests/ContactTests', 'RideIntercomTests/ContactTests/reply',
                    'RideIntercomTests/ContactTests/accept()', missing]
        coverage = self.module.test_selection_coverage(result, selected)
        self.assertEqual(coverage['selected'], selected)
        self.assertEqual(coverage['missing'], [missing])
        self.assertEqual(coverage['unexpected'], ['RideIntercomTests/OtherTests/unrelated()'])
        self.assertEqual(len(coverage['executed']), 3)

    def test_nested_swift_testing_selectors_preserve_suite_path_and_method_signature(self) -> None:
        matches = self.module.includes_test
        suite = 'RideIntercomTests/AppTests/RealtimeConversationTests'
        self.assertTrue(matches(suite, suite + '/receiverReports()'))
        self.assertTrue(matches(suite + '/receiverReports', suite + '/receiverReports()'))
        self.assertTrue(matches(suite + '/shortReplies', suite + '/shortReplies(sensitivity:)'))
        self.assertTrue(matches(suite + '/shortReplies(sensitivity:)', suite + '/shortReplies(sensitivity:)'))
        self.assertFalse(matches(suite + '/shortReplies()', suite + '/shortReplies(sensitivity:)'))
        self.assertFalse(matches(suite + '/shortReplies(duration:)', suite + '/shortReplies(sensitivity:)'))
        self.assertFalse(matches(suite + '/receiverReports()', 'RideIntercomTests/AppTests/OtherTests/receiverReports()'))

    def test_selection_is_a_separate_gate_even_when_xcode_succeeds(self) -> None:
        present = 'RideIntercomTests/ContactTests/accept'
        missing = 'RideIntercomTests/ContactTests/missing'
        case = {'nodeType': 'Test Case', 'nodeIdentifier': 'ContactTests/accept()', 'result': 'Passed'}
        result = {'testNodes': [{'nodeType': 'Unit test bundle', 'name': 'RideIntercomTests', 'children': [case]}]}
        def list_tests(stage: str, command: list[str], **kwargs: object) -> bool:
            self.assertNotIn('needs', kwargs)
            (self.runner.out / f'{stage}.log').write_text(json.dumps(result))
            return self.runner.record(stage, command, 'passed', 0, time.monotonic())
        with patch.object(self.runner, 'run', side_effect=list_tests):
            self.runner.check_test_selection('macos-tests', self.runner.out / 'macos.xcresult', [present, missing])
        evidence = json.loads((self.runner.out / 'macos-tests-selection.json').read_text())
        self.assertEqual(evidence['missing'], [missing])
        self.assertEqual(self.runner.results['macos-tests-selection']['status'], 'failed')
        self.assertEqual(self.runner.exit_code, 1)

    def test_one_missing_discovered_suite_fails_whole_target_selection(self) -> None:
        target = 'RideIntercomTests'
        present = {'kind': 'class', 'name': 'ContactTests', 'children': [{'kind': 'test', 'name': 'accept()'}]}
        missing = {'kind': 'class', 'name': 'AudioTests', 'children': [{'kind': 'test', 'name': 'records(mode:)'}]}
        listing = {'errors': [], 'values': [{'kind': 'plan', 'name': 'Validation', 'children': [
            {'kind': 'target', 'name': target, 'children': [present, missing]},
        ]}]}
        registered = self.module.enumerated_test_identifiers(listing)
        case = {'nodeType': 'Test Case', 'nodeIdentifier': 'ContactTests/accept', 'result': 'Passed'}
        result = {'testNodes': [{'nodeType': 'Unit test bundle', 'name': target, 'children': [case]}]}
        with patch.object(self.runner, 'run') as read_result:
            def list_executed(stage: str, command: list[str], **kwargs: object) -> bool:
                (self.runner.out / f'{stage}.log').write_text(json.dumps(result))
                return self.runner.record(stage, command, 'passed', 0, time.monotonic())
            read_result.side_effect = list_executed
            passed = self.runner.check_test_selection(
                'macos-tests', self.runner.out / 'macos.xcresult', [target], registered)
        self.assertFalse(passed)
        evidence = json.loads((self.runner.out / 'macos-tests-selection.json').read_text())
        self.assertEqual(evidence['missing'], [target + '/AudioTests/records(mode:)'])
        self.assertEqual(evidence['unexpected'], [])

    def test_focused_ios_routing_uses_only_requested_simulators(self) -> None:
        from contextlib import nullcontext
        contact = 'RideIntercomTests/ContactReplyTests'
        ipad = self.module.IPAD_ONLY_TESTS[0]
        runtimes = [
            {'isAvailable': True, 'name': 'iOS 27.2', 'version': '27.2', 'identifier': 'iOS-27-2-phone-only',
             'supportedDeviceTypes': [{'identifier': self.module.IPHONE_DEVICE_TYPE}]},
            {'isAvailable': True, 'name': 'iOS 27.2', 'version': '27.2', 'identifier': 'iOS-27-2',
             'supportedDeviceTypes': [{'identifier': self.module.IPAD_DEVICE_TYPE}]},
        ]
        (self.runner.out / 'simulator-runtimes.log').write_text(json.dumps({'runtimes': runtimes}))
        with patch.object(self.module, 'simulator_resource_root', return_value=self.runner.out), \
             patch.object(self.module, 'exclusive_run', return_value=nullcontext()), \
             patch.object(self.module, 'run_iphone_tests') as iphone, \
             patch.object(self.module, 'SimulatorLease') as lease, \
             patch.object(self.module, 'boot_simulator') as boot, \
             patch.object(self.runner, 'run', return_value=True), \
             patch.object(self.runner, 'xcode') as xcode:
            self.module.run_simulator_tests(self.runner, 'ios', [contact])
            iphone.assert_called_once_with(self.runner, 'iOS-27-2-phone-only', [contact], [], True,
                                           unavailable_input_tests=[])
            lease.assert_not_called()
            iphone.reset_mock()
            self.runner.results['webrtc-artifact'] = {'status': 'passed'}
            lease.return_value.prepare.return_value = 'test-ipad'
            self.module.run_simulator_tests(self.runner, 'ios-ui', [ipad])
            iphone.assert_not_called()
            lease.assert_called_once_with(self.runner, self.runner.out / 'reusable-ipad.json', stage='ipad')
            lease.return_value.prepare.assert_called_once_with('iOS-27-2', self.module.IPAD_DEVICE_TYPE)
            boot.assert_called_once_with(self.runner, 'test-ipad', 'ipad')
            xcode.assert_called_once_with('ipad-tests', 'platform=iOS Simulator,id=test-ipad', only=[ipad],
                                         needs=['webrtc-artifact', 'ipad-ready'], scheme=self.module.IPAD_SCHEME,
                                         verify_selection=True)

    def test_full_ios_run_can_create_each_managed_simulator_from_empty_inventory(self) -> None:
        from scripts import test_lifecycle

        devices: list[test_lifecycle.SimulatorDevice] = []
        personal_simulator: test_lifecycle.SimulatorDevice = {
            'name': 'Unrelated Fixture', 'udid': 'unrelated', 'state': 'Booted',
        }
        runtimes = {'runtimes': [
            {'isAvailable': True, 'name': 'iOS', 'version': '27.2', 'identifier': 'fixture-ios-phone-only',
             'supportedDeviceTypes': [{'identifier': 'fixture-phone'}]},
            {'isAvailable': True, 'name': 'iOS', 'version': '27.2', 'identifier': 'fixture-ios',
             'supportedDeviceTypes': [{'identifier': 'fixture-phone'}, {'identifier': 'fixture-ipad'}]},
            {'isAvailable': True, 'name': 'watchOS', 'version': '27.2', 'identifier': 'fixture-watchos',
             'supportedDeviceTypes': [{'identifier': 'fixture-watch'}]},
        ]}
        original_run = self.runner.run

        def run_simctl(stage: str, argv: list[str], *, timeout: int, needs: Sequence[str] = ()) -> bool:
            operation, *arguments = argv[2:]
            output = ''
            if operation == 'list':
                output = json.dumps(runtimes)
            elif operation == 'create':
                name, device_type, runtime = arguments
                output = f'fixture-{len(devices) + 1}'
                devices.append({'name': name, 'udid': output, 'state': 'Shutdown', 'isAvailable': True,
                                'deviceTypeIdentifier': device_type, 'runtime': runtime})
            elif operation in ('boot', 'shutdown'):
                device = next(device for device in devices if device['udid'] == arguments[0])
                device['state'] = 'Booted' if operation == 'boot' else 'Shutdown'
            return original_run(stage, [sys.executable, '-c', f'print({output!r})'],
                                needs=needs, timeout=timeout)

        def xcode(stage: str, destination: str, **kwargs: object) -> None:
            self.runner.record(stage + '-acceptance', [destination], 'passed', 0, time.monotonic())

        self.runner.record('swift-toolchain', [], 'passed', 0, time.monotonic())
        self.runner.record('webrtc-artifact', [], 'passed', 0, time.monotonic())
        with (
            patch.object(self.module, 'simulator_resource_root', return_value=self.runner.out / 'leases'),
            patch.object(test_lifecycle, 'simulator_devices',
                         side_effect=lambda: [personal_simulator.copy(), *(device.copy() for device in devices)]),
            patch.object(self.module, 'process_snapshot', return_value={}),
            patch.object(self.runner, 'run', side_effect=run_simctl),
            patch.object(self.runner, 'xcode', side_effect=xcode) as xcode_runner,
            patch.object(self.module, 'SimulatorAudioPin') as audio,
            patch.dict(os.environ, {'SIMULATOR_RUNTIME': '', 'SIMULATOR_DEVICE_TYPE': 'fixture-phone',
                                    'SIMULATOR_IPAD_DEVICE_TYPE': 'fixture-ipad',
                                    'SIMULATOR_WATCH_DEVICE_TYPE': 'fixture-watch'}),
        ):
            audio.return_value.pin.return_value = 'fixture audio'
            self.module.run_simulator_tests(self.runner, 'ios', [])
            self.assertEqual(audio.return_value.verify_pinned.call_count, 2)

        self.assertEqual(self.runner.exit_code, 0, self.runner.results.get('simulator-availability'))
        self.assertEqual([call.args[0] for call in xcode_runner.call_args_list],
                         ['ios-input-unavailable', 'ios-tests', 'ios-ui-tests', 'ios-recovery', 'ipad-tests',
                          'watch-tests'])
        self.assertEqual([device['state'] for device in devices], ['Shutdown'] * 3)
        self.assertEqual([device['runtime'] for device in devices], ['fixture-ios', 'fixture-ios', 'fixture-watchos'])
        for index, stage in enumerate(('simulator', 'ipad', 'watch')):
            self.assertEqual((self.runner.out / f'{stage}-create.log').read_text().strip(), f'fixture-{index + 1}')
            inventory = json.loads((self.runner.out / f'{stage}-inventory.json').read_text())
            self.assertEqual(len(inventory), index)

    def test_watch_ui_selection_needs_no_iphone_runtime_or_results(self) -> None:
        from contextlib import nullcontext

        selector = 'RideIntercomWatchUITests/WatchLaunchUITests/testCallScreenPutsEndAwayFromTalkAndConfirmsIt'
        runtime = {'isAvailable': True, 'name': 'watchOS 27.2', 'version': '27.2', 'identifier': 'Watch-27-2',
                   'supportedDeviceTypes': [{'identifier': self.module.WATCH_DEVICE_TYPE}]}
        (self.runner.out / 'simulator-runtimes.log').write_text(json.dumps({'runtimes': [runtime]}))
        with patch.object(self.module, 'simulator_resource_root', return_value=self.runner.out), \
             patch.object(self.module, 'exclusive_run', return_value=nullcontext()), \
             patch.object(self.module, 'run_iphone_tests') as iphone, \
             patch.object(self.module, 'SimulatorLease') as lease, \
             patch.object(self.module, 'boot_simulator') as boot, \
             patch.object(self.runner, 'run', return_value=True), \
             patch.object(self.runner, 'xcode') as xcode:
            lease.return_value.prepare.return_value = 'test-watch'
            lease.return_value.acquired = True
            self.module.run_simulator_tests(self.runner, 'watch-ui', [selector])
            iphone.assert_not_called()
            lease.assert_called_once_with(self.runner, self.runner.out / 'reusable-watch.json', stage='watch')
            boot.assert_called_once_with(self.runner, 'test-watch', 'watch', timeout=300)
            xcode.assert_called_once_with('watch-tests', 'platform=watchOS Simulator,id=test-watch',
                                         only=[selector], needs=['watch-ready'], scheme='RideIntercomWatch',
                                         verify_selection=True)
            lease.return_value.cleanup.assert_called_once_with('watch-final')

    def test_process_snapshot_timeout_preserves_command_result(self) -> None:
        with patch.object(self.module, 'process_snapshot', side_effect=subprocess.TimeoutExpired('ps', 10)):
            self.assertTrue(self.runner.run('success', [sys.executable, '-c', 'print("finished")']))
            self.assertFalse(self.runner.run('failure', [sys.executable, '-c', 'raise SystemExit(7)']))
        self.assertEqual((self.runner.results['success']['status'], self.runner.results['success']['exit_code']),
                         ('passed', 0))
        self.assertEqual((self.runner.results['failure']['status'], self.runner.results['failure']['exit_code']),
                         ('failed', 7))

    def test_timeout_kills_owned_child_process_group(self) -> None:
        child = Path(self.temporary.name) / 'child.pid'
        code = ('import subprocess,time; p=subprocess.Popen(["sleep","60"]); '
                f'open({str(child)!r},"w").write(str(p.pid)); time.sleep(60)')
        self.assertFalse(self.runner.run('timeout', [sys.executable, '-c', code], timeout=0.2))
        self.assertEqual(self.runner.results['timeout']['status'], 'timeout')
        pid = int(child.read_text())
        # A terminated child may briefly be a zombie until its parent is reaped.
        state = subprocess.run(['ps', '-o', 'stat=', '-p', str(pid)], capture_output=True, text=True, check=False).stdout.strip()
        self.assertTrue(not state or state.startswith('Z'), state)

    def test_timeout_reaps_separate_session_child_without_touching_unrelated_process(self) -> None:
        marker = Path(self.temporary.name) / 'separate-session.pid'
        child_code = ('import os,signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); '
                      f'open({str(marker)!r}, "w").write(str(os.getpid())); time.sleep(60)')
        parent_code = ('import subprocess,time; '
                       f'subprocess.Popen([{sys.executable!r}, "-c", {child_code!r}], start_new_session=True); '
                       'time.sleep(60)')
        unrelated = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'], start_new_session=True)
        try:
            self.assertFalse(self.runner.run('separate', [sys.executable, '-c', parent_code], timeout=0.5))
            self.assertEqual(self.runner.results['separate']['status'], 'timeout')
            self.assertEqual(self.runner.results['separate']['exit_code'], 124)
            self.assertIsNone(unrelated.poll())
            state = subprocess.run(['ps', '-o', 'stat=', '-p', marker.read_text()], capture_output=True, text=True, check=False).stdout.strip()
            self.assertTrue(not state or state.startswith('Z'), state)
            self.assertFalse(self.runner.run('dependent', [sys.executable, '-c', 'pass'], needs=['separate']))
            self.assertTrue(self.runner.run('independent', [sys.executable, '-c', 'pass']))
            self.assertEqual(self.runner.exit_code, 1)
        finally:
            try:
                # Recover the deliberately leaked red fixture, never by executable name.
                if marker.exists():
                    pid = int(marker.read_text())
                    command = subprocess.run(['ps', '-ww', '-o', 'command=', '-p', str(pid)], capture_output=True, text=True, check=False).stdout
                    if str(marker) in command:
                        try:
                            os.kill(pid, signal.SIGKILL)
                        except ProcessLookupError:
                            pass
            finally:
                unrelated.kill()
                unrelated.wait(timeout=5)

    def test_zero_skipped_and_failed_tests_are_rejected(self) -> None:
        for output in ['Ran 0 tests\nOK', 'Ran 2 tests\nOK (skipped=1)',
                       'Test run with 0 tests passed', '# tests 2\n# pass 1\n# fail 1\n# skipped 0',
                       '# tests 2\n# pass 2',
                       '# tests 2\n# pass 2\n# fail 1\n# fail 0\n# skipped 0\n# cancelled 0\n# todo 0']:
            self.assertFalse(self.module.tests_passed(output), output)
        for output in ['Ran 2 tests in 0.1s\n\nOK',
                       '✔ Test run with 5 tests in 1 suite passed after 1.0 seconds.',
                       '# tests 2\n# pass 2\n# fail 0\n# skipped 0\n# cancelled 0\n# todo 0']:
            self.assertTrue(self.module.tests_passed(output), output)

    def test_missing_or_skipped_xcresult_is_rejected(self) -> None:
        self.assertFalse(self.module.xcode_tests_passed({}))
        self.assertFalse(self.module.xcode_tests_passed({'totalTestCount': 2, 'passedTests': 1, 'failedTests': 0, 'skippedTests': 1}))
        self.assertTrue(self.module.xcode_tests_passed({'totalTestCount': 2, 'passedTests': 2, 'failedTests': 0, 'skippedTests': 0}))

    def test_mixed_package_requires_nonempty_results_from_both_runners(self) -> None:
        xctest = "Test Suite 'All tests' passed at 2026-12-05 20:00:00.\n    Executed 1 test, with 0 failures\n"
        swift = 'Test run with 1 test in 1 suite passed after 0.01 seconds.'
        self.assertTrue(self.module.tests_passed(xctest + swift, require_xctest=True))
        self.assertFalse(self.module.tests_passed(xctest, require_xctest=True))
        nested_only = xctest.replace("'All tests'", "'OneSuite'")
        self.assertFalse(self.module.tests_passed(nested_only + swift, require_xctest=True))

    def test_package_selection_requires_xctest_only_for_mixed_packages(self) -> None:
        simulated_output = (
            "Test Suite 'All tests' passed at 2026-12-05 20:00:00.\n"
            "    Executed 0 tests, with 0 failures (0 unexpected)\n"
            "Test run with 1 test in 1 suite passed after 0.01 seconds."
        )
        run = self.runner.run

        def command(stage: str, argv: list[str], **options: object) -> bool:
            if stage.startswith('package-'):
                return run(stage, [sys.executable, '-c', f'print({simulated_output!r})'], **options)
            return self.runner.record(stage, argv, 'passed', 0, time.monotonic())

        args = ['validate.py', 'packages', '--package', 'AudioCore', '--package', 'AudioMixer',
                '--package', 'SessionManager']
        with patch.object(sys, 'argv', args), patch.object(self.module, 'Runner', return_value=self.runner), \
             patch.object(self.module, 'snapshot', side_effect=lambda out: (out / 'inputs.json').write_text('{}')), \
             patch.object(self.module, 'process_snapshot', return_value={}), \
             patch.object(self.runner, 'run', side_effect=command), patch.dict(os.environ):
            self.assertEqual(self.module.main(), 1)
        self.assertEqual(self.runner.results['package-AudioCore']['status'], 'passed')
        self.assertEqual(self.runner.results['package-AudioMixer']['status'], 'failed')
        self.assertEqual(self.runner.results['package-SessionManager']['status'], 'failed')

    def test_required_swift_version_is_not_just_a_present_binary(self) -> None:
        for version in ['Apple Swift version 6.2', '', 'swift-driver version: 1.1']:
            self.assertFalse(self.module.swift_supported(version))
        self.assertTrue(self.module.swift_supported('Apple Swift version 6.3 (swiftlang)'))
        self.assertTrue(self.module.swift_supported('Swift version 7.0'))

    def test_node_preflight_requires_the_fixed_node_26_release_or_newer_in_the_series(self) -> None:
        for version in ['v22.12.0', 'v24.13.0', 'v26.12.9', 'v26.13.0', 'v26.13.1-rc.1', 'v27.0.0']:
            with (
                self.subTest(version=version),
                patch.object(subprocess, 'check_output', return_value=version),
                self.assertRaisesRegex(ValueError, r'Node.js 26\.13\.1'),
            ):
                self.module.verify_node()
        for version in ['v26.13.1', 'v26.13.2', 'v26.14.0']:
            with self.subTest(version=version), patch.object(subprocess, 'check_output', return_value=version + '\n'):
                self.module.verify_node()

    def test_failed_node_preflight_blocks_documentation_and_worker_install(self) -> None:
        def command(stage: str, argv: list[str], *, needs: Sequence[str] = (), **kwargs: object) -> bool:
            blocked = any(self.runner.results.get(need, {}).get('status') != 'passed' for need in needs)
            status = 'blocked' if blocked else 'failed' if stage == 'node-toolchain' else 'passed'
            return self.runner.record(stage, argv, status, 1 if status == 'failed' else None if blocked else 0, time.monotonic())

        with patch.object(sys, 'argv', ['validate.py', 'worker']), \
             patch.object(self.module, 'Runner', return_value=self.runner), \
             patch.object(self.module, 'snapshot', side_effect=lambda out: (out / 'inputs.json').write_text('{}')), \
             patch.object(self.runner, 'run', side_effect=command), patch.dict(os.environ):
            self.assertEqual(self.module.main(), 1)
        self.assertEqual(self.runner.results['documentation']['status'], 'blocked')
        self.assertEqual(self.runner.results['worker-install']['status'], 'blocked')
        self.assertEqual(self.runner.results['string-catalogs']['status'], 'passed')

    def test_passing_tests_with_runtime_faults_are_rejected(self) -> None:
        summary = {'totalTestCount': 2, 'passedTests': 2, 'failedTests': 0, 'skippedTests': 0}
        for field in ['runtimeWarnings', 'testFailures']:
            self.assertFalse(self.module.xcode_tests_passed({**summary, field: [{'message': 'native runtime fault'}]}))
        self.assertTrue(self.module.xcode_tests_passed({**summary, 'runtimeWarnings': [], 'testFailures': []}))

    def test_interrupt_records_failure_and_stops_owned_children(self) -> None:
        folder = Path(self.temporary.name) / 'interrupt'
        marker = Path(self.temporary.name) / 'interrupt-child.pid'
        leaf_code = f'import os,time; open({str(marker)!r}, "w").write(str(os.getpid())); time.sleep(60)'
        child_code = ('import subprocess,time; '
                      f'subprocess.Popen([{sys.executable!r}, "-c", {leaf_code!r}], start_new_session=True); '
                      'time.sleep(60)')
        script = ('from scripts.validate import Runner\n'
                  f'r = Runner({str(folder)!r})\n'
                  'try:\n'
                  f'    r.run("child", [{sys.executable!r}, "-c", {child_code!r}])\n'
                  'except KeyboardInterrupt:\n    raise SystemExit(130)\n')
        process = subprocess.Popen([sys.executable, '-c', script], cwd=self.module.ROOT, stdout=subprocess.DEVNULL)
        try:
            deadline = time.monotonic() + 5
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(marker.exists())
            process.send_signal(signal.SIGINT)
            self.assertEqual(process.wait(timeout=5), 130)
            self.assertEqual(json.loads((folder / 'results.json').read_text())['child']['status'], 'interrupted')
            state = subprocess.run(['ps', '-o', 'stat=', '-p', marker.read_text()], capture_output=True, text=True, check=False).stdout.strip()
            self.assertTrue(not state or state.startswith('Z'))
        finally:
            if process.poll() is None:
                process.kill(); process.wait()

    def test_cleanup_failure_preserves_timeout_status_and_exit_code(self) -> None:
        with patch.object(self.module, 'stop_process_tree', side_effect=RuntimeError('fixture cleanup failed')):
            self.assertFalse(self.runner.run('cleanup-failure', [sys.executable, '-c', 'import time; time.sleep(60)'], timeout=0.05))
        result = self.runner.results['cleanup-failure']
        self.assertEqual((result['status'], result['exit_code']), ('timeout', 124))
        self.assertIn('fixture cleanup failed', result['reason'])

    def test_results_preserve_command_and_failure(self) -> None:
        self.runner.run('bad', [sys.executable, '-c', 'raise SystemExit(7)'])
        saved = json.loads((self.runner.out / 'results.json').read_text())
        self.assertEqual(saved['bad']['exit_code'], 7)
        self.assertEqual(saved['bad']['status'], 'failed')
        self.assertIn('command', saved['bad'])

    def xcode_fixture(self, name: str, destination: str, *, fault: str | None = None,
                      reuse_build: str | None = None, scheme: str = 'RideIntercom',
                      only_tests: list[str] | None = None, stale_platform: bool = False,
                      expected_runner_path: str | None = None) -> tuple[dict[str, list[str]], Path]:
        """Mock Xcode's standard output while exercising the real host gate."""
        commands: dict[str, list[str]] = {}
        original_run = self.runner.run
        marker = self.runner.out / (name + '-host-started')
        configuration = 'Debug-Validation'
        namespace = 'RideIntercom.Validation.Xcode'
        platform = ('macosx' if destination.startswith('platform=macOS') else
                    'watchsimulator' if destination.startswith('platform=watchOS Simulator') else 'iphonesimulator')
        product = 'RideIntercomWatch.app' if scheme == 'RideIntercomWatch' else 'RideIntercom.app'
        products = Path(self.temporary.name) / 'Xcode Default/Build/Products'
        native_result = products.parent.parent.parent / 'Xcode Test Run' / 'Logs' / 'Test' / f'Test {name}.xcresult'
        target_dir = products / (configuration + ('' if platform == 'macosx' else '-' + platform))
        settings = {'BUILD_DIR': str(products), 'TARGET_BUILD_DIR': str(target_dir),
                        'FULL_PRODUCT_NAME': product, 'CONFIGURATION': configuration,
                        'PLATFORM_NAME': platform, 'RIDEINTERCOM_STORAGE_NAMESPACE': namespace}
        def run(stage: str, command: list[str], **kwargs: object) -> bool:
            commands[stage] = command
            code = 'pass'
            if 'build-for-testing' in command:
                app = target_dir / product
                info = app / ('Contents/Info.plist' if platform == 'macosx' else 'Info.plist')
                info.parent.mkdir(parents=True, exist_ok=True)
                values = {'StorageNamespace': namespace, 'CFBundleVersion': '315'}
                if fault in ('RideIntercom', 'RideIntercom.Validation.other.run', '$(RIDEINTERCOM_STORAGE_NAMESPACE)', ''):
                    values['StorageNamespace'] = fault
                elif fault == 'missing-namespace':
                    values.pop('StorageNamespace')
                elif fault == 'credential':
                    values['DevelopmentInternetConnection'] = {'accessToken': 'must-not-appear-in-diagnostics'}
                info.write_bytes(b'broken' if fault == 'broken' else plistlib.dumps(values))
                if fault == 'missing-info':
                    info.unlink()
                host = '__TESTROOT__/' + str(app.relative_to(products))
                targets = [{'TestHostPath': host, 'BlueprintName': 'RideIntercomTests', 'SkipTestIdentifiers': ['LocalStoreKitTests']},
                           {'TestHostPath': '__TESTROOT__/UI-Runner.app', 'UITargetAppPath': host}]
                if fault == 'outside-host':
                    targets[0]['TestHostPath'] = str(self.runner.out / 'RideIntercom.app')
                if fault == 'unknown-host-root':
                    targets[0]['TestHostPath'] = '__UNRESOLVED__/RideIntercom.app'
                if fault != 'missing-run':
                    (products / (scheme + '_' + platform + '_fixture.xctestrun')).write_bytes(
                        plistlib.dumps({'TestPlan': {'Name': 'StoreKit' if scheme == 'RideIntercom-StoreKitTests' else scheme},
                                       'TestConfigurations': [{'TestTargets': targets}]}))
                if stale_platform:
                    wrong = '__TESTROOT__/Debug-Validation-macosx/RideIntercom.app'
                    (products / (scheme + '_newer_wrong_platform.xctestrun')).write_bytes(plistlib.dumps(
                        {'TestConfigurations': [{'TestTargets': [{'TestHostPath': wrong}]}]}))
                if fault == 'build-failure':
                    code = 'raise SystemExit(3)'
            elif '-enumerate-tests' in command:
                output = command[command.index('-test-enumeration-output-path') + 1]
                cases = {'errors': [], 'values': [{'name': 'Fixture', 'kind': 'plan', 'children': [
                    {'name': 'RideIntercomTests', 'kind': 'target', 'children': [
                        {'name': 'FixtureTests', 'kind': 'suite', 'children': [{'name': 'works()', 'kind': 'test'}]},
                        {'name': 'LocalStoreKitTests', 'kind': 'suite', 'children': [
                            {'name': 'usesTheDedicatedPlan()', 'kind': 'test'}]},
                    ]},
                ]}]}
                code = 'from pathlib import Path; Path(' + repr(output) + ').write_text(' + repr(json.dumps(cases)) + ')'
            elif stage.endswith('-summary'):
                code = 'print(' + repr(json.dumps({'totalTestCount': 1, 'passedTests': 1})) + ')'
            elif stage.endswith('-tests') and command[:2] == ['xcrun', 'xcresulttool']:
                cases = {'testNodes': [{'nodeType': 'Unit test bundle', 'name': 'RideIntercomTests',
                                        'children': [{'nodeType': 'Test Case', 'nodeIdentifier': 'FixtureTests/works()',
                                                      'result': 'Passed'}]}]}
                code = 'print(' + repr(json.dumps(cases)) + ')'
            else:
                code = 'from pathlib import Path; Path(' + repr(str(marker)) + ').touch()'
                if fault != 'missing-result':
                    native_result.mkdir(parents=True, exist_ok=True)
                    message = 'Test session results, code coverage, and logs:\n\t' + str(native_result)
                    code += '; print(' + repr(message) + ')'
                if fault == 'test-failure':
                    code += '; raise SystemExit(9)'
                if expected_runner_path is not None:
                    code = ('import os; assert os.environ["TEST_RUNNER_PATH"] == '
                            + repr(expected_runner_path) + '; ' + code)
            return original_run(stage, [sys.executable, '-c', code], **kwargs)
        with patch.object(self.runner, 'run', side_effect=run), patch.object(
                self.module, 'xcode_build_settings', return_value=settings, create=True):
            result = self.runner.xcode(name, destination, only=only_tests or ('Recovery' if reuse_build else None),
                                       skip=None if reuse_build or only_tests else 'Recovery', reuse_build=reuse_build,
                                       scheme=scheme)
        if fault == 'test-failure':
            self.assertEqual(result, native_result.resolve())
        return commands, marker

    def test_macos_test_runner_uses_cli_path_with_xcode_fallback(self) -> None:
        selected_tools = '/fixture-node/bin:/usr/bin:/bin'
        with patch.dict(os.environ, {'PATH': selected_tools}, clear=True):
            commands, marker = self.xcode_fixture('macos-tests', 'platform=macOS',
                                                 expected_runner_path=selected_tools + ':__CURRENT_VALUE__')
            self.assertNotIn('TEST_RUNNER_PATH', os.environ)
        self.assertTrue(marker.exists())
        self.assertNotIn('-resultBundlePath', commands['macos-tests'])
        self.assertEqual(Path(commands['macos-tests-summary'][-1]).parent,
                         Path(self.temporary.name).resolve() / 'Xcode Test Run' / 'Logs' / 'Test')
        self.assertEqual(self.runner.results['macos-tests-acceptance']['status'], 'passed')
        self.assertEqual(self.runner.results['macos-tests-selection']['status'], 'passed')

    def test_broad_app_selection_preserves_the_scheme_exclusions(self) -> None:
        commands, _ = self.xcode_fixture('macos-tests', 'platform=macOS', only_tests=['RideIntercomTests'])
        for action in ('macos-tests', 'macos-tests-enumeration'):
            self.assertIn('-only-testing:RideIntercomTests', commands[action])
            self.assertIn('-skip-testing:RideIntercomTests/LocalStoreKitTests', commands[action])
        self.assertEqual(self.runner.results['macos-tests-selection']['status'], 'passed')

    def test_successful_xcode_without_a_result_cannot_claim_acceptance(self) -> None:
        commands, _ = self.xcode_fixture('macos-tests', 'platform=macOS', fault='missing-result')
        self.assertNotIn('macos-tests-summary', commands)
        self.assertEqual(self.runner.results['macos-tests']['status'], 'passed')
        self.assertEqual(self.runner.results['macos-tests-acceptance']['status'], 'failed')

    def test_failed_xcode_keeps_the_native_result_for_diagnostics(self) -> None:
        commands, _ = self.xcode_fixture('macos-tests', 'platform=macOS', fault='test-failure')
        self.assertIn('macos-tests-summary', commands)
        self.assertIn('macos-tests-tests', commands)
        self.assertEqual(self.runner.results['macos-tests']['exit_code'], 9)
        self.assertEqual(self.runner.results['macos-tests-acceptance']['status'], 'failed')

    def test_watch_scheme_uses_selected_host_and_watchsimulator_run(self) -> None:
        commands, marker = self.xcode_fixture('watch-tests', 'platform=watchOS Simulator,id=owned',
                                             scheme='RideIntercomWatch', stale_platform=True)
        self.assertTrue(marker.exists())
        self.assertEqual(self.runner.results['watch-tests-host-preflight']['status'], 'passed')
        execution = commands['watch-tests']
        self.assertIn('_watchsimulator_fixture.xctestrun', execution[execution.index('-xctestrun') + 1])
        report = json.loads((self.runner.out / 'watch-tests-host-preflight.json').read_text())
        self.assertTrue(all('/RideIntercomWatch.app/' in path for path in report['hostInfoPaths']))

    def test_recovery_reuses_standard_build_and_checks_its_actual_host(self) -> None:
        commands, marker = self.xcode_fixture('ios-tests', 'platform=iOS Simulator,id=owned')
        self.assertTrue(marker.exists())
        commands2, marker2 = self.xcode_fixture('ios-recovery', 'platform=iOS Simulator,id=owned', reuse_build='ios-tests')
        self.assertTrue(marker2.exists())
        original = commands['ios-tests']
        recovery = commands2['ios-recovery']
        self.assertIn('-skip-testing:Recovery', original)
        # A command-line skip replaces the scheme's skipped tests, so they are restated.
        self.assertIn('-skip-testing:RideIntercomTests/LocalStoreKitTests', original)
        self.assertIn('-only-testing:Recovery', recovery)
        self.assertEqual(original[original.index('-xctestrun') + 1], recovery[recovery.index('-xctestrun') + 1])
        build = commands['ios-tests-build']
        self.assertNotIn('-derivedDataPath', build)
        self.assertEqual(build[build.index('-configuration') + 1], 'Debug-Validation')
        self.assertFalse(any('=' in arg and not arg.startswith('platform=') for arg in build))
        self.assertNotIn('ios-recovery-build', commands2)
        self.assertEqual(self.runner.results['ios-recovery-host-preflight']['status'], 'passed')
        with self.assertRaisesRegex(ValueError, 'isolated test namespace'):
            self.module.test_host_metadata(Path(original[original.index('-xctestrun') + 1]), 'RideIntercom')
        products = Path(original[original.index('-xctestrun') + 1]).parent
        info = products / 'Debug-Validation-iphonesimulator/RideIntercom.app/Info.plist'
        info.write_bytes(plistlib.dumps({'StorageNamespace': 'RideIntercom'}))
        _, marker3 = self.xcode_fixture('stale-recovery', 'platform=iOS Simulator,id=owned', reuse_build='ios-tests')
        self.assertFalse(marker3.exists())
        self.assertEqual(self.runner.results['stale-recovery']['status'], 'blocked')

    def test_invalid_generated_hosts_never_launch(self) -> None:
        faults = ['RideIntercom', 'RideIntercom.Validation.other.run', '$(RIDEINTERCOM_STORAGE_NAMESPACE)', '',
                  'missing-namespace', 'missing-info', 'broken', 'credential', 'outside-host', 'unknown-host-root',
                  'missing-run', 'build-failure']
        for index, fault in enumerate(faults):
            with self.subTest(fault=fault):
                name = 'invalid-' + str(index)
                # Keep missing-run cases independent from prior fixture output.
                for path in Path(self.temporary.name).glob('Xcode Default/Build/Products/*.xctestrun'):
                    path.unlink()
                _, marker = self.xcode_fixture(name, 'platform=iOS Simulator,id=owned', fault=fault)
                self.assertFalse(marker.exists())
                self.assertEqual(self.runner.results[name]['status'], 'blocked')
        with patch.object(self.module, 'stop_executable', return_value=[123], create=True) as stop:
            commands, marker = self.xcode_fixture('macos-tests', 'platform=macOS')
            self.assertTrue(marker.exists())
            stop.assert_not_called()
            self.assertNotIn('macos-tests-host-cleanup', self.runner.results)
            self.assertFalse(any(arg.startswith(('CODE_SIGN_', 'ENABLE_APP_SANDBOX=')) for arg in commands['macos-tests-build']))
        self.assertNotIn('must-not-appear-in-diagnostics', (self.runner.out / 'results.json').read_text())

    def test_specialized_scheme_uses_its_native_configuration_and_host_gate(self) -> None:
        commands, marker = self.xcode_fixture('storekit', 'platform=macOS', scheme='RideIntercom-StoreKitTests',
            only_tests=['RideIntercomTests/LocalStoreKitTests', 'RideIntercomTests/StoreKitAccessTests'])
        self.assertTrue(marker.exists())
        build = commands['storekit-build']
        self.assertIn('RideIntercom-StoreKitTests', build)
        self.assertEqual(build[build.index('-configuration') + 1], 'Debug-Validation')
        self.assertFalse(any(arg.startswith('SWIFT_ACTIVE_COMPILATION_CONDITIONS=') for arg in build))
        self.assertIn('-only-testing:RideIntercomTests/LocalStoreKitTests', commands['storekit'])
        self.assertIn('-only-testing:RideIntercomTests/StoreKitAccessTests', commands['storekit'])
        self.assertEqual(self.runner.results['storekit-host-preflight']['status'], 'passed')
        # A generated xctestrun omits the StoreKit configuration activation.
        # Execute the shared scheme/plan after checking its generated host.
        execution = commands['storekit']
        self.assertIn('-scheme', execution)
        self.assertIn('-testPlan', execution)
        self.assertEqual(execution[execution.index('-scheme') + 1], 'RideIntercom-StoreKitTests')
        self.assertEqual(execution[execution.index('-testPlan') + 1], 'StoreKit')
        self.assertNotIn('-xctestrun', execution)
        self.assertFalse(any(argument.startswith('-skip-testing:') for argument in execution))

    def test_newer_xctestrun_for_other_platform_is_not_selected(self) -> None:
        commands, marker = self.xcode_fixture('ios-tests', 'platform=iOS Simulator,id=owned', stale_platform=True)
        self.assertTrue(marker.exists())
        command = commands['ios-tests']
        self.assertIn('_iphonesimulator_fixture.xctestrun', command[command.index('-xctestrun') + 1])

    def test_test_host_paths_allow_double_underscores_in_build_products(self) -> None:
        products = Path(self.temporary.name) / 'Build__Products'
        app = products / 'Debug-Validation-iphonesimulator/RideIntercom.app'
        app.mkdir(parents=True)
        namespace = 'RideIntercom.Validation.Xcode'
        info = app / 'Info.plist'
        info.write_bytes(plistlib.dumps({'StorageNamespace': namespace}))
        test_run = products / 'RideIntercom_iphonesimulator.xctestrun'
        for host in [str(app), '__TESTROOT__/' + app.relative_to(products).as_posix()]:
            with self.subTest(host=host):
                test_run.write_bytes(plistlib.dumps({'TestConfigurations': [
                    {'TestTargets': [{'TestHostPath': host}]},
                ]}))
                metadata = self.module.test_host_metadata(test_run, namespace)
                self.assertEqual(metadata['hostInfoPaths'], [str(info.resolve())])

    def test_explicit_plan_cannot_fall_back_to_an_old_scheme_run(self) -> None:
        products = Path(self.temporary.name) / 'Products'
        products.mkdir()
        app = products / 'Debug-Validation/RideIntercom.app'
        settings = {'BUILD_DIR': str(products), 'TARGET_BUILD_DIR': str(app.parent), 'FULL_PRODUCT_NAME': app.name}
        scheme = 'RideIntercom-StoreKitTests'
        stale = products / (scheme + '_old.xctestrun')
        stale.write_bytes(plistlib.dumps({'TestPlan': {'Name': scheme},
            'TestConfigurations': [{'TestTargets': [{'TestHostPath': str(app)}]}]}))
        empty = products / (scheme + '_StoreKit.xctestrun')
        empty.write_bytes(plistlib.dumps({'TestPlan': {'Name': 'StoreKit'},
            'TestConfigurations': [{'TestTargets': []}]}))
        self.assertIsNone(self.paths.select_test_run(settings, scheme))
        empty.write_bytes(plistlib.dumps({'TestPlan': {'Name': 'StoreKit'},
            'TestConfigurations': [{'TestTargets': [{'TestHostPath': str(app)}]}]}))
        self.assertEqual(self.paths.select_test_run(settings, scheme), empty)

    def test_scheme_actions_use_the_native_shared_configurations(self) -> None:
        self.assertEqual(self.paths.scheme_configuration(self.module.ROOT, 'RideIntercom'), 'Debug-Validation')
        for scheme in ['RideIntercom-StoreKitTests', 'RideIntercom-StoreKitUITests']:
            self.assertEqual(self.paths.scheme_configuration(self.module.ROOT, scheme), 'Debug-Validation')
        self.assertEqual(self.paths.scheme_configuration(self.module.ROOT, 'RideIntercom', 'LaunchAction'), 'Debug')

    def test_build_settings_keep_only_paths_and_reject_other_platform(self) -> None:
        products = Path(self.temporary.name) / 'Build/Products'
        values = {'BUILD_DIR': str(products), 'TARGET_BUILD_DIR': str(products / 'Debug-Validation'),
                      'FULL_PRODUCT_NAME': 'RideIntercom.app', 'CONFIGURATION': 'Debug-Validation',
                      'PLATFORM_NAME': 'macosx', 'RIDEINTERCOM_STORAGE_NAMESPACE': 'RideIntercom.Validation.Xcode',
                      'RIDEINTERCOM_DEVELOPMENT_ACCESS_TOKEN': 'must-not-appear-in-diagnostics'}
        result = SimpleNamespace(returncode=0, stdout=json.dumps([{'target': 'RideIntercom', 'buildSettings': values}]))
        with patch.object(self.paths.subprocess, 'run', return_value=result) as query:
            settings = self.paths.xcode_build_settings(self.module.ROOT, 'RideIntercom', 'platform=macOS', 'Debug-Validation')
            self.assertNotIn('must-not-appear-in-diagnostics', json.dumps(settings))
            self.assertIn('-showBuildSettings', query.call_args.args[0])
            self.assertNotIn('-derivedDataPath', query.call_args.args[0])
            with self.assertRaises(ValueError):
                self.paths.xcode_build_settings(self.module.ROOT, 'RideIntercom', 'platform=iOS Simulator,id=owned', 'Debug-Validation')
        result.returncode = 1
        with patch.object(self.paths.subprocess, 'run', return_value=result):
            with self.assertRaises(ValueError) as error:
                self.paths.xcode_build_settings(self.module.ROOT, 'RideIntercom', 'platform=macOS', 'Debug-Validation')
            self.assertNotIn('must-not-appear-in-diagnostics', str(error.exception))

    def test_malformed_scheme_is_a_controlled_configuration_failure(self) -> None:
        root = Path(self.temporary.name)
        folder = root / 'RideIntercom.xcodeproj/xcshareddata/xcschemes'
        folder.mkdir(parents=True)
        (folder / 'Broken.xcscheme').write_text('<Scheme>')
        with self.assertRaises(ValueError):
            self.paths.scheme_configuration(root, 'Broken')

    def test_recovery_cannot_reuse_a_build_for_another_platform(self) -> None:
        _, marker = self.xcode_fixture('ios-tests', 'platform=iOS Simulator,id=owned')
        self.assertTrue(marker.exists())
        _, marker = self.xcode_fixture('wrong-platform-recovery', 'platform=macOS', reuse_build='ios-tests')
        self.assertFalse(marker.exists())
        self.assertEqual(self.runner.results['wrong-platform-recovery-build-settings']['status'], 'failed')

    def test_background_run_rejects_a_changed_input_after_the_ui_test(self) -> None:
        from contextlib import nullcontext

        from scripts import background_call_e2e, validate

        (self.runner.out / 'runtimes.log').write_text(json.dumps({'runtimes': [
            {'isAvailable': True, 'name': 'iOS fixture', 'version': '27.0', 'identifier': 'fixture-runtime',
             'supportedDeviceTypes': [{'identifier': validate.IPHONE_DEVICE_TYPE}]}
        ]}))
        before = {'RideIntercom/App.swift': {'sha256': 'before'}}
        after = {'RideIntercom/App.swift': {'sha256': 'after'}}
        with (
            patch.object(sys, 'argv', ['background_call_e2e.py', '--out', str(self.runner.out)]),
            patch.dict(os.environ),
            patch.object(background_call_e2e.os, 'chdir'),
            patch.object(background_call_e2e, 'Runner', return_value=self.runner),
            patch.object(background_call_e2e, 'snapshot',
                         side_effect=lambda out: (out / 'inputs.json').write_text(json.dumps(before))),
            patch.object(validate, 'snapshot',
                         side_effect=lambda out: (out / 'inputs.json').write_text(json.dumps(after))),
            patch.object(background_call_e2e, 'exclusive_run', return_value=nullcontext()),
            patch.object(background_call_e2e, 'SimulatorLease') as lease,
            patch.object(background_call_e2e, 'SimulatorAudioPin') as audio,
            patch.object(background_call_e2e.subprocess, 'run', return_value=SimpleNamespace(returncode=1)),
            patch.object(background_call_e2e, 'archive_observations'),
            patch.object(self.runner, 'run'),
            patch.object(self.runner, 'xcode') as xcode,
        ):
            lease.return_value.prepare.return_value = 'fixture-simulator'
            audio.return_value.pin.return_value = 'fixture-audio'
            self.assertEqual(background_call_e2e.main(), 1)
        xcode.assert_called_once()
        audio.return_value.restore.assert_called_once()
        lease.return_value.cleanup.assert_called_once_with('simulator-final')
        self.assertEqual(self.runner.results['unchanged-inputs']['status'], 'failed')
        self.assertEqual(json.loads((self.runner.out / 'inputs-before.json').read_text()), before)

    def test_clean_uses_standard_package_outputs_and_reuses_rtc_for_pair(self) -> None:
        commands = []
        def command(stage: str, argv: list[str], *, needs: Sequence[str] = (), **kwargs: object) -> bool:
            commands.append((stage, argv))
            blocked = [need for need in needs if self.runner.results.get(need, {}).get('status') != 'passed']
            return self.runner.record(stage, argv, 'blocked' if blocked else 'passed', None if blocked else 0, time.monotonic())
        def snapshot(out: Path) -> None:
            (out / 'inputs.json').write_text('{}')
        with patch.object(sys, 'argv', ['validate.py', 'headless', '--clean']), \
             patch.object(self.module, 'Runner', return_value=self.runner), \
             patch.object(self.module, 'snapshot', side_effect=snapshot), \
             patch.object(self.runner, 'run', side_effect=command), patch.dict(os.environ):
            self.assertEqual(self.module.main(), 0)
        cleans = [(stage, argv) for stage, argv in commands if argv[:2] == ['swift', 'package']]
        folders = json.loads((self.module.ROOT / 'RideIntercom.code-workspace').read_text())['folders']
        self.assertCountEqual([argv[-2] for _, argv in cleans],
                              [folder['path'] for folder in folders if folder['path'] != '.'])
        self.assertEqual(sum(stage == 'package-RTC-clean' for stage, _ in cleans), 1)
        self.assertTrue(all(argv[-1] == 'clean' and '--package-path' in argv for _, argv in cleans))
        self.assertFalse(any('--scratch-path' in argv for _, argv in commands))
        self.assertFalse((self.runner.out / 'clean-build-root.txt').exists())
        self.assertIn('package-AudioDevice', self.runner.results)
        rtc = next(argv for stage, argv in commands if stage == 'package-RTC')
        self.assertIn('RideIntercom/packages/RTC', rtc)
        self.assertIn('swift-worker-pair', self.runner.results)

    def test_package_selection_follows_the_standard_runner_without_other_packages(self) -> None:
        def command(stage: str, argv: list[str], *, needs: Sequence[str] = (), **kwargs: object) -> bool:
            self.assertTrue(all(self.runner.results.get(need, {}).get('status') == 'passed' for need in needs))
            return self.runner.record(stage, argv, 'passed', 0, time.monotonic())

        with patch.object(sys, 'argv', ['validate.py', 'packages', '--package', 'AudioCore', '--package', 'VADGate']), \
             patch.object(self.module, 'Runner', return_value=self.runner), \
             patch.object(self.module, 'snapshot', side_effect=lambda out: (out / 'inputs.json').write_text('{}')), \
             patch.object(self.runner, 'run', side_effect=command), patch.dict(os.environ):
            self.assertEqual(self.module.main(), 0)
        selected = {stage: result['command'] for stage, result in self.runner.results.items()
                    if stage.startswith('package-')}
        self.assertEqual(selected, {
            'package-AudioCore': ['swift', 'test', '--package-path', 'RideIntercom/packages/Audio/AudioCore'],
            'package-VADGate': ['swift', 'test', '--package-path', 'RideIntercom/packages/Audio/Effectors/VADGate'],
        })
        self.assertNotIn('webrtc-artifact', self.runner.results)
        self.assertNotIn('swift-worker-pair', self.runner.results)

    def test_worker_selection_runs_the_requested_app_tests_after_worker_setup(self) -> None:
        def command(stage: str, argv: list[str], *, needs: Sequence[str] = (), **kwargs: object) -> bool:
            self.assertTrue(all(self.runner.results.get(need, {}).get('status') == 'passed' for need in needs))
            return self.runner.record(stage, argv, 'passed', 0, time.monotonic())

        from contextlib import nullcontext

        choice = 'RideIntercomTests/GroupDeliveryWorkerTests'
        with patch.object(sys, 'argv', ['validate.py', 'worker', '--only-testing', choice]), \
             patch.object(self.module, 'Runner', return_value=self.runner), \
             patch.object(self.module, 'snapshot', side_effect=lambda out: (out / 'inputs.json').write_text('{}')), \
             patch.object(self.module, 'exclusive_run', return_value=nullcontext()), \
             patch.object(self.runner, 'run', side_effect=command), \
             patch.object(self.runner, 'xcode') as xcode, patch.dict(os.environ):
            self.assertEqual(self.module.main(), 0)
        xcode.assert_called_once_with(
            'macos-tests', 'platform=macOS,arch=arm64', only=[choice],
            needs=['swift-toolchain', 'webrtc-artifact', 'worker-types', 'worker-test'], verify_selection=True)
        self.assertEqual(self.runner.results['worker-install']['status'], 'passed')
        self.assertNotIn('swift-worker-pair', self.runner.results)

    def test_pair_only_clean_failure_blocks_pair_without_custom_scratch(self) -> None:
        def command(stage: str, argv: list[str], *, needs: Sequence[str] = (), **kwargs: object) -> bool:
            blocked = any(self.runner.results.get(need, {}).get('status') != 'passed' for need in needs)
            status = 'blocked' if blocked else 'failed' if stage == 'package-RTC-clean' else 'passed'
            return self.runner.record(stage, argv, status, 1 if status == 'failed' else None if blocked else 0, time.monotonic())
        with patch.object(sys, 'argv', ['validate.py', 'pair', '--clean']), \
             patch.object(self.module, 'Runner', return_value=self.runner), \
             patch.object(self.module, 'snapshot', side_effect=lambda out: (out / 'inputs.json').write_text('{}')), \
             patch.object(self.runner, 'run', side_effect=command), patch.dict(os.environ):
            self.assertEqual(self.module.main(), 1)
        self.assertEqual(self.runner.results['swift-worker-pair']['status'], 'blocked')
        self.assertNotIn('package-RTC', self.runner.results)

    def test_storekit_entry_uses_standard_scheme_and_shared_test_lease(self) -> None:
        from contextlib import nullcontext

        from scripts import validate_storekit
        with patch.object(sys, 'argv', ['validate_storekit.py', '--output', str(self.runner.out)]), \
             patch.object(validate_storekit, 'Runner', return_value=self.runner), \
             patch.object(validate_storekit, 'manifest', return_value={'head': 'fixture', 'files': {}}), \
             patch.object(validate_storekit, 'exclusive_run', return_value=nullcontext()) as lease, \
             patch.object(validate_storekit, 'simulator_resource_root', return_value=Path(self.temporary.name) / 'resources', create=True), \
             patch.object(validate_storekit, 'record_selection_coverage') as coverage, \
             patch.object(self.runner, 'xcode', return_value=self.runner.out / 'native.xcresult') as run, patch.dict(os.environ):
            self.assertEqual(validate_storekit.main(), 0)
        self.assertEqual(run.call_args.kwargs['scheme'], 'RideIntercom-StoreKitTests')
        self.assertNotIn('derived_data', run.call_args.kwargs)
        self.assertNotIn('extra_conditions', run.call_args.kwargs)
        self.assertEqual(lease.call_args.args[0], Path(self.temporary.name) / 'resources/run.lock')
        coverage.assert_called_once_with(self.runner, self.runner.out / 'native.xcresult')

    def test_storekit_selection_rejects_missing_real_purchase_cases_even_when_other_suites_run(self) -> None:
        from scripts import validate_storekit
        cases = [{'nodeType': 'Test Case', 'nodeIdentifier': suite + '/fixture()', 'result': 'Passed'}
                 for suite in validate_storekit.SUITES]
        def tree(stage: str, argv: list[str], **kwargs: object) -> None:
            (self.runner.out / (stage + '.log')).write_text(json.dumps(cases))
        with patch.object(self.runner, 'run', side_effect=tree):
            validate_storekit.record_selection_coverage(self.runner, self.runner.out / 'fixture.xcresult')
            self.assertEqual(self.runner.results['storekit-selection-coverage']['status'], 'failed')
            cases += [{'nodeType': 'Test Case', 'nodeIdentifier': name, 'result': 'Passed'} for name in validate_storekit.CORE_CASES]
            validate_storekit.record_selection_coverage(self.runner, self.runner.out / 'fixture.xcresult')
            self.assertEqual(self.runner.results['storekit-selection-coverage']['status'], 'passed')

    def test_macos_validation_holds_the_same_audio_test_lease(self) -> None:
        from contextlib import contextmanager
        entered = []
        @contextmanager
        def lease(path: Path) -> Generator[None, None, None]:
            entered.append(path)
            yield
            entered.pop()
        def command(stage: str, argv: list[str], **kwargs: object) -> bool:
            return self.runner.record(stage, argv, 'passed', 0, time.monotonic())
        def xcode(*args: object, **kwargs: object) -> None:
            self.assertEqual(entered, [Path(self.temporary.name) / 'resources/run.lock'])
        with patch.object(sys, 'argv', ['validate.py', 'macos']), \
             patch.object(self.module, 'Runner', return_value=self.runner), \
             patch.object(self.module, 'snapshot', side_effect=lambda out: (out / 'inputs.json').write_text('{}')), \
             patch.object(self.module, 'exclusive_run', side_effect=lease), \
             patch.object(self.module, 'simulator_resource_root', return_value=Path(self.temporary.name) / 'resources'), \
             patch.object(self.runner, 'run', side_effect=command), \
             patch.object(self.runner, 'xcode', side_effect=xcode), patch.dict(os.environ):
            self.assertEqual(self.module.main(), 0)

    def test_launch_verification_matches_physical_path_with_spaces(self) -> None:
        root = Path(self.temporary.name)
        scripts = root / 'workspace/scripts'
        scripts.mkdir(parents=True)
        entry = scripts / 'build_and_run.sh'
        shutil.copy2(self.module.ROOT / 'scripts/build_and_run.sh', entry)
        shutil.copy2(self.module.ROOT / 'scripts/xcode_paths.py', scripts / 'xcode_paths.py')
        schemes = scripts.parent / 'RideIntercom.xcodeproj/xcshareddata/xcschemes'
        schemes.mkdir(parents=True)
        (schemes / 'RideIntercom.xcscheme').write_text(
            '<Scheme><LaunchAction buildConfiguration="Debug"><BuildableProductRunnable><BuildableReference '
            'BlueprintName="RideIntercom" BuildableName="RideIntercom.app"/></BuildableProductRunnable>'
            '</LaunchAction></Scheme>')
        output = root / 'build output'
        output.mkdir()
        alias = root / 'output-link'
        alias.symlink_to(output, target_is_directory=True)
        binary = output.resolve() / 'Build/Products/Debug/RideIntercom.app/Contents/MacOS/RideIntercom'
        stubs = root / 'bin'
        stubs.mkdir()
        for name, code in {
            'xcodebuild': 'printf "%s\\n" "$*" >> "$COMMAND_LOG"; case "$*" in *-showBuildSettings*) printf "%s\\n" "$FIXTURE_SETTINGS";; esac',
            'open': 'printf "%s\\n" "$@" > "$OPEN_LOG"', 'sleep': 'exit 0',
            'ps': 'printf "%s\\n" "$*" >> "$PS_LOG"; if [ "$2" = "comm=" ]; then printf "%s\\n" "$EXPECTED_BINARY"; fi',
        }.items():
            path = stubs / name
            path.write_text('#!/bin/sh\n' + code + '\n')
            path.chmod(0o755)
        environment = dict(os.environ, PATH=str(stubs) + ':' + os.environ['PATH'],
                           EXPECTED_BINARY=str(binary), COMMAND_LOG=str(root / 'commands.log'),
                           PS_LOG=str(root / 'ps.log'), OPEN_LOG=str(root / 'open.log'), FIXTURE_SETTINGS=json.dumps([{
                               'target': 'RideIntercom', 'buildSettings': {
                                   'BUILD_DIR': str(alias / 'Build/Products'),
                                   'TARGET_BUILD_DIR': str(alias / 'Build/Products/Debug'),
                                   'FULL_PRODUCT_NAME': 'RideIntercom.app', 'CONFIGURATION': 'Debug',
                                   'PLATFORM_NAME': 'macosx', 'RIDEINTERCOM_STORAGE_NAMESPACE': 'RideIntercom',
                                   'RIDEINTERCOM_DEVELOPMENT_ACCESS_TOKEN': 'must-not-appear-in-diagnostics'}}]))
        result = subprocess.run([str(entry), '--verify'], env=environment, capture_output=True, text=True, timeout=10, check=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(str(output.resolve()), result.stdout)
        self.assertEqual((root / 'open.log').read_text().splitlines(), [str(binary.parents[2])])
        self.assertNotIn('-derivedDataPath', (root / 'commands.log').read_text())
        self.assertEqual((root / 'ps.log').read_text().strip(), '-axo comm=')
        self.assertNotIn('must-not-appear-in-diagnostics', result.stdout + result.stderr)


    def test_build_number_advance_preserves_source_fingerprint_but_keeps_raw_evidence(self) -> None:
        path = Path(self.temporary.name) / 'RideIntercom.xcodeproj/project.pbxproj'
        path.parent.mkdir()
        path.write_text('CURRENT_PROJECT_VERSION = 315;\nCURRENT_PROJECT_VERSION = 315;\nSETTING = keep;\n')
        before = self.module.file_fingerprint(path)
        path.write_text(path.read_text().replace('315', '316'))
        after = self.module.file_fingerprint(path)
        key = 'RideIntercom.xcodeproj/project.pbxproj'
        self.assertNotEqual(before['sha256'], after['sha256'])
        self.assertTrue(self.module.fingerprints_match({key: before}, {key: after}))

    def test_build_number_exception_does_not_hide_other_changes_or_invalid_numbers(self) -> None:
        path = Path(self.temporary.name) / 'RideIntercom.xcodeproj/project.pbxproj'
        path.parent.mkdir()
        original = 'CURRENT_PROJECT_VERSION = 315;\nCURRENT_PROJECT_VERSION = 315;\nSETTING = keep;\n'
        path.write_text(original)
        key = 'RideIntercom.xcodeproj/project.pbxproj'
        before = {key: self.module.file_fingerprint(path)}
        for changed in [original.replace('315', '314'),
                        original.replace('315', '316', 1),
                        original.replace('315', '0'),
                        original.replace('315', '316').replace('keep', 'changed')]:
            with self.subTest(changed=changed):
                path.write_text(changed)
                self.assertFalse(self.module.fingerprints_match(before, {key: self.module.file_fingerprint(path)}))


if __name__ == '__main__':
    unittest.main()
