"""Receive a signed trial invitation from the Mac app without logging its URL."""

import argparse
import ctypes
import errno
import os
import select
import stat
import subprocess
import tempfile
import time
from pathlib import Path
from uuid import UUID

ACL_TYPE_EXTENDED = 0x100  # Darwin's sys/acl.h


def has_no_extended_acl(descriptor: int) -> bool:
    system = ctypes.CDLL(None, use_errno=True)
    get_acl = system.acl_get_fd_np
    get_acl.argtypes = [ctypes.c_int, ctypes.c_int]
    get_acl.restype = ctypes.c_void_p
    acl = get_acl(descriptor, ACL_TYPE_EXTENDED)
    if acl is None:
        return ctypes.get_errno() == errno.ENOENT
    free_acl = system.acl_free
    free_acl.argtypes = [ctypes.c_void_p]
    free_acl(acl)
    return False


def receive(executable: Path, trial_id: UUID) -> bytes:
    reader, writer = os.pipe()
    try:
        with tempfile.TemporaryFile() as diagnostics:
            try:
                child = subprocess.Popen(
                    [executable, '--ridecom-prepare-production-trial', str(trial_id), str(writer)],
                    pass_fds=(writer,), stdout=diagnostics, stderr=subprocess.STDOUT,
                )
            finally:
                os.close(writer)
            deadline = time.monotonic() + 25
            try:
                collected = bytearray()
                while len(collected) <= 8192:
                    readable, _, _ = select.select([reader], [], [], max(0, deadline - time.monotonic()))
                    if not readable:
                        raise TimeoutError()
                    chunk = os.read(reader, 8193 - len(collected))
                    if not chunk:
                        break
                    collected.extend(chunk)
                result = child.wait(timeout=max(0, deadline - time.monotonic()))
                if (result != 0 or len(collected) > 8192
                        or not collected.startswith(b'rideintercom://join?token=')):
                    diagnostics.seek(0)
                    known = {
                        b'ridecom.trialInvitation.outputPending',
                        *(b'ridecom.trialInvitation.refused ' + reason for reason in (
                            b'accountUnavailable', b'memberUnavailable', b'identityUnavailable',
                            b'existingGroup', b'outputUnavailable', b'storageOrSigning',
                        )),
                    }
                    reason = next((line.decode('ascii') for line in diagnostics.read(4096).splitlines()
                                   if line in known), 'ridecom.trialInvitation.refused')
                    raise RuntimeError(reason)
                return bytes(collected)
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()
    finally:
        os.close(reader)


def prepare(executable: Path, trial_id: UUID, directory: Path) -> None:
    folder = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        metadata = os.fstat(folder)
        if (metadata.st_uid != os.geteuid() or stat.S_IMODE(metadata.st_mode) != 0o700
                or not has_no_extended_acl(folder)):
            raise RuntimeError('ridecom.trialInvitation.outputDirectoryUnavailable')
        try:
            os.stat('invitation.url', dir_fd=folder, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            raise RuntimeError('ridecom.trialInvitation.outputUnavailable')
        invitation = receive(executable, trial_id)
        # Only publish after the complete value has been received.
        staged = os.open('.invitation.pending', os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                         0o600, dir_fd=folder)
        try:
            with os.fdopen(staged, 'wb') as file:
                os.fchmod(file.fileno(), 0o600)
                if not has_no_extended_acl(file.fileno()):
                    raise RuntimeError('ridecom.trialInvitation.outputUnavailable')
                file.write(invitation)
                file.flush()
                os.fsync(file.fileno())
            os.link('.invitation.pending', 'invitation.url', src_dir_fd=folder, dst_dir_fd=folder)
        finally:
            os.unlink('.invitation.pending', dir_fd=folder)
    finally:
        os.close(folder)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('executable', type=Path)
    parser.add_argument('trial_id', type=UUID)
    parser.add_argument('output_directory', type=Path)
    options = parser.parse_args()
    try:
        prepare(options.executable.resolve(strict=True), options.trial_id, options.output_directory)
    except RuntimeError as error:
        raise SystemExit(str(error)) from None
    except (OSError, subprocess.SubprocessError):
        raise SystemExit('ridecom.trialInvitation.outputUnavailable') from None
    print('ridecom.trialInvitation.prepared')
