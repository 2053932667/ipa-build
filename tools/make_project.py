#!/usr/bin/env python3
"""生成 WirelessADB.xcodeproj（无需 XcodeGen / Xcode 即可产出的最小工程）"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROJ = "WirelessADB"
BUNDLE = "online.nohao.wirelessadb"

SOURCES = [
    ("App", "AppModel.swift"),
    ("App", "WirelessADBApp.swift"),
    ("Core", "AdbProtocol.swift"),
    ("Core", "AdbSocket.swift"),
    ("Core", "AdbConnection.swift"),
    ("Core", "Shell.swift"),
    ("Core", "SyncClient.swift"),
    ("Core", "RsaAuth.swift"),
    ("Core", "AdbClient.swift"),
    ("Core", "AdbPairing.swift"),
    ("Core", "AdbTlsCredentials.swift"),
    ("Core", "Tls13.swift"),
    ("Crypto", "Sha512.swift"),
    ("Crypto", "Ed25519.swift"),
    ("Crypto", "Spake2.swift"),
    ("Crypto", "Hash.swift"),
    ("Crypto", "AesGcm.swift"),
    ("Crypto", "X25519.swift"),
    ("Crypto", "RsaTls.swift"),
    ("Support", "Support.swift"),
    ("UI", "RootView.swift"),
]

GROUPS = ["App", "Core", "Crypto", "Support", "UI"]

_counter = [0]


def uid(tag):
    _counter[0] += 1
    raw = "%s%04d" % (tag, _counter[0])
    h = "".join("%02X" % ord(c) for c in raw)[:24]
    return h.ljust(24, "0")


product_id = uid("PR")
project_id = uid("PJ")
target_id = uid("TG")
main_group = uid("MG")
sources_group = uid("SG")
products_group = uid("PG")
sources_phase = uid("SP")
frameworks_phase = uid("FP")
resources_phase = uid("RP")
project_cfg_list = uid("CL")
target_cfg_list = uid("TL")
project_debug = uid("PD")
project_release = uid("PR")
target_debug = uid("TD")
target_release = uid("TR")
info_ref = uid("IF")

group_ids = {name: uid("GR") for name in GROUPS}
file_refs = {}
build_files = {}

group_children = {name: [] for name in GROUPS}

for group, filename in SOURCES:
    ref = uid("FR")
    build = uid("BF")
    file_refs[(group, filename)] = ref
    build_files[(group, filename)] = build
    group_children[group].append(ref)

sources_children = [group_ids[g] for g in GROUPS] + [info_ref]

lines = []
add = lines.append

add("// !$*UTF8*$!")
add("{")
add("\tarchiveVersion = 1;")
add("\tclasses = {")
add("\t};")
add("\tobjectVersion = 56;")
add("\tobjects = {")
add("")

# PBXBuildFile
add("/* Begin PBXBuildFile section */")
for group, filename in SOURCES:
    add("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };"
        % (build_files[(group, filename)], filename, file_refs[(group, filename)], filename))
add("/* End PBXBuildFile section */")
add("")

# PBXFileReference
add("/* Begin PBXFileReference section */")
add("\t\t%s /* %s.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; "
    "includeInIndex = 0; path = %s.app; sourceTree = BUILT_PRODUCTS_DIR; };"
    % (product_id, PROJ, PROJ))
add("\t\t%s /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; "
    "path = Info.plist; sourceTree = \"<group>\"; };" % info_ref)
for group, filename in SOURCES:
    add("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; "
        "path = %s; sourceTree = \"<group>\"; };" % (file_refs[(group, filename)], filename, filename))
add("/* End PBXFileReference section */")
add("")

# PBXFrameworksBuildPhase
add("/* Begin PBXFrameworksBuildPhase section */")
add("\t\t%s = {" % frameworks_phase)
add("\t\t\tisa = PBXFrameworksBuildPhase;")
add("\t\t\tbuildActionMask = 2147483647;")
add("\t\t\tfiles = (")
add("\t\t\t);")
add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
add("\t\t};")
add("/* End PBXFrameworksBuildPhase section */")
add("")

# PBXGroup
add("/* Begin PBXGroup section */")
add("\t\t%s = {" % main_group)
add("\t\t\tisa = PBXGroup;")
add("\t\t\tchildren = (")
add("\t\t\t\t%s /* Sources */," % sources_group)
add("\t\t\t\t%s /* Products */," % products_group)
add("\t\t\t);")
add("\t\t\tsourceTree = \"<group>\";")
add("\t\t};")
add("\t\t%s /* Sources */ = {" % sources_group)
add("\t\t\tisa = PBXGroup;")
add("\t\t\tchildren = (")
for ref in sources_children:
    if ref == info_ref:
        add("\t\t\t\t%s /* Info.plist */," % ref)
    else:
        name = [g for g in GROUPS if group_ids[g] == ref][0]
        add("\t\t\t\t%s /* %s */," % (ref, name))
add("\t\t\t);")
add("\t\t\tpath = Sources;")
add("\t\t\tsourceTree = \"<group>\";")
add("\t\t};")
for group in GROUPS:
    add("\t\t%s /* %s */ = {" % (group_ids[group], group))
    add("\t\t\tisa = PBXGroup;")
    add("\t\t\tchildren = (")
    for ref in group_children[group]:
        name = [f for (g, f) in SOURCES if file_refs[(g, f)] == ref][0]
        add("\t\t\t\t%s /* %s */," % (ref, name))
    add("\t\t\t);")
    add("\t\t\tpath = %s;" % group)
    add("\t\t\tsourceTree = \"<group>\";")
    add("\t\t};")
add("\t\t%s /* Products */ = {" % products_group)
add("\t\t\tisa = PBXGroup;")
add("\t\t\tchildren = (")
add("\t\t\t\t%s /* %s.app */," % (product_id, PROJ))
add("\t\t\t);")
add("\t\t\tname = Products;")
add("\t\t\tsourceTree = \"<group>\";")
add("\t\t};")
add("/* End PBXGroup section */")
add("")

# PBXNativeTarget
add("/* Begin PBXNativeTarget section */")
add("\t\t%s /* %s */ = {" % (target_id, PROJ))
add("\t\t\tisa = PBXNativeTarget;")
add("\t\t\tbuildConfigurationList = %s /* Build configuration list for PBXNativeTarget \"%s\" */;"
    % (target_cfg_list, PROJ))
add("\t\t\tbuildPhases = (")
add("\t\t\t\t%s /* Sources */," % sources_phase)
add("\t\t\t\t%s /* Frameworks */," % frameworks_phase)
add("\t\t\t\t%s /* Resources */," % resources_phase)
add("\t\t\t);")
add("\t\t\tbuildRules = (")
add("\t\t\t);")
add("\t\t\tdependencies = (")
add("\t\t\t);")
add("\t\t\tname = %s;" % PROJ)
add("\t\t\tproductName = %s;" % PROJ)
add("\t\t\tproductReference = %s /* %s.app */;" % (product_id, PROJ))
add("\t\t\tproductType = \"com.apple.product-type.application\";")
add("\t\t};")
add("/* End PBXNativeTarget section */")
add("")

# PBXProject
add("/* Begin PBXProject section */")
add("\t\t%s /* Project object */ = {" % project_id)
add("\t\t\tisa = PBXProject;")
add("\t\t\tattributes = {")
add("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
add("\t\t\t\tLastSwiftUpdateCheck = 1500;")
add("\t\t\t\tLastUpgradeCheck = 1500;")
add("\t\t\t\tTargetAttributes = {")
add("\t\t\t\t\t%s = {" % target_id)
add("\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;")
add("\t\t\t\t\t};")
add("\t\t\t\t};")
add("\t\t\t};")
add("\t\t\tbuildConfigurationList = %s /* Build configuration list for PBXProject \"%s\" */;"
    % (project_cfg_list, PROJ))
add("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
add("\t\t\tdevelopmentRegion = \"zh-Hans\";")
add("\t\t\thasScannedForEncodings = 0;")
add("\t\t\tknownRegions = (")
add("\t\t\t\t\"zh-Hans\",")
add("\t\t\t\ten,")
add("\t\t\t\tBase,")
add("\t\t\t);")
add("\t\t\tmainGroup = %s;" % main_group)
add("\t\t\tproductRefGroup = %s /* Products */;" % products_group)
add("\t\t\tprojectDirPath = \"\";")
add("\t\t\tprojectRoot = \"\";")
add("\t\t\ttargets = (")
add("\t\t\t\t%s /* %s */," % (target_id, PROJ))
add("\t\t\t);")
add("\t\t};")
add("/* End PBXProject section */")
add("")

# PBXResourcesBuildPhase
add("/* Begin PBXResourcesBuildPhase section */")
add("\t\t%s = {" % resources_phase)
add("\t\t\tisa = PBXResourcesBuildPhase;")
add("\t\t\tbuildActionMask = 2147483647;")
add("\t\t\tfiles = (")
add("\t\t\t);")
add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
add("\t\t};")
add("/* End PBXResourcesBuildPhase section */")
add("")

# PBXSourcesBuildPhase
add("/* Begin PBXSourcesBuildPhase section */")
add("\t\t%s = {" % sources_phase)
add("\t\t\tisa = PBXSourcesBuildPhase;")
add("\t\t\tbuildActionMask = 2147483647;")
add("\t\t\tfiles = (")
for group, filename in SOURCES:
    add("\t\t\t\t%s /* %s in Sources */," % (build_files[(group, filename)], filename))
add("\t\t\t);")
add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
add("\t\t};")
add("/* End PBXSourcesBuildPhase section */")
add("")

shared_project = [
    "ALWAYS_SEARCH_USER_PATHS = NO;",
    "CLANG_ANALYZER_NONNULL = YES;",
    "CLANG_ENABLE_MODULES = YES;",
    "CLANG_ENABLE_OBJC_ARC = YES;",
    "CLANG_WARN_BOOL_CONVERSION = YES;",
    "CLANG_WARN_DOCUMENTATION_COMMENTS = YES;",
    "CLANG_WARN_EMPTY_BODY = YES;",
    "CLANG_WARN_UNREACHABLE_CODE = YES;",
    "COPY_PHASE_STRIP = NO;",
    "ENABLE_STRICT_OBJC_MSGSEND = YES;",
    "GCC_C_LANGUAGE_STANDARD = gnu11;",
    "GCC_NO_COMMON_BLOCKS = YES;",
    "IPHONEOS_DEPLOYMENT_TARGET = 16.0;",
    "MTL_FAST_MATH = YES;",
    "SDKROOT = iphoneos;",
    "SWIFT_VERSION = 5.0;",
]

target_shared = [
    "CODE_SIGNING_ALLOWED = NO;",
    "CODE_SIGNING_REQUIRED = NO;",
    "CODE_SIGN_IDENTITY = \"\";",
    "CODE_SIGN_STYLE = Manual;",
    "CURRENT_PROJECT_VERSION = 4;",
    "DEVELOPMENT_TEAM = \"\";",
    "ENABLE_PREVIEWS = YES;",
    "GENERATE_INFOPLIST_FILE = NO;",
    "INFOPLIST_FILE = Sources/Info.plist;",
    "IPHONEOS_DEPLOYMENT_TARGET = 16.0;",
    "MARKETING_VERSION = 1.3.0;",
    "PRODUCT_BUNDLE_IDENTIFIER = %s;" % BUNDLE,
    "PRODUCT_NAME = \"$(TARGET_NAME)\";",
    "SUPPORTS_MACCATALYST = NO;",
    "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD = NO;",
    "SWIFT_EMIT_LOC_STRINGS = NO;",
    "TARGETED_DEVICE_FAMILY = \"1,2\";",
]


def config_block(cid, name, settings):
    out = ["\t\t%s /* %s */ = {" % (cid, name)]
    out.append("\t\t\tisa = XCBuildConfiguration;")
    out.append("\t\t\tbuildSettings = {")
    for item in settings:
        out.append("\t\t\t\t%s" % item)
    out.append("\t\t\t};")
    out.append("\t\t\tname = %s;" % name)
    out.append("\t\t};")
    return out


add("/* Begin XCBuildConfiguration section */")
lines.extend(config_block(project_debug, "Debug", shared_project + [
    "DEBUG_INFORMATION_FORMAT = dwarf;",
    "ENABLE_TESTABILITY = YES;",
    "GCC_OPTIMIZATION_LEVEL = 0;",
    "GCC_PREPROCESSOR_DEFINITIONS = (",
    "\t\"DEBUG=1\",",
    "\t\"$(inherited)\",",
    ");",
    "ONLY_ACTIVE_ARCH = YES;",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;",
    "SWIFT_OPTIMIZATION_LEVEL = \"-Onone\";",
]))
lines.extend(config_block(project_release, "Release", shared_project + [
    "DEBUG_INFORMATION_FORMAT = \"dwarf-with-dsym\";",
    "ENABLE_NS_ASSERTIONS = NO;",
    "SWIFT_COMPILATION_MODE = wholemodule;",
    "SWIFT_OPTIMIZATION_LEVEL = \"-O\";",
    "VALIDATE_PRODUCT = YES;",
]))
lines.extend(config_block(target_debug, "Debug", target_shared + [
    "SWIFT_OPTIMIZATION_LEVEL = \"-Onone\";",
]))
lines.extend(config_block(target_release, "Release", target_shared + [
    "SWIFT_COMPILATION_MODE = wholemodule;",
    "SWIFT_OPTIMIZATION_LEVEL = \"-O\";",
]))
add("/* End XCBuildConfiguration section */")
add("")

add("/* Begin XCConfigurationList section */")
add("\t\t%s /* Build configuration list for PBXProject \"%s\" */ = {" % (project_cfg_list, PROJ))
add("\t\t\tisa = XCConfigurationList;")
add("\t\t\tbuildConfigurations = (")
add("\t\t\t\t%s /* Debug */," % project_debug)
add("\t\t\t\t%s /* Release */," % project_release)
add("\t\t\t);")
add("\t\t\tdefaultConfigurationIsVisible = 0;")
add("\t\t\tdefaultConfigurationName = Release;")
add("\t\t};")
add("\t\t%s /* Build configuration list for PBXNativeTarget \"%s\" */ = {" % (target_cfg_list, PROJ))
add("\t\t\tisa = XCConfigurationList;")
add("\t\t\tbuildConfigurations = (")
add("\t\t\t\t%s /* Debug */," % target_debug)
add("\t\t\t\t%s /* Release */," % target_release)
add("\t\t\t);")
add("\t\t\tdefaultConfigurationIsVisible = 0;")
add("\t\t\tdefaultConfigurationName = Release;")
add("\t\t};")
add("/* End XCConfigurationList section */")
add("")
add("\t};")
add("\trootObject = %s /* Project object */;" % project_id)
add("}")
add("")

proj_dir = os.path.join(ROOT, "%s.xcodeproj" % PROJ)
os.makedirs(proj_dir, exist_ok=True)
with open(os.path.join(proj_dir, "project.pbxproj"), "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines))

scheme = """<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1500" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES"
            buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target}"
               BuildableName = "{proj}.app"
               BlueprintName = "{proj}"
               ReferencedContainer = "container:{proj}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0"
      useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES" debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target}"
            BuildableName = "{proj}.app"
            BlueprintName = "{proj}"
            ReferencedContainer = "container:{proj}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target}"
            BuildableName = "{proj}.app"
            BlueprintName = "{proj}"
            ReferencedContainer = "container:{proj}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
""".format(target=target_id, proj=PROJ)

scheme_dir = os.path.join(proj_dir, "xcshareddata", "xcschemes")
os.makedirs(scheme_dir, exist_ok=True)
with open(os.path.join(scheme_dir, "%s.xcscheme" % PROJ), "w", encoding="utf-8") as fh:
    fh.write(scheme)

print("wrote", os.path.join(proj_dir, "project.pbxproj"))
print("target uid", target_id)
