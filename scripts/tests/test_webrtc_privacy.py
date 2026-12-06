"""Privacy resource layout checks without compiling WebRTC or using signing keys."""
from __future__ import annotations

import os
import plistlib
import shutil
import stat
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / 'scripts/BuildWebRTC'
PRIVACY = plistlib.dumps({
    'NSPrivacyTracking': False,
    'NSPrivacyTrackingDomains': [],
    'NSPrivacyCollectedDataTypes': [],
    'NSPrivacyAccessedAPITypes': [{
        'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategorySystemBootTime',
        'NSPrivacyAccessedAPITypeReasons': ['35F9.1'],
    }],
})
HEADERS = ['WebRTC', 'RTCAudioSource', 'RTCAudioTrack', 'RTCConfiguration', 'RTCDataChannel', 'RTCDataChannelConfiguration', 'RTCIceCandidate', 'RTCIceServer', 'RTCMediaConstraints', 'RTCPeerConnection', 'RTCPeerConnectionFactory', 'RTCSessionDescription']


class WebRTCPrivacyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.base = Path(self.temporary.name)
        self.root = self.base / 'WebRTC.xcframework'
        self.root.mkdir()
        self.commands = self.base / 'bin'
        self.commands.mkdir()
        self.env = dict(os.environ, PATH=str(self.commands) + os.pathsep + os.environ['PATH'])
        # Stub only Mach-O tools; the real verify/import scripts inspect all paths/plists.
        self.command('lipo', '''case "$*" in
*-archs*ios-arm64*|*-archs*macos-arm64*) echo arm64;;
*-archs*) echo arm64 x86_64;;
*) cp "$4" "$3";;
esac''')
        self.command('nm', 'exit 0')
        self.command('xcrun', '''if [ "$1" = dwarfdump ]; then
printf 'UUID: 11111111-1111-1111-1111-111111111111 (arm64) fixture\n'
fi''')
        libraries = []
        for identifier, platform, variant in [('ios-arm64', 'ios', ''),
                ('ios-x86_64_arm64-simulator', 'ios', 'simulator'),
                ('macos-arm64', 'macos', '')]:
            framework = self.root / identifier / 'WebRTC.framework'
            contents = framework / 'Versions/A' if platform == 'macos' else framework
            (contents / 'Headers').mkdir(parents=True)
            for header in HEADERS:
                (contents / 'Headers' / (header + '.h')).write_text('// fixture\n')
            (contents / 'WebRTC').write_bytes(b'unchanged binary fixture')
            resource = contents / 'Resources' if platform == 'macos' else contents
            resource.mkdir(exist_ok=True)
            (resource / 'PrivacyInfo.xcprivacy').write_bytes(PRIVACY)
            if platform == 'macos':
                (framework / 'Versions/Current').symlink_to('A')
                for name in ['Headers', 'Resources', 'WebRTC']:
                    (framework / name).symlink_to('Versions/Current/' + name)
                self.mac = framework
            entry = {'LibraryIdentifier': identifier, 'LibraryPath': 'WebRTC.framework',
                         'SupportedPlatform': platform, 'SupportedArchitectures': ['arm64']}
            if variant:
                entry['SupportedArchitectures'].append('x86_64')
            if variant:
                entry['SupportedPlatformVariant'] = variant
            if identifier == 'ios-arm64' or platform == 'macos':
                entry['DebugSymbolsPath'] = 'dSYMs'
                dwarf = framework.parent / 'dSYMs/WebRTC.framework.dSYM/Contents/Resources/DWARF/WebRTC'
                dwarf.parent.mkdir(parents=True)
                dwarf.write_bytes(b'unchanged symbols fixture')
            libraries.append(entry)
        (self.root / 'Info.plist').write_bytes(plistlib.dumps({'AvailableLibraries': libraries}))
        self.manifest = self.mac / 'Versions/A/Resources/PrivacyInfo.xcprivacy'
        self.legacy = self.mac / 'Versions/A/Versions/A/Resources/PrivacyInfo.xcprivacy'

    def command(self, name: str, body: str) -> None:
        path = self.commands / name
        path.write_text('#!/bin/sh\nset -eu\n' + body + '\n')
        path.chmod(0o755)

    def verify(self, *options: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run([str(SCRIPTS / 'verify-webrtc-xcframework.sh'), str(self.root), *options],
                              env=self.env, capture_output=True, text=True, check=False)

    def test_standard_resources_and_manifest_bytes_are_accepted(self) -> None:
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.mac / 'Resources/PrivacyInfo.xcprivacy').read_bytes(), PRIVACY)

    def test_mac_distribution_requires_arm64_debug_symbols(self) -> None:
        manifest_path = self.root / 'Info.plist'
        manifest = plistlib.loads(manifest_path.read_bytes())
        mac = next(item for item in manifest['AvailableLibraries'] if item['SupportedPlatform'] == 'macos')
        symbol_path = mac.pop('DebugSymbolsPath')
        manifest_path.write_bytes(plistlib.dumps(manifest))
        self.assertIn('Missing dSYM declaration', self.verify().stderr)

        mac['DebugSymbolsPath'] = symbol_path
        manifest_path.write_bytes(plistlib.dumps(manifest))
        self.command('xcrun', """if [ "$1" = dwarfdump ]; then
case "$*" in
*macos-*.dSYM*) printf 'UUID: 22222222-2222-2222-2222-222222222222 (arm64) fixture\n';;
*) printf 'UUID: 11111111-1111-1111-1111-111111111111 (arm64) fixture\n';;
esac
fi""")
        self.assertIn('dSYM UUID mismatch', self.verify().stderr)

    def use_modular_headers(self) -> None:
        for framework in self.root.glob('*/WebRTC.framework'):
            headers = framework / 'Headers'
            for header in headers.glob('*.h'):
                if header.name != 'WebRTC.h':
                    header.unlink()
            (headers / 'RideComRTC.h').write_text('// C adapter fixture\n')

    def test_modular_framework_requires_its_factory_and_rejects_camera_references(self) -> None:
        self.use_modular_headers()
        self.assertIn('Missing modular factory', self.verify('modular').stderr)

        export_line = "printf '0000000000000010 T _RideComRTCFactoryCreate\\n'"
        self.command('nm', export_line)
        result = self.verify('modular')
        self.assertEqual(result.returncode, 0, result.stderr)

        self.command('nm', export_line + '\nprintf "                 U _OBJC_CLASS_\\$_AVCaptureSession\\n"')
        result = self.verify('modular')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Camera API present in modular SDK', result.stderr)

    def test_missing_manifest_is_rejected(self) -> None:
        self.manifest.unlink()
        result = self.verify()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('privacy', result.stderr.lower())

    def test_known_nested_misplacement_is_rejected_by_verification(self) -> None:
        self.legacy.parent.mkdir(parents=True)
        self.manifest.rename(self.legacy)
        result = self.verify()
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.legacy.exists(), 'Verification must not repair its input')

    def test_broken_plist_is_rejected(self) -> None:
        self.manifest.write_bytes(b'not a property list')
        result = self.verify()
        self.assertNotEqual(result.returncode, 0)

    def test_external_resources_symlink_is_rejected(self) -> None:
        outside = self.base / 'outside'
        outside.mkdir()
        (outside / 'PrivacyInfo.xcprivacy').write_bytes(PRIVACY)
        (self.mac / 'Resources').unlink()
        (self.mac / 'Resources').symlink_to(outside)
        result = self.verify()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((outside / 'PrivacyInfo.xcprivacy').read_bytes(), PRIVACY)

    def test_cyclic_resources_symlink_is_rejected(self) -> None:
        (self.mac / 'Resources').unlink()
        (self.mac / 'Resources').symlink_to('Resources')
        result = self.verify()
        self.assertNotEqual(result.returncode, 0)

    def archive(self) -> Path:
        archive = self.base / 'candidate.zip'
        with zipfile.ZipFile(archive, 'w') as output:
            for path in self.root.rglob('*'):
                name = str(path.relative_to(self.base))
                if path.is_symlink():
                    info = zipfile.ZipInfo(name)
                    info.create_system = 3
                    info.external_attr = (stat.S_IFLNK | 0o777) << 16
                    output.writestr(info, os.readlink(path))
                else:
                    output.write(path, name)
        return archive

    def test_failed_privacy_import_preserves_installed_zip_and_metadata(self) -> None:
        self.manifest.unlink()
        archive = self.archive()
        destination = self.base / 'installed'
        destination.mkdir()
        previous = destination / 'WebRTC.xcframework.zip'
        metadata = destination / 'WebRTC.xcframework.metadata'
        previous.write_bytes(b'previous archive')
        metadata.write_bytes(b'previous metadata')
        result = subprocess.run([str(SCRIPTS / 'import-webrtc-xcframework.sh')],
            env=dict(self.env, WEBRTC_XCFRAMEWORK_ZIP=str(archive),
                     WEBRTC_ARTIFACT_DIR=str(destination)), capture_output=True, text=True, check=False)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(previous.read_bytes(), b'previous archive')
        self.assertEqual(metadata.read_bytes(), b'previous metadata')

    def test_inspection_reuses_gn_and_preserves_the_release_zip(self) -> None:
        scripts = self.base / 'scripts/BuildWebRTC'
        scripts.mkdir(parents=True)
        for name in ('build-webrtc-xcframework.sh', 'webrtc-build-root.sh'):
            shutil.copy2(SCRIPTS / name, scripts)
        (scripts / 'assemble_webrtc_modular_xcframework.py').write_text(
            'import os, pathlib, shutil, sys\n'
            'source, output, destination = map(pathlib.Path, sys.argv[1:])\n'
            'assert source.name == "src" and output == source / "out"\n'
            'shutil.copytree(os.environ["FIXTURE_XCFRAMEWORK"], destination, symlinks=True)\n'
        )
        build = self.base / 'build'
        output = build / 'src/out'
        output.mkdir(parents=True)
        release = output / 'WebRTC-fixture.xcframework.zip'
        record = release.with_suffix('.provenance.json')
        release.write_bytes(b'last release archive')
        record.write_bytes(b'last release record')
        for name in ('fetch', 'gclient', 'gn'):
            self.command(name, 'exit 99')
        environment = dict(self.env, WEBRTC_BUILD_ROOT=str(build), DEPOT_TOOLS_DIR=str(self.commands),
                           WEBRTC_BRANCH='fixture', ASSEMBLE_ONLY='true', FIXTURE_XCFRAMEWORK=str(self.root))
        result = subprocess.run([str(scripts / 'build-webrtc-xcframework.sh')],
                                env=environment, capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(release.read_bytes(), b'last release archive')
        self.assertEqual(record.read_bytes(), b'last release record')
        inspection = output / 'WebRTC-fixture.inspection.xcframework.zip'
        self.assertTrue(inspection.is_file())
        self.assertFalse(inspection.with_suffix('.provenance.json').exists())
        selected = subprocess.check_output(
            ['bash', '-c', 'source "$1"; find_webrtc_candidate "$2"', '_',
             str(scripts / 'webrtc-build-root.sh'), str(output)], env=environment, text=True)
        self.assertEqual(selected.strip(), str(release))

    def normalize(self) -> subprocess.CompletedProcess[str]:
        return subprocess.run(['python3', str(SCRIPTS / 'webrtc_privacy.py'), str(self.root),
                               '--repair-known-macos-location'],
                              env=self.env, capture_output=True, text=True, check=False)

    def snapshot(self) -> dict[str, tuple[str, str | bytes]]:
        return {str(p.relative_to(self.root)): ('link', os.readlink(p)) if p.is_symlink()
                else ('file', p.read_bytes()) for p in self.root.rglob('*')
                if p.is_symlink() or p.is_file()}

    def test_relocation_preserves_every_payload_and_is_idempotent(self) -> None:
        signature = self.root / 'ios-x86_64_arm64-simulator/WebRTC.framework/_CodeSignature/CodeResources'
        signature.parent.mkdir()
        signature.write_bytes(b'unchanged iOS resource signature')
        self.legacy.parent.mkdir(parents=True)
        self.manifest.rename(self.legacy)
        expected = self.snapshot()
        expected[str(self.manifest.relative_to(self.root))] = expected.pop(str(self.legacy.relative_to(self.root)))
        result = self.normalize()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.snapshot(), expected)
        self.assertEqual((self.mac / 'Resources/PrivacyInfo.xcprivacy').read_bytes(), PRIVACY)
        result = self.normalize()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.snapshot(), expected)

    def test_normalization_preflights_all_slices_before_moving_any_file(self) -> None:
        self.legacy.parent.mkdir(parents=True)
        self.manifest.rename(self.legacy)
        metadata = self.root / 'Info.plist'
        document = plistlib.loads(metadata.read_bytes())
        document['AvailableLibraries'].reverse()  # Mac is checked before the invalid iOS slice.
        metadata.write_bytes(plistlib.dumps(document))
        (self.root / 'ios-arm64/WebRTC.framework/PrivacyInfo.xcprivacy').unlink()
        before = self.snapshot()
        result = self.normalize()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.snapshot(), before)

    def test_duplicate_and_sealed_mac_resources_are_not_automatically_rewritten(self) -> None:
        self.legacy.parent.mkdir(parents=True)
        self.legacy.write_bytes(PRIVACY)
        before = self.snapshot()
        self.assertNotEqual(self.normalize().returncode, 0)
        self.assertEqual(self.snapshot(), before)
        self.manifest.unlink()
        seal = self.mac / 'Versions/A/_CodeSignature/CodeResources'
        seal.parent.mkdir()
        seal.write_bytes(b'existing sealed resources')
        before = self.snapshot()
        self.assertNotEqual(self.normalize().returncode, 0)
        self.assertEqual(self.snapshot(), before)

    def test_plist_root_and_known_field_types_are_checked(self) -> None:
        for document in [[], {'NSPrivacyTracking': 'false'}, {'NSPrivacyAccessedAPITypes': 'none'}]:
            with self.subTest(document=document):
                self.manifest.write_bytes(plistlib.dumps(document))
                self.assertNotEqual(self.verify().returncode, 0)

    def test_external_xcframework_metadata_symlink_is_rejected(self) -> None:
        metadata = self.root / 'Info.plist'
        outside = self.base / 'outside.plist'
        metadata.rename(outside)
        metadata.symlink_to(outside)
        result = self.verify()
        self.assertNotEqual(result.returncode, 0)

    def test_valid_archive_without_provenance_is_not_installed(self) -> None:
        self.use_modular_headers()
        self.command('nm', "printf '0000000000000010 T _RideComRTCFactoryCreate\\n'")
        archive = self.archive()
        destination = self.base / 'installed'
        result = subprocess.run([str(SCRIPTS / 'import-webrtc-xcframework.sh')],
            env=dict(self.env, WEBRTC_XCFRAMEWORK_ZIP=str(archive),
                     WEBRTC_ARTIFACT_DIR=str(destination)), capture_output=True, text=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Missing WebRTC build provenance', result.stderr)
        self.assertFalse(destination.exists())

    def test_import_rejects_an_objective_c_sdk(self) -> None:
        archive = self.archive()
        destination = self.base / 'installed'
        result = subprocess.run([str(SCRIPTS / 'import-webrtc-xcframework.sh')],
            env=dict(self.env, WEBRTC_XCFRAMEWORK_ZIP=str(archive),
                     WEBRTC_ARTIFACT_DIR=str(destination)), capture_output=True, text=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Missing modular factory', result.stderr)
        self.assertFalse(destination.exists())


if __name__ == '__main__':
    unittest.main()
