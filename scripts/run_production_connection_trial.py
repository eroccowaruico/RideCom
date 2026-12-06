"""Check both production Internet connections using Mac Debug and an installed iPhone TestFlight."""

import argparse
import selectors
import subprocess
import tempfile
import time
from collections.abc import Callable
from contextlib import suppress
from pathlib import Path
from uuid import uuid4

from prepare_installed_call_trial import APP_ID, valid_build
from prepare_mac_production_trial import prepare
from run_testflight_call_console import (
    TrialError,
    check_installed,
    connect,
    encode_request,
    read_result,
)

MAC_PREFIX = b'ridecom.productionTrial.'
MAC_RESULTS = frozenset(b'''
    transportConnected refused networkResultUnobserved join502.createSession join502.persistMember
    join502.establishDataChannel join502.persistChannels join502.stageUnobserved
'''.split()) | frozenset(
    b'join502.createSession.' + reason for reason in (
        b'authorization_rejected', b'resource_unavailable', b'http_error',
        b'timeout', b'no_response', b'unexpected_response',
    )
)
MAC_DEBUG_SIGNATURE = (
    f'identifier "{APP_ID}" and anchor apple generic and certificate leaf[subject.OU] = "UAY8FH5FF8" '
    'and certificate leaf[field.1.2.840.113635.100.6.1.2] exists'
)
MAC_OPTIONS = (
    b'--ridecom-prepare-production-trial', b'--ridecom-join-production-trial',
    b'--ridecom-cleanup-production-trial',
)


def observe_connection(mac: subprocess.Popen[bytes], phone: Callable[[str], bytes]) -> None:
    output = mac.stdout
    assert output is not None
    with selectors.DefaultSelector() as reader:
        reader.register(output, selectors.EVENT_READ)
        result = read_result(output, reader, 45, prefix=MAC_PREFIX, results=MAC_RESULTS)
    print(f'mac:{result.decode("ascii")}', flush=True)
    if result != b'transportConnected':
        raise TrialError('Mac did not connect to production')
    for _ in range(6):
        if phone('status') == b'internet-connected':
            print('iphone:internet-connected', flush=True)
            return
        time.sleep(3)
    raise TrialError('iPhone did not connect to production')


def stop_mac(mac: subprocess.Popen[bytes], connected: bool) -> None:
    output = mac.stdout
    assert output is not None
    try:
        if connected:
            with selectors.DefaultSelector() as reader:
                reader.register(output, selectors.EVENT_READ)
                try:
                    read_result(output, reader, 95, prefix=MAC_PREFIX, results=frozenset({b'ended'}))
                except TrialError:
                    print('mac:call-end-unobserved', flush=True)
                else:
                    print('mac:ended', flush=True)
    finally:
        if mac.poll() is None:
            mac.terminate()
        try:
            mac.wait(timeout=5)
        except subprocess.TimeoutExpired:
            mac.kill()
            mac.wait()
        output.close()


def check_iphone(send: Callable[[bytes, float], bytes]) -> None:
    if send(encode_request({'operation': 'action', 'action': 'production'}), 10) != b'production':
        raise TrialError('iPhone did not select production')
    if send(encode_request({'operation': 'action', 'action': 'checkService'}), 20) != b'authorized':
        raise TrialError('iPhone production authorization did not pass')
    print('iphone:authorized', flush=True)
    if send(encode_request({'operation': 'action', 'action': 'readRoutes'}), 10) not in {
        b'internetOnly', b'allRoutes',
    }:
        raise TrialError('Internet is disabled on the iPhone')


def cleanup_iphone(phone: Callable[[str], bytes], started: bool) -> None:
    ended, removed = False, False
    if started:
        with suppress(OSError, TrialError):
            ended = phone('end') == b'ended'
    with suppress(OSError, TrialError):
        removed = phone('removeGroup') == b'removed'
    print('iphone:group-removed' if removed else 'iphone:group-cleanup-pending', flush=True)
    if started and not ended:
        print('iphone:call-end-unobserved', flush=True)


def verify_mac_debug(mac_app: Path) -> Path:
    executable = mac_app.resolve(strict=True) / 'Contents/MacOS/RideIntercom'
    debug_library = executable.with_name('RideIntercom.debug.dylib')
    app = executable.parents[2]
    for options in (['--deep'], [f'-R={MAC_DEBUG_SIGNATURE}']):
        subprocess.run(
            ['/usr/bin/codesign', '--verify', '--strict', *options, str(app)],
            capture_output=True, check=True, timeout=10,
        )
    if not executable.is_file():
        raise TrialError('Mac Debug executable is missing')
    contents = (debug_library if debug_library.is_file() else executable).read_bytes()
    if not all(option in contents for option in MAC_OPTIONS):
        raise TrialError('Use the signed Mac Debug app with the production trial entry points')
    return executable


def run(mac_app: Path, device: str, build: str, restart: bool) -> None:
    executable = verify_mac_debug(mac_app)
    with connect(device, build, restart) as send, tempfile.TemporaryDirectory(prefix='ridecom-production.') as folder:
        check_iphone(send)
        group = uuid4()
        print(f'trial:{group}', flush=True)

        def phone(action: str) -> bytes:
            request = {'operation': 'action', 'action': action, 'groupID': str(group)}
            return send(encode_request(request), 10)

        invitation_attempted, start_attempted = False, False
        mac = None
        connected = False
        try:
            prepare(executable, group, Path(folder))
            print('mac:invitation-prepared', flush=True)
            request = {'operation': 'openInvitation', 'invitationFile': Path(folder) / 'invitation.url'}
            invitation_attempted = True
            if send(encode_request(request), 10) != b'saved':
                raise TrialError('iPhone invitation was not saved')
            print('iphone:invitation-saved', flush=True)
            start_attempted = True
            if phone('startMuted') != b'started-muted':
                raise TrialError('iPhone did not start a muted call')
            print('iphone:started-muted', flush=True)
            mac = subprocess.Popen(
                [executable, '--ridecom-join-production-trial', str(group)],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            )
            observe_connection(mac, phone)
            connected = True
        finally:
            if invitation_attempted:
                cleanup_iphone(phone, start_attempted)
            if mac is not None:
                stop_mac(mac, connected)
            try:
                result = subprocess.run(
                    [executable, '--ridecom-cleanup-production-trial', str(group)],
                    stdin=subprocess.DEVNULL, capture_output=True, check=True, timeout=15,
                )
                cleaned = b'ridecom.trialInvitation.cleaned' in result.stdout.splitlines()
            except (OSError, subprocess.SubprocessError):
                cleaned = False
            print('mac:invitation-cache-removed' if cleaned else 'mac:invitation-cache-cleanup-pending', flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--build', required=True)
    parser.add_argument('--check', action='store_true', help='Check Mac signature and iPhone build without launching')
    parser.add_argument('--restart', action='store_true', help='Terminate an already-running RideCom on the iPhone')
    parser.add_argument('mac_debug_app', type=Path)
    args = parser.parse_args()
    if not valid_build(args.build):
        parser.error('Invalid expected iOS build')
    try:
        if args.check:
            verify_mac_debug(args.mac_debug_app)
            print('mac:debug-verified', flush=True)
            check_installed(args.device, args.build)
            print('iphone:expected-build-installed', flush=True)
        else:
            run(args.mac_debug_app, args.device, args.build, args.restart)
    except TrialError as error:
        parser.exit(1, f'{error}\n')
    except (OSError, RuntimeError, subprocess.SubprocessError):
        parser.exit(1, 'Production trial could not complete\n')


if __name__ == '__main__':
    main()
