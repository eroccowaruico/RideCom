"""Run a RideCom TestFlight call trial over Xcode's attached device console."""

import argparse
import base64
import json
import os
import selectors
import stat
import subprocess
import time
from collections.abc import Callable, Generator, Mapping
from contextlib import contextmanager
from pathlib import Path
from typing import IO

from prepare_installed_call_trial import (
    APP_ID,
    installed_apps,
    installed_build,
    valid_build,
)
from prepare_mac_production_trial import has_no_extended_acl

PREFIX = b'RIDE_TEST_CONSOLE '
RESULTS = frozenset(b'''
    ready unavailable rejected authorized failed production preview internetOnly nearbyOnly allRoutes
    sync-finished prepared started-muted idle internet-connected nearby-connected waiting
    removed ended muted unmuted saved
'''.split())


class TrialError(ValueError):
    pass


def prepared_frames(path: Path) -> list[tuple[bytes, bytes, int]]:
    with path.open('rb') as stream:
        plan = json.loads(stream.read(65_537))
    if not isinstance(plan, list) or not 1 <= len(plan) <= 32:
        raise TrialError('A plan must contain 1–32 steps')
    frames = []
    for step in plan:
        if not isinstance(step, dict) or not set(step) <= {'request', 'expected', 'delaySeconds'}:
            raise TrialError('Invalid trial step')
        request, expected, delay = step.get('request'), step.get('expected'), step.get('delaySeconds', 0)
        if (
            not isinstance(request, dict) or not isinstance(expected, str) or len(expected) > 32
            or expected.encode() not in RESULTS - {b'ready', b'unavailable', b'rejected', b'failed'}
            or type(delay) is not int or not 0 <= delay <= 90
        ):
            raise TrialError('Invalid trial step')
        frames.append((encode_request(request), expected.encode(), delay))
    return frames


def encode_request(fields: Mapping[str, object]) -> bytes:
    request = dict(fields)
    invitation_file = request.pop('invitationFile', None)
    if 'invitation' in request:
        raise TrialError('Use a private invitation file')
    if invitation_file is not None:
        if not isinstance(invitation_file, (str, Path)):
            raise TrialError('Use a private invitation file')
        descriptor = os.open(invitation_file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(descriptor, 'rb') as invitation:
            info = os.fstat(descriptor)
            if (
                not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & 0o077 or not 1 <= info.st_size <= 8192
                or not has_no_extended_acl(descriptor)
            ):
                raise TrialError('Use a private invitation file')
            data = invitation.read(8193)
            if not 1 <= len(data) <= 8192:
                raise TrialError('Use a private invitation file')
            request['invitation'] = base64.b64encode(data).decode('ascii')
    frame = json.dumps(request, separators=(',', ':')).encode()
    if len(frame) >= 12_288:
        raise TrialError('Request is too large')
    return frame + b'\n'


def read_result(
    console: IO[bytes], reader: selectors.BaseSelector, timeout: float,
    *, prefix: bytes = PREFIX, results: frozenset[bytes] = RESULTS,
) -> bytes:
    deadline = time.monotonic() + timeout
    line = b''
    overflow = False
    while (remaining := deadline - time.monotonic()) > 0 and reader.select(remaining):
        chunk = os.read(console.fileno(), 4096)
        if not chunk:
            break
        for byte in chunk:
            if byte == 10:
                candidate = line.removesuffix(b'\r').removeprefix(prefix)
                if not overflow and line.startswith(prefix) and candidate in results:
                    return candidate
                line = b''
                overflow = False
            elif len(line) < 80 and not overflow:
                line += bytes([byte])
            else:
                overflow = True
    raise TrialError('No trial response from the installed app')


def check_installed(device: str, build: str) -> None:
    apps = installed_apps(device)
    if apps is None or installed_build(apps) != build:
        raise TrialError('The expected RideCom build is not installed')


@contextmanager
def connect(device: str, build: str, restart: bool) -> Generator[Callable[[bytes, float], bytes]]:
    check_installed(device, build)
    command = ['xcrun', 'devicectl', 'device', 'process', 'launch', '--device', device, '--console']
    if restart:
        command.append('--terminate-existing')
    command.extend([APP_ID, '--', '--ridecom-test-console'])
    client = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    writer, output = client.stdin, client.stdout
    assert writer is not None and output is not None
    try:
        with selectors.DefaultSelector() as reader:
            reader.register(output, selectors.EVENT_READ)
            if read_result(output, reader, 30) != b'ready':
                raise TrialError('The trial console is unavailable')
            def send(frame: bytes, timeout: float) -> bytes:
                writer.write(frame)
                writer.flush()
                return read_result(output, reader, timeout)

            yield send
    finally:
        if client.poll() is None:
            # Avoid forwarding a catchable signal to the device application.
            client.kill()
        client.wait()
        writer.close()
        output.close()



def run(device: str, build: str, frames: list[tuple[bytes, bytes, int]], restart: bool) -> None:
    with connect(device, build, restart) as send:
        for frame, expected, delay in frames:
            time.sleep(delay)
            result = send(frame, 60)
            print(result.decode('ascii'), flush=True)
            if result != expected:
                raise TrialError('Trial result did not match the expected state')

def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--build', required=True)
    parser.add_argument('--restart', action='store_true', help='Terminate an already-running RideCom first')
    parser.add_argument('plan', type=Path)
    args = parser.parse_args()
    if not valid_build(args.build):
        parser.error('Invalid expected iOS build')
    try:
        run(args.device, args.build, prepared_frames(args.plan), args.restart)
    except TrialError as error:
        parser.exit(1, f'{error}\n')
    except (OSError, ValueError, TypeError):
        parser.exit(1, 'Cannot read the trial plan or contact the device console\n')


if __name__ == '__main__':
    main()
