from __future__ import annotations

import os
import subprocess
import sys
import unittest
from contextlib import nullcontext
from pathlib import Path
from typing import cast
from unittest.mock import Mock, call, patch

with patch.object(sys, 'path', [str(Path(__file__).resolve().parents[1]), *sys.path]):
    from scripts import run_production_connection_trial as trial


class ProductionConnectionTrialTests(unittest.TestCase):
    def observe(self, mac_output: bytes, phone: Mock) -> tuple[bytes, bytes]:
        read_fd, write_fd = os.pipe()
        with os.fdopen(write_fd, 'wb') as writer:
            writer.write(mac_output)
        with os.fdopen(read_fd, 'rb') as reader:
            mac = cast('subprocess.Popen[bytes]', Mock(stdout=reader))
            return trial.observe_connection(mac, phone)

    def test_mac_refusal_still_records_iphone_transport(self) -> None:
        phone = Mock(return_value=b'internet-connected')
        with patch('builtins.print') as output:
            outcome = self.observe(b'ridecom.productionTrial.join502.createSession.authorization_rejected\n', phone)
        self.assertEqual(outcome, (b'join502.createSession.authorization_rejected', b'internet-connected'))
        self.assertEqual(output.call_args_list, [
            call('mac:join502.createSession.authorization_rejected', flush=True),
            call('iphone:internet-connected', flush=True),
        ])
        phone.assert_called_once_with('status', 10)

    def test_missing_mac_and_unrecognized_phone_output_are_reported_without_raw_values(self) -> None:
        phone = Mock(return_value=b'unrecognized synthetic response')
        with patch('builtins.print') as output:
            outcome = self.observe(b'ridecom.productionTrial.unrecognized synthetic result\n', phone)
        self.assertEqual(outcome, (b'networkResultUnobserved', b'status-unobserved'))
        self.assertEqual(output.call_args_list, [
            call('mac:networkResultUnobserved', flush=True),
            call('iphone:status-unobserved', flush=True),
        ])

    def test_iphone_pending_status_is_polled_within_the_observation_budget(self) -> None:
        phone = Mock(side_effect=[b'waiting', b'nearby-connected'])
        clock = Mock()
        clock.monotonic.side_effect = [0, 0, 3, 15, 18, 18]
        with (
            patch.object(trial, 'time', clock),
            patch('builtins.print'),
        ):
            outcome = self.observe(b'ridecom.productionTrial.transportConnected\n', phone)
        self.assertEqual(outcome, (b'transportConnected', b'nearby-connected'))
        self.assertEqual(phone.call_args_list, [call('status', 10), call('status', 3)])
        clock.sleep.assert_called_once_with(3)

    def test_iphone_console_failure_records_unobserved_without_retrying_a_frame(self) -> None:
        phone = Mock(side_effect=trial.TrialError('synthetic timeout'))
        with patch('builtins.print'):
            outcome = self.observe(b'ridecom.productionTrial.transportConnected\n', phone)
        self.assertEqual(outcome, (b'transportConnected', b'status-unobserved'))
        phone.assert_called_once_with('status', 10)

    def test_mac_connected_alone_still_waits_for_mac_end_during_cleanup(self) -> None:
        self.check_trial_cleanup(b'transportConnected', b'idle', success=False, wait_for_end=True)

    def test_missing_or_failed_mac_connection_still_waits_for_mac_end(self) -> None:
        for mac_result in (b'networkResultUnobserved', b'join502.persistMember'):
            with self.subTest(mac_result=mac_result):
                self.check_trial_cleanup(mac_result, b'internet-connected', success=False, wait_for_end=True)

    def test_confirmed_mac_start_refusal_skips_waiting_for_mac_end(self) -> None:
        self.check_trial_cleanup(b'refused', b'waiting', success=False, wait_for_end=False)

    def test_both_transports_connected_is_a_successful_observation(self) -> None:
        self.check_trial_cleanup(b'transportConnected', b'internet-connected', success=True, wait_for_end=True)

    def test_mac_end_is_observed_before_process_termination(self) -> None:
        read_fd, write_fd = os.pipe()
        with os.fdopen(write_fd, 'wb') as writer:
            writer.write(b'ridecom.productionTrial.ended\n')
        with os.fdopen(read_fd, 'rb') as reader:
            mac = Mock(stdout=reader)
            mac.poll.return_value = None
            with patch('builtins.print') as output:
                mac.terminate.side_effect = lambda: output.assert_called_once_with('mac:ended', flush=True)
                trial.stop_mac(cast('subprocess.Popen[bytes]', mac), True)
            mac.terminate.assert_called_once()
            mac.wait.assert_called_once_with(timeout=5)

    def check_trial_cleanup(self, mac_result: bytes, phone_result: bytes, *, success: bool, wait_for_end: bool) -> None:
        send = Mock(side_effect=[b'production', b'authorized', b'allRoutes', b'saved', b'started-muted'])
        mac = Mock(stdout=Mock())
        stop_order = Mock()
        with (
            patch.object(trial, 'verify_mac_debug', return_value=Path('synthetic-debug')),
            patch.object(trial, 'connect', return_value=nullcontext(send)),
            patch.object(trial, 'prepare'),
            patch.object(trial, 'encode_request', return_value=b'synthetic frame'),
            patch.object(trial.subprocess, 'Popen', return_value=mac),
            patch.object(trial.subprocess, 'run', return_value=Mock(stdout=b'ridecom.trialInvitation.cleaned\n')),
            patch.object(trial, 'observe_connection') as observe,
            patch.object(trial, 'cleanup_iphone') as cleanup,
            patch.object(trial, 'stop_mac') as stop,
            patch('builtins.print') as output,
        ):
            stop_order.attach_mock(observe, 'observe')
            stop_order.attach_mock(cleanup, 'cleanup')
            stop_order.attach_mock(stop, 'stop')
            observe.return_value = (mac_result, phone_result)
            if success:
                trial.run(Path('synthetic.app'), 'device', '100', False)
            else:
                with self.assertRaisesRegex(trial.TrialError, 'did not connect on both devices'):
                    trial.run(Path('synthetic.app'), 'device', '100', False)
        self.assertEqual([action[0] for action in stop_order.mock_calls], ['observe', 'cleanup', 'stop'])
        stop.assert_called_once_with(mac, wait_for_end)
        output.assert_any_call('iphone:routes-allRoutes', flush=True)
        self.assertEqual(call('result:both-transports-connected', flush=True) in output.call_args_list, success)
