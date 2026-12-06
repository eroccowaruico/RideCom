#!/usr/bin/env bash
set -euo pipefail

XCFRAMEWORK_PATH="${1:-}"
API="${2:-auto}"

if [[ -z "${XCFRAMEWORK_PATH}" || ( "${API}" != auto && "${API}" != objc && "${API}" != modular ) ]]; then
  echo "Usage: $0 path/to/WebRTC.xcframework [auto|objc|modular]" >&2
  exit 2
fi

if [[ ! -d "${XCFRAMEWORK_PATH}" ]]; then
  echo "WebRTC.xcframework was not found: ${XCFRAMEWORK_PATH}" >&2
  exit 1
fi

if [[ "${API}" == auto ]]; then
  API=objc
  modular_header="$(find "${XCFRAMEWORK_PATH}" -name RideComRTC.h -type f -print -quit)"
  if [[ -n "${modular_header}" ]]; then
    API=modular
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 "${SCRIPT_DIR}/webrtc_privacy.py" "${XCFRAMEWORK_PATH}"

# Validate the manifest and the actual binaries, not just any folders found.
python3 - "${XCFRAMEWORK_PATH}" "${API}" <<'PYTHON'
import pathlib, plistlib, re, subprocess, sys
root = pathlib.Path(sys.argv[1])

def uuids(path):
    output = subprocess.check_output(['xcrun', 'dwarfdump', '--uuid', str(path)], text=True)
    values = set(re.findall(r'UUID: ([0-9A-Fa-f-]+) \(([^)]+)\)', output))
    if not values:
        raise ValueError(f'Missing UUID: {path}')
    return values

try:
    with (root / 'Info.plist').open('rb') as source:
        libraries = plistlib.load(source)['AvailableLibraries']
    expected = {('ios', ''): {'arm64'}, ('ios', 'simulator'): {'arm64', 'x86_64'},
                ('macos', ''): {'arm64'}}
    found = {}
    for library in libraries:
        platform = (library['SupportedPlatform'], library.get('SupportedPlatformVariant', ''))
        framework = root / library['LibraryIdentifier'] / library['LibraryPath']
        binary = framework / 'WebRTC'
        actual = set(subprocess.check_output(['lipo', '-archs', str(binary)], text=True).split())
        declared = set(library['SupportedArchitectures'])
        if actual != declared:
            raise ValueError(f'{binary}: declared {declared}, actual {actual}')
        symbols_path = library.get('DebugSymbolsPath')
        # Device and desktop symbols are required for App Store distribution.
        if not symbols_path and platform in {('ios', ''), ('macos', '')}:
            raise ValueError(f'Missing dSYM declaration: {binary}')
        if symbols_path:
            dwarf = (framework.parent / symbols_path / 'WebRTC.framework.dSYM'
                     / 'Contents/Resources/DWARF/WebRTC')
            if not dwarf.is_file():
                raise ValueError(f'Missing dSYM: {dwarf}')
            binary_uuids = uuids(binary)
            if {architecture for _, architecture in binary_uuids} != actual or binary_uuids != uuids(dwarf):
                raise ValueError(f'dSYM UUID mismatch: {binary} and {dwarf}')
        found.setdefault(platform, set()).update(actual)
        modular = sys.argv[2] == 'modular'
        camera_header = any(re.search(r'AVCapture|RTCCamera', h.name) for h in (framework / 'Headers').glob('*.h'))
        for architecture in sorted(actual) if modular else [None]:
            options = ['-arch', architecture] if architecture else []
            symbols = subprocess.check_output(['nm', '-g', *options, str(binary)], text=True)
            sdk = (platform, architecture) if architecture else platform
            if modular and not re.search(r'^[ \t]*[0-9a-fA-F]+ T _RideComRTCFactoryCreate$', symbols, re.M):
                raise ValueError(f'Missing modular factory export ({sdk})')
            if camera_header or re.search(r'AVCapture|RTCCamera', symbols):
                if modular:
                    raise ValueError(f'Camera API present in modular SDK ({sdk})')
                print(f'Camera API present in vendor SDK ({sdk}).')
    for platform, architectures in expected.items():
        if architectures != found.get(platform, set()):
            raise ValueError(f'Incorrect or missing architectures: {platform} {architectures}')
except Exception as error:
    print(f'Invalid WebRTC.xcframework: {error}', file=sys.stderr)
    sys.exit(1)
PYTHON

required_headers=(
  WebRTC.h
  RTCAudioSource.h
  RTCAudioTrack.h
  RTCConfiguration.h
  RTCDataChannel.h
  RTCDataChannelConfiguration.h
  RTCIceCandidate.h
  RTCIceServer.h
  RTCMediaConstraints.h
  RTCPeerConnection.h
  RTCPeerConnectionFactory.h
  RTCSessionDescription.h
)
if [[ "${API}" == modular ]]; then
  required_headers=(WebRTC.h RideComRTC.h)
fi

missing_count=0

framework_dirs="$(find "${XCFRAMEWORK_PATH}" -path '*/WebRTC.framework' -type d | sort)"
while IFS= read -r framework_dir; do
  [[ -n "${framework_dir}" ]] || continue
  headers_dir="${framework_dir}/Headers"
  if [[ ! -d "${headers_dir}" && -d "${framework_dir}/Versions/A/Headers" ]]; then
    headers_dir="${framework_dir}/Versions/A/Headers"
  fi

  if [[ ! -d "${headers_dir}" ]]; then
    echo "Missing Headers directory: ${framework_dir}" >&2
    missing_count=$((missing_count + 1))
    continue
  fi

  for header in "${required_headers[@]}"; do
    if [[ ! -f "${headers_dir}/${header}" ]]; then
      echo "Missing ${header} in ${headers_dir}" >&2
      missing_count=$((missing_count + 1))
    fi
  done

  if [[ -f "${headers_dir}/WebRTC.h" ]]; then
    imported_headers="$(sed -n 's/^#import <WebRTC\/\([^>]*\.h\)>.*/\1/p' "${headers_dir}/WebRTC.h" | sort -u)"
    while IFS= read -r imported_header; do
      [[ -n "${imported_header}" ]] || continue
      if [[ ! -f "${headers_dir}/${imported_header}" ]]; then
        echo "Missing ${imported_header} imported by WebRTC.h in ${headers_dir}" >&2
        missing_count=$((missing_count + 1))
      fi
    done <<< "${imported_headers}"
  fi
done <<< "${framework_dirs}"

if [[ "${missing_count}" -ne 0 ]]; then
  echo "WebRTC.xcframework header verification failed: ${missing_count} missing item(s)." >&2
  exit 1
fi

echo "WebRTC.xcframework privacy resource, slice, dSYM UUID, and header verification passed: ${XCFRAMEWORK_PATH}"
