"""Ownership-scoped cleanup for local test hosts; no application-name pkill."""
from __future__ import annotations

import fcntl
import json
import multiprocessing
import os
import re
import signal
import subprocess
import time
import uuid
from collections.abc import Generator, Sequence
from contextlib import contextmanager
from dataclasses import dataclass
from multiprocessing.process import BaseProcess
from pathlib import Path
from typing import Literal, Protocol, TypedDict, overload

IPHONE_DEVICE_TYPE = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro'


def _request_mac_transmission(directory: Path) -> None:
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        if (directory / 'ready').exists():
            (directory / 'send').touch(exist_ok=False)
            # The controller must still be alive during the active send window.
            time.sleep(15)
            return
        time.sleep(0.02)
    raise TimeoutError('Mac host did not become ready for its test transmission')


@contextmanager
def mac_send_controller(directory: Path) -> Generator[BaseProcess, None, None]:
    controller = multiprocessing.get_context('spawn').Process(
        target=_request_mac_transmission, args=(directory,), name='RideCom trial send controller')
    controller.start()
    try:
        yield controller
    finally:
        if controller.is_alive():
            controller.kill()
        controller.join(timeout=2)
        if controller.exitcode is None:
            raise RuntimeError('Could not reap the Mac send controller')


def stop_mac_send_controller_if_due(directory: Path, controller: BaseProcess) -> bool:
    try:
        started = float((directory / 'started').read_text())
    except FileNotFoundError:
        return False
    if controller.exitcode is not None:
        raise RuntimeError('The send controller exited before the commanded termination')
    if time.monotonic() < started + 1.65:
        return False
    controller.kill()
    controller.join(timeout=2)
    stopped = time.monotonic()
    if controller.exitcode != -signal.SIGKILL or not started + 1.35 <= stopped <= started + 2.75:
        raise RuntimeError('The send controller did not die during the required transmission window')
    pending = directory / 'stopped.tmp'
    pending.write_text(str(stopped))
    pending.replace(directory / 'stopped')
    return True


class SimulatorDeviceType(TypedDict):
    identifier: str


class SimulatorRuntime(TypedDict):
    name: str
    identifier: str
    version: str
    isAvailable: bool
    supportedDeviceTypes: list[SimulatorDeviceType]


def latest_runtime(runtimes: Sequence[SimulatorRuntime], platform: str, *device_types: str) -> str:
    required = set(device_types)
    available = [runtime for runtime in runtimes
                 if runtime['isAvailable'] and runtime['name'].startswith(platform)
                 and required <= {device['identifier'] for device in runtime.get('supportedDeviceTypes', [])}]
    if not available:
        raise ValueError(f'No available {platform} Simulator runtime for the required device types')
    return max(available, key=lambda runtime: tuple(map(int, runtime['version'].split('.'))))['identifier']


class SimulatorDevice(TypedDict, total=False):
    name: str
    udid: str
    state: str
    runtime: str
    isAvailable: bool
    deviceTypeIdentifier: str
    lastUsedAt: str


class SimulatorInventory(TypedDict):
    devices: dict[str, list[SimulatorDevice]]


class LeaseState(TypedDict, total=False):
    name: str
    udid: str
    executable: str
    reusable: bool


class LeaseRunner(Protocol):
    out: Path

    def run(self, name: str, command: list[str], *, timeout: int) -> bool: ...

    def record(self, name: str, command: list[str], status: str, code: int,
               started: float, reason: str) -> bool: ...


@contextmanager
def exclusive_run(path: str | os.PathLike[str]) -> Generator[None, None, None]:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('a') as lock:
        # Do not unlink a lock file: a waiter could otherwise lock a new inode.
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield


def process_listing() -> str:
    return subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True, timeout=10)


def matching_processes(executable: str | os.PathLike[str]) -> list[int]:
    expected = Path(executable).resolve()
    result = []
    for line in process_listing().splitlines():
        fields = line.strip().split(None, 1)
        if len(fields) == 2 and fields[0].isdigit() and Path(fields[1]).resolve() == expected:
            result.append(int(fields[0]))
    return result


@dataclass(frozen=True)
class ProcessIdentity:
    pid: int
    ppid: int
    uid: int
    started: float
    command: str
    state: str

    def same_process(self, other: ProcessIdentity | None, *, check_command: bool = True) -> bool:
        return (other is not None and (self.pid, self.uid, self.started) ==
                (other.pid, other.uid, other.started) and
                (not check_command or self.command == other.command))


def process_snapshot() -> dict[int, ProcessIdentity]:
    # Keep command lines only in memory for identity checks, never in evidence.
    output = subprocess.check_output(
        ['ps', '-ww', '-axo', 'pid=,ppid=,uid=,stat=,lstart=,command='],
        text=True, timeout=10, env={**os.environ, 'LC_ALL': 'C'})
    result = {}
    for line in output.splitlines():
        fields = line.split(None, 9)
        if len(fields) != 10:
            continue
        started = time.mktime(time.strptime(' '.join(fields[4:9]), '%a %b %d %H:%M:%S %Y'))
        info = ProcessIdentity(int(fields[0]), int(fields[1]), int(fields[2]),
                               started, fields[9], fields[3])
        result[info.pid] = info
    return result


def owned_process_tree(original: ProcessIdentity | None) -> list[ProcessIdentity]:
    snapshot = process_snapshot()
    root = snapshot.get(original.pid) if original else None
    # Commands may exec while running; birth time and UID still identify the root.
    if original is None or root is None or not original.same_process(root, check_command=False):
        return []
    owned = [root]
    seen = {root.pid}
    for parent in owned:
        for child in snapshot.values():
            if (child.pid not in seen and child.ppid == parent.pid and
                    child.uid == root.uid and child.started >= parent.started):
                owned.append(child)
                seen.add(child.pid)
    return owned


def live_owned_process(original: ProcessIdentity, snapshot: dict[int, ProcessIdentity]) -> bool:
    current = snapshot.get(original.pid)
    return current is not None and original.same_process(current) and not current.state.startswith('Z')


def signal_owned_process(original: ProcessIdentity, signum: int) -> None:
    # PPID can change after the parent exits. Never replace the captured identity
    # with a new occupant of that PID, even during TERM -> KILL escalation.
    if live_owned_process(original, process_snapshot()):
        try:
            os.kill(original.pid, signum)
        except ProcessLookupError:
            pass


def stop_process_tree(process: subprocess.Popen[str] | subprocess.Popen[bytes], original: ProcessIdentity | None) -> None:
    # Capture descendants before terminating their parent. A test executable may
    # have its own session/PGID, so killpg alone cannot reclaim it.
    owned = owned_process_tree(original)
    if not owned and process.poll() is None:
        raise RuntimeError('Cannot establish command process ownership')
    for signum in (signal.SIGTERM, signal.SIGKILL):
        for info in reversed(owned):
            signal_owned_process(info, signum)
        deadline = time.monotonic() + 2
        while True:
            process.poll()  # Reap our direct child; orphan zombies are not running.
            snapshot = process_snapshot()
            remaining = [info for info in owned if live_owned_process(info, snapshot)]
            if not remaining:
                process.wait(timeout=2)
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.05)
    raise RuntimeError('Owned command processes did not terminate: ' +
                       ', '.join(str(info.pid) for info in remaining))


def simulator_devices() -> list[SimulatorDevice]:
    data: SimulatorInventory = json.loads(subprocess.check_output(
        ['xcrun', 'simctl', 'list', 'devices', '-j'], text=True, timeout=60))
    result: list[SimulatorDevice] = []
    for runtime, devices in data['devices'].items():
        for device in devices:
            entry = device.copy()
            entry['runtime'] = runtime
            result.append(entry)
    return result


def simulator_resource_root() -> Path:
    # Shared across worktrees and both validation entry points.
    return Path('/tmp') / f'RideIntercom-AudioE2E-{os.getuid()}'


class SimulatorLease:
    """Journal before creation, so interruption between create/UUID is recoverable.

    A reusable lease retains exactly one powered-off device. Ephemeral leases
    delete it. Only the recorded full name and (when known) UUID are eligible.
    """
    def __init__(self, runner: LeaseRunner, journal: str | os.PathLike[str], *, stage: str = 'simulator') -> None:
        self.runner = runner
        self.journal = Path(journal)
        self.stage = stage
        self.state: LeaseState = json.loads(self.journal.read_text()) if self.journal.exists() else {}
        self.acquired = False

    def save(self) -> None:
        self.journal.parent.mkdir(parents=True, exist_ok=True)
        temporary = self.journal.with_suffix('.tmp')
        temporary.write_text(json.dumps(self.state, indent=2) + '\n')
        temporary.replace(self.journal)

    def reserve(self, name: str, reusable: bool = False) -> None:
        self.state = {'name': name, 'reusable': reusable}
        self.save()

    def identify(self, device_id: str) -> None:
        self.state['udid'] = device_id
        self.save()

    def create_reserved(self, runtime: str, device_type: str) -> str:
        """Create the reserved device and record its ID for cleanup."""
        stage = f'{self.stage}-create'
        command = ['xcrun', 'simctl', 'create', self.state['name'], device_type, runtime]
        if not self.runner.run(stage, command, timeout=60):
            raise RuntimeError(f'{stage} failed')
        device_id = (self.runner.out / f'{stage}.log').read_text().strip()
        self.identify(device_id)
        return device_id

    def owned_devices(self) -> list[SimulatorDevice]:
        return [d for d in simulator_devices() if d['name'] == self.state.get('name')
                and (not self.state.get('udid') or d['udid'] == self.state['udid'])]

    @overload
    def prepare(self, runtime: str, device_type: str, reusable: bool = True, delete_all: Literal[False] = False) -> str: ...

    @overload
    def prepare(self, runtime: str | None, device_type: str | None, reusable: bool = True, *, delete_all: Literal[True]) -> None: ...

    def prepare(self, runtime: str | None, device_type: str | None, reusable: bool = True,
                delete_all: bool = False) -> str | None:
        """Recover lost journals by inspecting the reserved test-device names.

        Caller holds the shared run lock through final cleanup. Never adopt or
        delete a booted device: it may be in manual use outside that lock.
        """
        if not delete_all and (runtime is None or device_type is None):
            raise ValueError('Creating a simulator requires a runtime and device type')
        managed = [d for d in simulator_devices() if re.fullmatch(
            r'RideIntercom (?:Audio E2E [0-9a-f]{8}|Validation .+|Recovery Tests)', d['name'])]
        (self.runner.out / f'{self.stage}-inventory.json').write_text(json.dumps(managed, indent=2) + '\n')
        if any(d['state'] != 'Shutdown' for d in managed):
            raise RuntimeError('Managed simulator is in use; stop its owner before retrying')
        self.acquired = True
        if not self.cleanup_host(f'{self.stage}-previous'):
            raise RuntimeError('A previous host requires ownership review before retrying')
        candidates = [d for d in managed if d.get('isAvailable') and d.get('runtime') == runtime
                      and d.get('deviceTypeIdentifier') == device_type] if not delete_all else []
        selected = max(candidates, key=lambda d: (d['udid'] == self.state.get('udid'), d.get('lastUsedAt', ''), d['udid']), default=None)
        if selected:
            self.reserve(selected['name'], reusable=reusable)
            self.identify(selected['udid'])
        for index, device in enumerate(managed):
            if selected and device['udid'] == selected['udid']:
                continue
            # An available managed device of another type belongs to another lease
            # (the iOS validation keeps an iPhone and an iPad); leave it in place.
            if (not delete_all and device.get('isAvailable') and device.get('deviceTypeIdentifier')
                    and device['deviceTypeIdentifier'] != device_type):
                continue
            # Recheck state/identity immediately before deletion.
            current = next((d for d in simulator_devices() if d['udid'] == device['udid']), None)
            if current is None:
                continue
            if current['state'] != 'Shutdown' or current['name'] != device['name']:
                raise RuntimeError('Managed simulator changed during cleanup')
            if not self.runner.run(f'{self.stage}-prune-{index}', ['xcrun', 'simctl', 'delete', device['udid']], timeout=60):
                raise RuntimeError('Could not delete unused managed simulator')
        if selected:
            return selected['udid']
        if delete_all:
            self.journal.unlink(missing_ok=True)
            self.state = {}
            return None
        assert runtime is not None and device_type is not None
        self.reserve('RideIntercom Audio E2E ' + uuid.uuid4().hex[:8], reusable=reusable)
        return self.create_reserved(runtime, device_type)

    def cleanup_host(self, prefix: str) -> bool:
        # Older journals recorded only a binary path. With standard DerivedData
        # that path may also belong to a GUI-launched host; it proves no ownership.
        executable = self.state.get('executable')
        if not executable:
            return True
        started = time.monotonic()
        try:
            if matching_processes(executable):
                raise RuntimeError('A recorded host is running, but its path does not establish process ownership')
            self.state.pop('executable')
            self.save()
            return self.runner.record(prefix + '-host', [], 'passed', 0, started, 'No recorded host remains')
        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
            return self.runner.record(prefix + '-host', [], 'failed', 1, started, str(error))

    def cleanup(self, prefix: str) -> bool:
        success = self.cleanup_host(prefix)
        if not self.state:
            return success
        reusable = self.state.get('reusable', False)
        try:
            devices = self.owned_devices()
            for index, device in enumerate(devices):
                if device['state'] != 'Shutdown':
                    result = self.runner.run(f'{prefix}-shutdown-{index}', ['xcrun', 'simctl', 'shutdown', device['udid']], timeout=60)
                    success = result and success
                if not reusable:
                    result = self.runner.run(f'{prefix}-delete-{index}', ['xcrun', 'simctl', 'delete', device['udid']], timeout=60)
                    success = result and success
            if devices and success:
                started = time.monotonic()
                owned_ids = {device['udid'] for device in devices}
                expected = dict.fromkeys(owned_ids, 'Shutdown') if reusable else {}
                observed = {device['udid']: device['state'] for device in simulator_devices()
                            if device['udid'] in owned_ids}
                matches = observed == expected
                reason = ('Owned device inventory confirms cleanup' if matches else
                          'Owned device inventory does not match the expected cleanup state')
                success = self.runner.record(prefix + '-verify', [], 'passed' if matches else 'failed',
                                             0 if matches else 1, started, reason)
            if success and not reusable:
                self.journal.unlink(missing_ok=True)
                self.state = {}
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
            return self.runner.record(prefix + '-simulator', [], 'failed', 1, time.monotonic(), type(error).__name__)
        return success
