from pathlib import Path
import hashlib
import os
import plistlib

root = Path(__file__).resolve().parent.parent
source_root = Path(os.environ.get('RBOOK_SOURCE_ROOT', root)).resolve()
destination = root / '.build' / 'Regression' / 'RBookRegression.xcodeproj'
destination.mkdir(parents=True, exist_ok=True)
objects = {}


def add(key, isa, **values):
    identifier = hashlib.sha256(key.encode()).hexdigest()[:24].upper()
    objects[identifier] = {'isa': isa, **values}
    return identifier


def files(name, paths, resource=False):
    refs = []
    builds = []
    for path in paths:
        kind = 'sourcecode.swift'
        if resource:
            kind = {'xcassets': 'folder.assetcatalog', 'xcstrings': 'text.json.xcstrings'}.get(path.suffix[1:], 'folder')
        ref = add(f'{name}:{path}', 'PBXFileReference', lastKnownFileType=kind, path=str(path), sourceTree='<absolute>')
        refs.append(ref)
        builds.append(add(f'build:{name}:{path}', 'PBXBuildFile', fileRef=ref))
    return refs, builds


def phase(name, kind, builds):
    return add(name, kind, buildActionMask='2147483647', files=builds, runOnlyForDeploymentPostprocessing='0')


def configs(name, settings):
    config = add(f'config:{name}', 'XCBuildConfiguration', name='Debug', buildSettings=settings)
    return add(f'configs:{name}', 'XCConfigurationList', buildConfigurations=[config], defaultConfigurationIsVisible='0', defaultConfigurationName='Debug')


common = {
    'SDKROOT': 'iphoneos',
    'IPHONEOS_DEPLOYMENT_TARGET': '26.0',
    'TARGETED_DEVICE_FAMILY': '2',
    'SWIFT_VERSION': '5.0',
    'SWIFT_DEFAULT_ACTOR_ISOLATION': 'MainActor',
    'SWIFT_APPROACHABLE_CONCURRENCY': 'YES',
    'SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY': 'YES',
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS': 'DEBUG',
    'SWIFT_OPTIMIZATION_LEVEL': '-Onone',
    'ENABLE_TESTABILITY': 'YES',
    'CODE_SIGNING_ALLOWED': 'NO',
    'ONLY_ACTIVE_ARCH': 'YES',
    'ALWAYS_SEARCH_USER_PATHS': 'NO',
    'GENERATE_INFOPLIST_FILE': 'YES',
    'LD_RUNPATH_SEARCH_PATHS': ['$(inherited)', '@executable_path/Frameworks', '@loader_path/Frameworks'],
}
source_refs, source_builds = files('app', sorted((source_root / 'RBook').rglob('*.swift')))
resource_refs, resource_builds = files('resources', [source_root / 'RBook' / 'Localizable.xcstrings', source_root / 'RBook' / 'InfoPlist.xcstrings', source_root / 'RBook' / 'Settings.bundle', source_root / 'RBook' / 'Assets.xcassets'], resource=True)
app_product = add('app-product', 'PBXFileReference', explicitFileType='wrapper.application', path='RBook.app', sourceTree='BUILT_PRODUCTS_DIR')
app = add('app-target', 'PBXNativeTarget', name='RBook', productName='RBook', productReference=app_product, productType='com.apple.product-type.application', buildConfigurationList=configs('app', {**common, 'PRODUCT_NAME': 'RBook', 'PRODUCT_BUNDLE_IDENTIFIER': 'com.renothingg.RBook.regression', 'INFOPLIST_FILE': str(source_root / 'Config' / 'Info.plist'), 'INFOPLIST_KEY_UILaunchScreen_Generation': 'YES', 'INFOPLIST_KEY_UIApplicationSceneManifest_Generation': 'YES', 'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad': 'UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight'}), buildPhases=[phase('app-sources', 'PBXSourcesBuildPhase', source_builds), phase('app-frameworks', 'PBXFrameworksBuildPhase', []), phase('app-resources', 'PBXResourcesBuildPhase', resource_builds)], buildRules=[], dependencies=[])
targets = [app]
products = [app_product]
test_refs = []
for name, folder, product_type in [('RBookTests', 'Tests', 'unit-test'), ('RBookUITests', 'UITests', 'ui-testing')]:
    refs, builds = files(name, sorted((source_root / folder).glob('*.swift')))
    test_refs += refs
    product = add(f'{name}-product', 'PBXFileReference', explicitFileType='wrapper.cfbundle', path=f'{name}.xctest', sourceTree='BUILT_PRODUCTS_DIR')
    products.append(product)
    settings = {**common, 'PRODUCT_NAME': name, 'PRODUCT_BUNDLE_IDENTIFIER': f'com.renothingg.{name}.regression', 'TEST_TARGET_NAME': 'RBook'}
    if product_type == 'unit-test':
        settings.update({'TEST_HOST': '$(BUILT_PRODUCTS_DIR)/RBook.app/RBook', 'BUNDLE_LOADER': '$(TEST_HOST)'})
    proxy = add(f'{name}-proxy', 'PBXContainerItemProxy', containerPortal=hashlib.sha256(b'project').hexdigest()[:24].upper(), proxyType='1', remoteGlobalIDString=app, remoteInfo='RBook')
    dependency = add(f'{name}-dependency', 'PBXTargetDependency', target=app, targetProxy=proxy)
    target = add(f'{name}-target', 'PBXNativeTarget', name=name, productName=name, productReference=product, productType=f'com.apple.product-type.bundle.{product_type}', buildConfigurationList=configs(name, settings), buildPhases=[phase(f'{name}-sources', 'PBXSourcesBuildPhase', builds), phase(f'{name}-frameworks', 'PBXFrameworksBuildPhase', [])], buildRules=[], dependencies=[dependency])
    targets.append(target)
product_group = add('products', 'PBXGroup', name='Products', sourceTree='<group>', children=products)
main_group = add('main-group', 'PBXGroup', sourceTree='<group>', children=source_refs + resource_refs + test_refs + [product_group])
project = add('project', 'PBXProject', attributes={'LastUpgradeCheck': '2700', 'TargetAttributes': {target: {'TestTargetID': app} for target in targets[1:]}}, buildConfigurationList=configs('project', {}), compatibilityVersion='Xcode 14.0', developmentRegion='en', hasScannedForEncodings='0', knownRegions=['en', 'ru', 'Base'], mainGroup=main_group, productRefGroup=product_group, projectDirPath='', projectRoot='', targets=targets)
with (destination / 'project.pbxproj').open('wb') as output:
    plistlib.dump({'archiveVersion': '1', 'classes': {}, 'objectVersion': '56', 'objects': objects, 'rootObject': project}, output)
scheme_dir = destination / 'xcshareddata' / 'xcschemes'
scheme_dir.mkdir(parents=True, exist_ok=True)


def reference(identifier, name, product):
    return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{identifier}" BuildableName="{product}" BlueprintName="{name}" ReferencedContainer="container:RBookRegression.xcodeproj"/>'


app_reference = reference(app, 'RBook', 'RBook.app')
testables = ''.join(f'<TestableReference skipped="NO" parallelizable="NO">{reference(identifier, name, name + ".xctest")}</TestableReference>' for identifier, name in zip(targets[1:], ['RBookTests', 'RBookUITests']))
scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">{app_reference}</BuildActionEntry></BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables>{testables}</Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{app_reference}</BuildableProductRunnable></LaunchAction>
</Scheme>
'''
(scheme_dir / 'RBookRegression.xcscheme').write_text(scheme)
print(destination)
