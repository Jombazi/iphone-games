#!/usr/bin/env python3
"""Generate the opt-in Notts Watch companion project for device or simulator."""
import json
import plistlib
import shutil
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
out = Path(sys.argv[1]).resolve()
out.mkdir(parents=True, exist_ok=True)
config = json.loads((root / 'apps/notts/app.json').read_text())
objects = {}

def obj(isa, **data):
    key = f'{len(objects) + 1:024X}'
    objects[key] = {'isa': isa, **data}
    return key

def ref(path, kind):
    return obj('PBXFileReference', path=str(path), sourceTree='<absolute>', lastKnownFileType=kind)

def settings(**values):
    conf = obj('XCBuildConfiguration', name='Debug', buildSettings=values)
    return obj('XCConfigurationList', buildConfigurations=[conf], defaultConfigurationName='Debug')

def phase(isa, refs, **extra):
    return obj(isa, buildActionMask='2147483647', runOnlyForDeploymentPostprocessing='0',
               files=[obj('PBXBuildFile', fileRef=r) for r in refs], **extra)

assets = out / 'Assets.xcassets'
icon = assets / 'AppIcon.appiconset'
icon.mkdir(parents=True, exist_ok=True)
shutil.copyfile(root / 'apps/notts/Assets.xcassets/AppIcon.appiconset/Icon.png', icon / 'Icon.png')
(assets / 'Contents.json').write_text(json.dumps({'info': {'author': 'xcode', 'version': 1}}))
(icon / 'Contents.json').write_text(json.dumps({'images': [{'filename': 'Icon.png', 'idiom': 'universal', 'platform': 'watchos', 'size': '1024x1024'}], 'info': {'author': 'xcode', 'version': 1}}))
base = root / 'apps/notts'
pins = ref(base / 'WatchPins.swift', 'sourcecode.swift')
store = ref(base / 'Watch/SharedStore.swift', 'sourcecode.swift')
app_source = ref(base / 'Watch/App.swift', 'sourcecode.swift')
recorder = ref(base / 'Watch/Recorder.swift', 'sourcecode.swift')
widget_source = ref(base / 'Watch/Complications.swift', 'sourcecode.swift')
asset_ref = ref(assets, 'folder.assetcatalog')
app_product = obj('PBXFileReference', path='NottsWatch.app', sourceTree='BUILT_PRODUCTS_DIR', explicitFileType='wrapper.application')
widget_product = obj('PBXFileReference', path='NottsWatchWidget.appex', sourceTree='BUILT_PRODUCTS_DIR', explicitFileType='wrapper.app-extension')
products = obj('PBXGroup', children=[app_product, widget_product], name='Products', sourceTree='<group>')
main = obj('PBXGroup', children=[pins, store, app_source, recorder, widget_source, asset_ref, products], sourceTree='<group>')
common = dict(SWIFT_VERSION='5.0', SDKROOT='watchos', WATCHOS_DEPLOYMENT_TARGET='10.0', TARGETED_DEVICE_FAMILY='4', CODE_SIGNING_ALLOWED='NO', GENERATE_INFOPLIST_FILE='YES', MARKETING_VERSION=config['version'], CURRENT_PROJECT_VERSION='15', SUPPORTED_PLATFORMS='watchos watchsimulator', SKIP_INSTALL='NO', ENABLE_DEBUG_DYLIB='NO', SWIFT_OPTIMIZATION_LEVEL='-O')
project = obj('PBXProject', mainGroup=main, productRefGroup=products, buildConfigurationList=settings(**common), compatibilityVersion='Xcode 14.0', developmentRegion='en', knownRegions=['en', 'Base'], projectDirPath='', projectRoot='')
widget = obj('PBXNativeTarget', name='NottsWatchWidget', productName='NottsWatchWidget', productType='com.apple.product-type.app-extension', productReference=widget_product, buildPhases=[phase('PBXSourcesBuildPhase', [pins, store, widget_source])], buildRules=[], dependencies=[], buildConfigurationList=settings(**common, PRODUCT_NAME='NottsWatchWidget', PRODUCT_BUNDLE_IDENTIFIER=config['bundle_id']+'.watchkitapp.widget', APPLICATION_EXTENSION_API_ONLY='YES', INFOPLIST_KEY_NSExtension_NSExtensionPointIdentifier='com.apple.widgetkit-extension'))
# Explicit plist avoids depending on Xcode's nested generated-plist build-setting syntax.
widget_plist = out / 'Widget-Info.plist'
widget_plist.write_bytes(plistlib.dumps({'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)', 'CFBundleExecutable': '$(EXECUTABLE_NAME)', 'CFBundleName': '$(PRODUCT_NAME)', 'CFBundleDisplayName': config['title'], 'CFBundleInfoDictionaryVersion': '6.0', 'CFBundlePackageType': 'XPC!', 'CFBundleShortVersionString': '$(MARKETING_VERSION)', 'CFBundleVersion': '$(CURRENT_PROJECT_VERSION)', 'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.widgetkit-extension'}}))
widget_settings = objects[objects[objects[widget]['buildConfigurationList']]['buildConfigurations'][0]]['buildSettings']
widget_settings.update(INFOPLIST_FILE=str(widget_plist), GENERATE_INFOPLIST_FILE='NO')
app_plist = out / 'Watch-Info.plist'
app_plist.write_bytes(plistlib.dumps({'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)', 'CFBundleExecutable': '$(EXECUTABLE_NAME)', 'CFBundleName': '$(PRODUCT_NAME)', 'CFBundleDisplayName': config['title'], 'CFBundleInfoDictionaryVersion': '6.0', 'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': '$(MARKETING_VERSION)', 'CFBundleVersion': '$(CURRENT_PROJECT_VERSION)', 'WKApplication': True, 'NSMicrophoneUsageDescription': config['microphone_usage'], 'UIBackgroundModes': ['audio'], 'WKCompanionAppBundleIdentifier': config['bundle_id'], 'CFBundleURLTypes': [{'CFBundleURLName': config['bundle_id'] + '.watchkitapp', 'CFBundleURLSchemes': ['nottswatch']}]}))
proxy = obj('PBXContainerItemProxy', containerPortal=project, proxyType='1', remoteGlobalIDString=widget, remoteInfo='NottsWatchWidget')
dep = obj('PBXTargetDependency', target=widget, targetProxy=proxy)
embed = phase('PBXCopyFilesBuildPhase', [widget_product], dstPath='', dstSubfolderSpec='13', name='Embed App Extensions')
app = obj('PBXNativeTarget', name='NottsWatch', productName='NottsWatch', productType='com.apple.product-type.application', productReference=app_product, buildPhases=[phase('PBXSourcesBuildPhase', [pins, store, app_source, recorder]), phase('PBXResourcesBuildPhase', [asset_ref]), embed], buildRules=[], dependencies=[dep], buildConfigurationList=settings(**{**common, 'GENERATE_INFOPLIST_FILE': 'NO'}, PRODUCT_NAME='NottsWatch', PRODUCT_BUNDLE_IDENTIFIER=config['bundle_id']+'.watchkitapp', INFOPLIST_FILE=str(app_plist), ASSETCATALOG_COMPILER_APPICON_NAME='AppIcon'))
objects[project]['targets'] = [app, widget]

def openstep(value):
    if isinstance(value, dict):
        return '{\n' + ''.join(f'{openstep(k)} = {openstep(v)};\n' for k, v in value.items()) + '}'
    if isinstance(value, list):
        return '(' + ''.join(openstep(x) + ', ' for x in value) + ')'
    return json.dumps(value, ensure_ascii=False)

bundle = out / 'NottsWatch.xcodeproj'
schemes = bundle / 'xcshareddata/xcschemes'
schemes.mkdir(parents=True, exist_ok=True)
(bundle / 'project.pbxproj').write_text('// !$*UTF8*$!\n' + openstep({'archiveVersion': '1', 'objectVersion': '56', 'classes': {}, 'objects': objects, 'rootObject': project}))
(schemes / 'NottsWatch.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForArchiving="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app}" BuildableName="NottsWatch.app" BlueprintName="NottsWatch" ReferencedContainer="container:NottsWatch.xcodeproj"/></BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Debug"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app}" BuildableName="NottsWatch.app" BlueprintName="NottsWatch" ReferencedContainer="container:NottsWatch.xcodeproj"/></BuildableProductRunnable></LaunchAction></Scheme>''')
print(bundle)
