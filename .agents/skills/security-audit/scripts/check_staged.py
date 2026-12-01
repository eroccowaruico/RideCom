"""Inspect staged changes or the committed project locally. Emit only a closed vocabulary."""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from collections.abc import Iterator, Sequence
from typing import Literal, TypedDict

MAX_BYTES = 2 * 1024 * 1024
BATCH_BYTES = 4 * MAX_BYTES
# Flags are review signals. Unknown formats and operational controls need separate evidence.
PATTERNS = {
    'private-key': re.compile(rb'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----'),
    'credential': re.compile(
        rb'\b(?:gh[pousr]_[a-z0-9]{24,}|github_pat_[a-z0-9_]{30,}|'
        rb'sk-[a-z0-9_-]{24,}|(?:AKIA|ASIA)[A-Z0-9]{16}|'
        rb'eyJ[a-z0-9_-]{6,}\.eyJ[a-z0-9_-]{6,}\.[a-z0-9_-]{8,}|'
        rb'bearer[ \t]+[a-z0-9._~+/-]{12,})\b|'
        rb'\b(?:[a-z0-9_-]{0,64}(?:token|password|api[_-]?key|client[_-]?secret))'
        rb"""["']?\s*[:=]\s*["'][a-z0-9._~+/=-]{12,}["']""",
        re.IGNORECASE),
    'personal-data': re.compile(
        rb'[a-z0-9._%+-]{1,64}@[a-z0-9.-]{1,253}\.[a-z]{2,}|/(?:Users|home)/[\w.-]+', re.IGNORECASE),
}


class ReportDetails(TypedDict, total=False):
    signals: list[str]
    changes: dict[str, list[str]]


class Report(ReportDetails):
    state: Literal['empty', 'review', 'checked', 'matches', 'changed', 'unavailable']


def git(*args: str | bytes, requests: bytes | None = None) -> bytes:
    # No inherited tokens, tracing, replacement objects, external diff or lazy network fetch.
    return subprocess.run(
        ['/usr/bin/git', '--no-replace-objects', '-c', 'core.fsmonitor=false', *args],
        env={'PATH': '/usr/bin:/bin', 'LC_ALL': 'C', 'GIT_CONFIG_NOSYSTEM': '1',
             'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_ALLOW_PROTOCOL': '', 'GIT_NO_LAZY_FETCH': '1',
             'GIT_TERMINAL_PROMPT': '0', 'GIT_OPTIONAL_LOCKS': '0'},
        input=requests, stdin=subprocess.DEVNULL if requests is None else None,
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        check=True, timeout=30).stdout


def detect(data: bytes, signals: set[str]) -> None:
    for label, pattern in PATTERNS.items():
        if pattern.search(data):
            signals.add(label)


def sensitive_path(path: bytes) -> bool:
    components = path.lower().split(b'/')
    name = components[-1]
    return (name == b'.env' or name.startswith((b'.env.', b'.dev.vars')) or
            name.endswith((b'.p8', b'.p12', b'.pfx', b'.pem', b'.key', b'.mobileprovision')) or
            name in (b'id_rsa', b'id_ed25519', b'.netrc', b'.npmrc') or
            any(part in (b'.ssh', b'.aws', b'.gnupg') for part in components))


def validate_oid(oid: str, *, allow_tree: bool = False) -> None:
    if not re.fullmatch(r'[a-f0-9]{40}|[a-f0-9]{64}', oid):
        raise ValueError
    if git('rev-parse', '--verify', oid + '^{object}').strip() != oid.encode():
        raise ValueError
    kind = git('cat-file', '-t', oid).strip()
    if kind != b'commit' and not (allow_tree and kind == b'tree'):
        raise ValueError


def raw_changes(*revisions: str) -> bytes:
    return git('diff', '--raw', '-z', '--abbrev=64', '--no-renames', '--no-relative',
               '--no-ext-diff', '--no-textconv', '--ignore-submodules=none', *revisions, '--')


def snapshot_entries(option: str | None, revisions: Sequence[str]) -> Iterator[tuple[bytes, bytes, bytes, bytes, int | None]]:
    if option == '--project':
        tree = git('ls-tree', '--full-tree', '-r', '-l', '-z', revisions[0] if revisions else 'HEAD')
        for record in tree.split(b'\0')[:-1]:
            header, path = record.split(b'\t', 1)
            mode, _, oid, size = header.split()
            yield path, mode, oid, b'M', int(size) if size.isdigit() else None
        return
    entries = raw_changes(*revisions) if revisions else raw_changes('--cached')
    fields = entries.split(b'\0')
    if fields.pop() or len(fields) % 2:
        raise ValueError
    for header, path in zip(fields[::2], fields[1::2]):
        _, mode, _, oid, status = header.split()
        yield path, mode, oid, status, None


def area(path: bytes) -> str:
    if path.startswith(b'RideIntercom/packages/'):
        return 'packages'
    top = path.split(b'/')[0]
    return {b'RideIntercom': 'app', b'RideIntercomWidgets': 'extensions',
            b'RideIntercomWatch': 'extensions', b'Configuration': 'build', b'server': 'server',
            b'.github': 'ci', b'.agents': 'audit', b'scripts': 'tooling', b'docs': 'docs',
            b'RideIntercom.xcodeproj': 'build', b'RideIntercomTests': 'tests',
            b'RideIntercomUITests': 'tests', b'RideIntercomAudioE2ETests': 'tests',
            b'RideIntercomWatchUITests': 'tests'}.get(top, 'other')


def resolve_blob_sizes(blobs: dict[bytes, int | None]) -> dict[bytes, int]:
    sizes = {oid: size for oid, size in blobs.items() if size is not None}
    unknown = [oid for oid, size in blobs.items() if size is None]
    if unknown:
        response = git('cat-file', '--batch-check', requests=b'\n'.join(unknown) + b'\n')
        for oid, row in zip(unknown, response.splitlines(), strict=True):
            prefix = oid + b' blob '
            size = row[len(prefix):]
            if not row.startswith(prefix) or not size.isdigit():
                raise ValueError
            sizes[oid] = int(size)
    return sizes


def read_blob_batch(batch: dict[bytes, int]) -> Iterator[bytes]:
    response = git('cat-file', '--batch', requests=b'\n'.join(batch) + b'\n')
    offset = 0
    for oid, size in batch.items():
        header = oid + b' blob ' + str(size).encode() + b'\n'
        if not response.startswith(header, offset):
            raise ValueError
        start = offset + len(header)
        end = start + size
        if response[end:end + 1] != b'\n':
            raise ValueError
        yield response[start:end]
        offset = end + 1
    if offset != len(response):
        raise ValueError


def inspect_blobs(blobs: dict[bytes, int | None], signals: set[str]) -> None:
    batch: dict[bytes, int] = {}
    batch_size = 0

    def inspect(batch: dict[bytes, int]) -> None:
        for blob in read_blob_batch(batch):
            try:
                blob.decode('utf-8')
            except UnicodeDecodeError:
                signals.add('opaque')
                continue
            if b'\0' in blob:
                signals.add('opaque')
                continue
            detect(blob, signals)

    for oid, size in resolve_blob_sizes(blobs).items():
        if size > MAX_BYTES:
            signals.add('opaque')
            continue
        entry_size = size + len(oid) + 32
        if batch_size + entry_size > BATCH_BYTES:
            inspect(batch)
            batch.clear()
            batch_size = 0
        batch[oid] = size
        batch_size += entry_size
    if batch:
        inspect(batch)


def inspect_snapshot(option: str | None, revisions: Sequence[str]) -> Report:
    signals: set[str] = set()
    changes: dict[str, set[str]] = {}
    blobs: dict[bytes, int | None] = {}
    seen = False
    for path, mode, oid, status, size in snapshot_entries(option, revisions):
        seen = True
        if option == '--changes':
            action = {b'A': 'add', b'M': 'modify', b'T': 'replace', b'D': 'remove'}.get(status, 'unknown')
            changes.setdefault(area(path), set()).add(action)
        detect(path, signals)
        if status == b'D':
            continue
        if status not in (b'A', b'M', b'T') or mode not in (b'100644', b'100755'):
            signals.add('opaque')
            continue
        if sensitive_path(path):
            signals.add('sensitive-file')
            continue
        if not re.fullmatch(rb'[a-f0-9]{40}|[a-f0-9]{64}', oid):
            raise ValueError
        blobs[oid] = size
    inspect_blobs(blobs, signals)
    report: Report = {'state': 'empty' if not seen else 'review' if signals else 'checked',
                      'signals': sorted(signals)}
    if option == '--changes':
        report['changes'] = {key: sorted(actions) for key, actions in changes.items()}
    return report


def audit(args: Sequence[str]) -> Report:
    if any(key in os.environ for key in (
        'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_COMMON_DIR',
        'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_NAMESPACE',
    )):
        raise ValueError
    option = args[0] if args else None
    revisions = args[1:]
    if option == '--project' and len(revisions) == 1:
        validate_oid(revisions[0])
    elif option in ('--changes', '--match-index') and len(revisions) == 2:
        base, target = revisions
        validate_oid(base)
        validate_oid(target, allow_tree=True)
        if option == '--match-index':
            head = git('rev-parse', '--verify', 'HEAD').decode().strip()
            git('merge-base', '--is-ancestor', base, head)
            approved_delta = raw_changes(base, target)
            same = bool(approved_delta) and approved_delta == raw_changes('--cached', head)
            return {'state': 'matches' if same else 'changed'}
    elif revisions or option not in (None, '--changes', '--project'):
        raise ValueError
    return inspect_snapshot(option, revisions)


def main() -> int:
    try:
        report: Report = audit(sys.argv[1:])
    except (OSError, ValueError, subprocess.SubprocessError):
        report = {'state': 'unavailable', 'signals': []}
    print(json.dumps(report, sort_keys=True))
    state = report['state']
    return {'empty': 0, 'checked': 0, 'matches': 0, 'changed': 1, 'review': 1, 'unavailable': 2}[state]


if __name__ == '__main__':
    sys.exit(main())
