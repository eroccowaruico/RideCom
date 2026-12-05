#!/usr/bin/env python3
"""Read scheme configuration and product paths from Xcode without overriding them."""
from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from collections.abc import Mapping
from contextlib import ExitStack
from pathlib import Path
from typing import TYPE_CHECKING
from uuid import uuid4

if TYPE_CHECKING:
    from scripts.validate import Runner


def xcode_test_result(log: Path, build_dir: Path) -> Path:
    """Resolve the result that this invocation wrote to its native test logs."""
    results = re.findall(r'^Test session results, code coverage, and logs:\n[ \t]+([^\n]+\.xcresult)[ \t]*$',
                         log.read_text(errors='replace'), re.MULTILINE)
    if len(results) != 1:
        raise ValueError('Xcode did not report one test result bundle')
    path = Path(results[0])
    if not path.is_absolute() or path.is_symlink() or not path.is_dir():
        raise ValueError('The reported Xcode result bundle is outside the standard test logs or missing')
    # A generated xctestrun can use a different project folder under the same
    # DerivedData root than the original build used.
    result = path.resolve()
    derived_data = build_dir.parent.parent.parent.resolve()
    if not result.is_relative_to(derived_data):
        raise ValueError('The reported Xcode result bundle is outside the standard test logs or missing')
    relative = result.relative_to(derived_data)
    if len(relative.parts) != 4 or relative.parts[1:3] != ('Logs', 'Test'):
        raise ValueError('The reported Xcode result bundle is outside the standard test logs or missing')
    return result


def scheme_configuration(root: Path | str, scheme: str, action: str = 'TestAction') -> str:
    path = Path(root) / 'RideIntercom.xcodeproj/xcshareddata/xcschemes' / (scheme + '.xcscheme')
    try:
        node = ET.parse(path).getroot().find(action)
    except (OSError, ET.ParseError):
        raise ValueError('The shared Xcode scheme is missing or unreadable') from None
    configuration = node.get('buildConfiguration') if node is not None else None
    if not configuration:
        raise ValueError('The shared scheme must specify its action configuration')
    return configuration


def scheme_primary_app(root: Path | str, scheme: str) -> tuple[str | None, str]:
    """Resolve the scheme's runnable App, rather than assuming a platform target."""
    path = Path(root) / 'RideIntercom.xcodeproj/xcshareddata/xcschemes' / (scheme + '.xcscheme')
    try:
        references = ET.parse(path).getroot().findall('LaunchAction/BuildableProductRunnable/BuildableReference')
        if len(references) != 1:
            raise ValueError('The shared scheme must identify one runnable App')
        reference = references[0]
        # Xcode drops BlueprintName from a runnable it rewrites; the product name still
        # identifies the App, so the target name is optional.
        target, product = reference.get('BlueprintName'), reference.get('BuildableName')
        if not product or Path(product).name != product or Path(product).suffix != '.app':
            raise ValueError('The shared scheme must identify an App product')
        return target, product
    except (OSError, ET.ParseError):
        raise ValueError('The shared Xcode scheme is missing or unreadable') from None


def xcode_build_settings(root: Path | str, scheme: str, destination: str, configuration: str) -> dict[str, str]:
    app_target, app_product = scheme_primary_app(root, scheme)
    command = ['xcodebuild', '-project', 'RideIntercom.xcodeproj', '-scheme', scheme,
               '-destination', destination, '-configuration', configuration, '-showBuildSettings', '-json']
    # Build settings can contain development credentials. Never print or persist
    # the complete response, including Xcode's stderr on a failed query.
    result = subprocess.run(command, cwd=root, capture_output=True, text=True, timeout=120, check=False)
    if result.returncode:
        raise ValueError('Xcode could not resolve the scheme build settings')
    try:
        targets = [row['buildSettings'] for row in json.loads(result.stdout)
                   if (row.get('target') == app_target if app_target
                       else row.get('buildSettings', {}).get('FULL_PRODUCT_NAME') == app_product)]
        if len(targets) != 1:
            raise ValueError('Expected one App target')
        values = targets[0]
        settings = {key: values[key] for key in ('BUILD_DIR', 'TARGET_BUILD_DIR', 'FULL_PRODUCT_NAME',
                    'CONFIGURATION', 'PLATFORM_NAME', 'RIDEINTERCOM_STORAGE_NAMESPACE')}
        if not all(isinstance(value, str) for value in settings.values()):
            raise ValueError('Expected string build settings')
        if settings['CONFIGURATION'] != configuration:
            raise ValueError('Unexpected configuration')
        destination_platform = dict(part.split('=', 1) for part in destination.split(',') if '=' in part).get('platform')
        platform = {'iOS Simulator': 'iphonesimulator', 'iOS': 'iphoneos', 'macOS': 'macosx',
                    'watchOS Simulator': 'watchsimulator'}.get(destination_platform or '')
        if settings['PLATFORM_NAME'] != platform:
            raise ValueError('Unexpected platform')
        for key in ('BUILD_DIR', 'TARGET_BUILD_DIR'):
            path = Path(settings[key])
            if not path.is_absolute():
                raise ValueError('Expected an absolute build path')
            settings[key] = str(path.resolve())
        if not Path(settings['TARGET_BUILD_DIR']).is_relative_to(Path(settings['BUILD_DIR'])):
            raise ValueError('App products must be inside the build products directory')
        if settings['FULL_PRODUCT_NAME'] != app_product:
            raise ValueError('Unexpected App product')
    except (ValueError, KeyError, TypeError, AttributeError):
        raise ValueError('Xcode returned incomplete or inconsistent App build settings') from None
    return settings


def scheme_test_plan(root: Path | str, scheme: str) -> str | None:
    scheme_path = Path(root) / 'RideIntercom.xcodeproj/xcshareddata/xcschemes' / (scheme + '.xcscheme')
    action = ET.parse(scheme_path).getroot().find('TestAction')
    plans = action.findall('TestPlans/TestPlanReference') if action is not None else []
    selected_plan = next((plan for plan in plans if plan.get('default') == 'YES'), plans[0] if plans else None)
    return Path(selected_plan.get('reference', '')).stem if selected_plan is not None else None


def select_test_run(settings: dict[str, str], scheme: str) -> Path | None:
    plan_name = scheme_test_plan(Path(__file__).resolve().parents[1], scheme)
    products = Path(settings['BUILD_DIR'])
    expected_app = (Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME']).resolve()
    candidates = sorted(products.glob(scheme + '_*.xctestrun'), key=lambda p: p.stat().st_mtime, reverse=True)
    for path in candidates:
        try:
            data = plistlib.loads(path.read_bytes())
            if plan_name and data.get('TestPlan', {}).get('Name') != plan_name:
                continue
            targets = [target for config in data['TestConfigurations'] for target in config['TestTargets']]
            hosts = [target.get('UITargetAppPath', target.get('TestHostPath', '')) for target in targets]
            if hosts and all(Path(host.replace('__TESTROOT__', str(products))).resolve() == expected_app
                             for host in hosts):
                return path
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            continue
    return None


def simulator_ui_test_plan(source: Path, prefix: str, environment: Mapping[str, str], stack: ExitStack) -> Path:
    """Write an owned xctestrun next to the source so Xcode path tokens still resolve."""
    data = plistlib.loads(source.read_bytes())
    targets = [target for config in data['TestConfigurations'] for target in config['TestTargets']
               if target['BlueprintName'] == 'RideIntercomUITests']
    if len(targets) != 1:
        raise ValueError('Expected one RideIntercom UI test target in the selected test plan')
    targets[0].setdefault('EnvironmentVariables', {}).update(environment)
    plan = source.parent / (prefix + '-' + uuid4().hex + '.xctestrun')
    payload = plistlib.dumps(data)
    descriptor = os.open(plan, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    stack.callback(plan.unlink, missing_ok=True)
    with os.fdopen(descriptor, 'wb') as output:
        output.write(payload)
    return plan


def prepare_simulator_ui_test(runner: Runner, root: Path, device: str, prefix: str,
                              environment: Mapping[str, str], stack: ExitStack) -> tuple[Path, Path]:
    scheme = 'RideIntercom'
    destination = 'platform=iOS Simulator,id=' + device
    settings = xcode_build_settings(root, scheme, destination, scheme_configuration(root, scheme))
    namespace = settings['RIDEINTERCOM_STORAGE_NAMESPACE']
    if settings['PLATFORM_NAME'] != 'iphonesimulator' or not namespace.startswith('RideIntercom.Validation.'):
        raise RuntimeError('Expected an isolated Simulator test host')
    if not runner.run('build', ['xcodebuild', 'build-for-testing', '-project', 'RideIntercom.xcodeproj',
                                '-scheme', scheme, '-destination', destination], timeout=600):
        raise RuntimeError('build failed')
    source = select_test_run(settings, scheme)
    if source is None:
        raise RuntimeError('The shared scheme did not generate a test definition')
    plan = simulator_ui_test_plan(source, prefix, environment, stack)
    app = Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME']
    if not runner.check_test_host('host-preflight', plan, namespace, expected_product=app.name):
        raise RuntimeError('The generated host failed isolation checks')
    return plan, app


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scheme', default='RideIntercom')
    parser.add_argument('--destination', required=True)
    parser.add_argument('--action', default='LaunchAction')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    try:
        configuration = scheme_configuration(root, args.scheme, args.action)
        settings = xcode_build_settings(root, args.scheme, args.destination, configuration)
        app = Path(settings['TARGET_BUILD_DIR']) / settings['FULL_PRODUCT_NAME']
        print(configuration + '\t' + str(app))
    except (OSError, ValueError, ET.ParseError, subprocess.SubprocessError):
        print('Cannot resolve the Xcode scheme product path', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
