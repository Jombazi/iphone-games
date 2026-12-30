#!/usr/bin/env python3
"""Generate the small simulator-only Xcode project used by Notts UI tests."""
import json
import plistlib
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[2]
out = Path(sys.argv[1]).resolve()
out.mkdir(parents=True, exist_ok=True)
objects = {}

def obj(isa, **data):
    key = f'{len(objects)+1:024X}'
    objects[key] = {'isa': isa, **data}
    return key

def file(path, kind='sourcecode.swift'):
    return obj('PBXFileReference', name=Path(path).name, path=str(path), sourceTree='<absolute>', lastKnownFileType=kind)

def config(**settings):
    return obj('XCConfigurationList', buildConfigurations=[obj('XCBuildConfiguration', name='Debug', buildSettings=settings)], defaultConfigurationName='Debug')

def source_phase(refs):
    return obj('PBXSourcesBuildPhase', buildActionMask='2147483647', runOnlyForDeploymentPostprocessing='0', files=[obj('PBXBuildFile', fileRef=r) for r in refs])

manifest = json.loads((root/'apps/notts/app.json').read_text())
plist = out/'Info.plist'
plist.write_bytes(plistlib.dumps({
    'CFBundleIdentifier':'$(PRODUCT_BUNDLE_IDENTIFIER)', 'CFBundleExecutable':'$(EXECUTABLE_NAME)',
    'CFBundleName':'$(PRODUCT_NAME)', 'CFBundlePackageType':'APPL', 'CFBundleShortVersionString':'1.0',
    'CFBundleVersion':'1', 'UILaunchScreen':{}, 'NSSupportsLiveActivities':True, 'CFBundleURLTypes':[{'CFBundleURLName':manifest['bundle_id'], 'CFBundleURLSchemes':manifest['url_schemes']}], 'UIUserInterfaceStyle':manifest['interface_style'], 'NSCameraUsageDescription':manifest['camera_usage'], 'NSMicrophoneUsageDescription':manifest['microphone_usage'], 'NSSpeechRecognitionUsageDescription':manifest['speech_usage']
}))
names = ['App','Shared','Vault','Live','NoteNaming','Markdown','RichText','Editor','Panels','Theme','EditorStyle','Settings','Attachment']
if manifest.get('watch_test'):
    names[:0] = ['WatchPins', 'WatchPhone', 'WatchSpeech']
app_refs = [file(root/'apps/notts'/f'{name}.swift') for name in names]
app_refs.insert(0, file(root/'.github/ci/TestServer.swift'))
test_ref = file(root/'.github/ci/NottsUITests.swift')
attachment_test = file(root/'apps/notts/AttachmentTests.swift')
app_product = obj('PBXFileReference', path='Notts.app', sourceTree='BUILT_PRODUCTS_DIR', explicitFileType='wrapper.application')
test_product = obj('PBXFileReference', path='NottsUITests.xctest', sourceTree='BUILT_PRODUCTS_DIR', explicitFileType='wrapper.cfbundle')
products = obj('PBXGroup', children=[app_product,test_product], name='Products', sourceTree='<group>')
main = obj('PBXGroup', children=app_refs+[test_ref,attachment_test,products], sourceTree='<group>')
base = dict(SWIFT_VERSION='5.0', SDKROOT='iphoneos', IPHONEOS_DEPLOYMENT_TARGET=manifest['min_ios'], CODE_SIGNING_ALLOWED='NO', TARGETED_DEVICE_FAMILY='1')
app = obj('PBXNativeTarget', name='Notts', productName='Notts', productType='com.apple.product-type.application', productReference=app_product,
          buildPhases=[source_phase(app_refs)], buildRules=[], dependencies=[],
          buildConfigurationList=config(**base, PRODUCT_BUNDLE_IDENTIFIER=manifest['bundle_id'], PRODUCT_NAME='Notts', INFOPLIST_FILE=str(plist), SWIFT_ACTIVE_COMPILATION_CONDITIONS='NOTTS_TESTS NOTTS_WATCH_TEST' if manifest.get('watch_test') else 'NOTTS_TESTS'))
project = obj('PBXProject', mainGroup=main, productRefGroup=products, buildConfigurationList=config(**base), compatibilityVersion='Xcode 14.0', developmentRegion='en', knownRegions=['en','Base'], projectDirPath='', projectRoot='')
proxy = obj('PBXContainerItemProxy', containerPortal=project, proxyType='1', remoteGlobalIDString=app, remoteInfo='Notts')
test = obj('PBXNativeTarget', name='NottsUITests', productName='NottsUITests', productType='com.apple.product-type.bundle.ui-testing', productReference=test_product,
           buildPhases=[source_phase([test_ref,attachment_test,app_refs[-1]])], buildRules=[], dependencies=[obj('PBXTargetDependency', target=app, targetProxy=proxy)],
           buildConfigurationList=config(**base, PRODUCT_BUNDLE_IDENTIFIER=manifest['bundle_id']+'.UITests', PRODUCT_NAME='NottsUITests', GENERATE_INFOPLIST_FILE='YES', TEST_TARGET_NAME='Notts'))
objects[project]['targets']=[app,test]
objects[project]['attributes']={'TargetAttributes':{test:{'TestTargetID':app}}}
bundle = out/'Notts.xcodeproj'
schemes = bundle/'xcshareddata/xcschemes'
schemes.mkdir(parents=True, exist_ok=True)
def openstep(value):
    if isinstance(value, dict):
        return '{\n'+''.join(f'{openstep(k)} = {openstep(v)};\n' for k,v in value.items())+'}'
    if isinstance(value, list):
        return '('+''.join(openstep(x)+', ' for x in value)+')'
    return json.dumps(value, ensure_ascii=False)
(bundle/'project.pbxproj').write_text('// !$*UTF8*$!\n'+openstep({'archiveVersion':'1','objectVersion':'56','classes':{},'objects':objects,'rootObject':project}))
def ref(key,name,product):
    return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{key}" BuildableName="{product}" BlueprintName="{name}" ReferencedContainer="container:Notts.xcodeproj"/>'
a = ref(app,'Notts','Notts.app'); t=ref(test,'NottsUITests','NottsUITests.xctest')
(schemes/'Notts.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES">{a}</BuildActionEntry><BuildActionEntry buildForTesting="YES">{t}</BuildActionEntry></BuildActionEntries></BuildAction><TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO">{t}</TestableReference></Testables><MacroExpansion>{a}</MacroExpansion></TestAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB"><BuildableProductRunnable runnableDebuggingMode="0">{a}</BuildableProductRunnable></LaunchAction></Scheme>''')
print(bundle)
