#!/usr/bin/env python3
"""Check the unsigned device package, not the simulator product."""
import json
import plistlib
import struct
import sys
from pathlib import Path, PurePosixPath
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
from build_number import build_number


def require(condition, message):
    if not condition:
        raise SystemExit(message)


manifest = json.loads((Path(__file__).resolve().parents[2] / 'apps/notts/app.json').read_text())
version, build = manifest['version'], build_number(manifest['version'])
with ZipFile(sys.argv[1]) as ipa:
    require(ipa.testzip() is None, 'Corrupt IPA')
    files = set(ipa.namelist())
    phone = 'Payload/notts.app'
    watches = sorted(p for p in files if p.startswith(f'{phone}/Watch/') and p.count('/') == 4 and p.endswith('.app/Info.plist'))
    require(len(watches) == 1, 'Expected one embedded watchOS companion')
    watch = str(PurePosixPath(watches[0]).parent)
    widgets = sorted(p for p in files if p.startswith(f'{watch}/PlugIns/') and p.count('/') == 6 and p.endswith('.appex/Info.plist'))
    require(len(widgets) == 1, 'Expected one watchOS WidgetKit extension')
    widget = str(PurePosixPath(widgets[0]).parent)

    def info(bundle):
        return plistlib.loads(ipa.read(f'{bundle}/Info.plist'))

    phone_info, watch_info, widget_info = map(info, (phone, watch, widget))
    bid = manifest['bundle_id']
    for bundle, props, identifier, platform in (
        (phone, phone_info, bid, 'iPhoneOS'),
        (watch, watch_info, bid + '.watchkitapp', 'WatchOS'),
        (widget, widget_info, bid + '.watchkitapp.widget', 'WatchOS'),
    ):
        require(props['CFBundleIdentifier'] == identifier, f'Wrong bundle ID: {bundle}')
        require(props['CFBundleSupportedPlatforms'] == [platform], f'Wrong device platform: {bundle}')
        require(props['CFBundleVersion'] == build and props['CFBundleShortVersionString'] == version, f'Wrong version: {bundle}')
        binary = ipa.read(f'{bundle}/{props["CFBundleExecutable"]}')
        require(struct.unpack_from('>I', binary)[0] in (0xcafebabe, 0xcafebabf, 0xcffaedfe, 0xcefaedfe), f'Invalid device executable: {bundle}')
    require(not any('PushKey' in p or 'PushServer' in p for p in (phone_info, watch_info, widget_info)), 'The push key must not be in a public build')
    # Series 4 to 8 run arm64_32 (cputype 0x0200000c); without that slice the app can't install there.
    for bundle, props in ((watch, watch_info), (widget, widget_info)):
        binary = ipa.read(f'{bundle}/{props["CFBundleExecutable"]}')
        if struct.unpack_from('>I', binary)[0] == 0xcafebabe:
            kinds = {struct.unpack_from('>I', binary, 8 + 20 * i)[0] for i in range(struct.unpack_from('>I', binary, 4)[0])}
        else:
            kinds = {struct.unpack_from('<I', binary, 4)[0]}
        require(0x0200000c in kinds, f'No arm64_32 slice: {bundle} {[hex(k) for k in kinds]}')
        require('MinimumOSVersion' in props and props.get('UIDeviceFamily') == [4], f'Incomplete Watch plist: {bundle}')
    require(not any(p.endswith('.dylib') for p in files), 'Unexpected dylib in the package')
    require(watch_info.get('WKCompanionAppBundleIdentifier') == bid, 'Incorrect Watch companion link')
    require(widget_info.get('NSExtension', {}).get('NSExtensionPointIdentifier') == 'com.apple.widgetkit-extension', 'Missing WidgetKit registration')
    for props, expected in ((phone_info, 'notts'), (watch_info, 'nottswatch')):
        schemes = {scheme for entry in props.get('CFBundleURLTypes', []) for scheme in entry.get('CFBundleURLSchemes', [])}
        require(schemes == {expected}, f'Routing is not isolated for {props["CFBundleIdentifier"]}')
    require(f'{phone}/PlugIns/Widget.appex/Info.plist' in files and f'{phone}/PlugIns/Share.appex/Info.plist' in files,
            'Existing iPhone extensions are missing')
    require(f'{phone}/Assets.car' in files and f'{watch}/Assets.car' in files, 'Missing app icon assets')
    require(not any(p.endswith(('/embedded.mobileprovision', '/embedded.provisionprofile')) for p in files), 'Unexpected device provisioning in public IPA')
    print(f'Verified Notts {version} ({build}): iPhone app, Watch companion, WidgetKit extension, icons and matching bundle IDs')
