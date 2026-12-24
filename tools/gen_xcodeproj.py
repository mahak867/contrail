#!/usr/bin/env python3
"""Generate Contrail.xcodeproj (Xcode 16 / objectVersion 77). Stdlib only.

    python3 tools/gen_xcodeproj.py               # iOS app + widgets (+ standalone watch target)
    python3 tools/gen_xcodeproj.py --with-watch  # also embed the watch app in the iOS app, and add the
                                                 # ContrailWatchWidgets complication extension to the watch app
    python3 tools/gen_xcodeproj.py --free-apple-id
                                                 # sign with a free Apple ID (Personal Team): the app uses
                                                 # Config/Contrail.free.entitlements, which has no Time Sensitive key
    python3 tools/gen_xcodeproj.py --free-apple-id --no-app-group
                                                 # also drop App Group entitlements, for when a Personal Team
                                                 # refuses App Groups (widgets then show no data)
    python3 tools/gen_xcodeproj.py --with-mac    # also add the native macOS app (ContrailMac, menu bar and window),
                                                 # its desktop widget extension and its unit tests (see docs/MAC.md)
"""
import hashlib, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WITH_WATCH = "--with-watch" in sys.argv
FREE_ID = "--free-apple-id" in sys.argv
NO_GROUP = "--no-app-group" in sys.argv
WITH_MAC = "--with-mac" in sys.argv
APP_ENTITLEMENTS = "Config/Contrail.free.entitlements" if FREE_ID else "Config/Contrail.entitlements"


def oid(name):
    return hashlib.md5(name.encode()).hexdigest()[:24].upper()


SAFE = re.compile(r'^[A-Za-z0-9_./$]+$')


def q(v):
    v = str(v)
    if SAFE.match(v):
        return v
    return '"' + v.replace('\\', '\\\\').replace('"', '\\"') + '"'


def fmt(v, ind=0):
    t = "\t" * ind
    if isinstance(v, dict):
        out = "{\n"
        for k, x in v.items():
            out += f"{t}\t{q(k)} = {fmt(x, ind + 1)};\n"
        return out + t + "}"
    if isinstance(v, (list, tuple)):
        out = "(\n"
        for x in v:
            out += f"{t}\t{fmt(x, ind + 1)},\n"
        return out + t + ")"
    return q(v)


objs = {}  # id -> (isa, dict, comment)


def add(name, isa, body, comment=None):
    i = oid(name)
    assert i not in objs, name
    objs[i] = (isa, dict(isa=isa, **body), comment)
    return i


# ---------- file references / groups ----------
SYNCED = ["Contrail", "Shared", "ContrailWidgets", "ContrailWatch", "ContrailTests", "ContrailUITests"] + (["ContrailWatchWidgets"] if WITH_WATCH else [])
if WITH_MAC:
    SYNCED += ["ContrailMac", "ContrailMacWidgets", "ContrailMacTests"]
sync = {n: add("sync:" + n, "PBXFileSystemSynchronizedRootGroup",
               {"path": n, "sourceTree": "<group>"}, n) for n in SYNCED}

config_files = ["Base.xcconfig", "Contrail-Info.plist", "Contrail.entitlements",
                "ContrailWidgets-Info.plist", "ContrailWidgets.entitlements",
                "ContrailWatch-Info.plist", "ContrailWatch.entitlements",
                # Local prices for trying Contrail Premium in the simulator; the Contrail scheme runs with it.
                "ContrailPremium.storekit"]
if WITH_WATCH:
    config_files += ["ContrailWatchWidgets-Info.plist", "ContrailWatchWidgets.entitlements"]
if WITH_MAC:
    config_files += ["ContrailMac-Info.plist", "ContrailMac.entitlements",
                     "ContrailMacWidgets-Info.plist", "ContrailMacWidgets.entitlements"]
ftype = {".xcconfig": "text.xcconfig", ".plist": "text.plist.xml",
         ".entitlements": "text.plist.entitlements", ".storekit": "text"}
cfg_ref = {f: add("cfg:" + f, "PBXFileReference",
                  {"lastKnownFileType": ftype[os.path.splitext(f)[1]], "path": f, "sourceTree": "<group>"}, f)
           for f in config_files}
config_group = add("group:Config", "PBXGroup",
                   {"children": [cfg_ref[f] for f in config_files], "path": "Config", "sourceTree": "<group>"}, "Config")

prod = {}
PRODUCTS = [("Contrail", "wrapper.application"), ("ContrailWidgets", "wrapper.app-extension"),
            ("ContrailWatch", "wrapper.application")]
if WITH_WATCH:
    PRODUCTS.append(("ContrailWatchWidgets", "wrapper.app-extension"))
if WITH_MAC:
    PRODUCTS += [("ContrailMac", "wrapper.application"), ("ContrailMacWidgets", "wrapper.app-extension")]
for n, t in PRODUCTS:
    prod[n] = add("product:" + n, "PBXFileReference",
                  {"explicitFileType": t, "includeInIndex": 0, "path": n + ".app" if t == "wrapper.application" else n + ".appex",
                   "sourceTree": "BUILT_PRODUCTS_DIR"}, (n + ".app") if t == "wrapper.application" else n + ".appex")
# Unit-test bundle product.
prod["ContrailTests"] = add("product:ContrailTests", "PBXFileReference",
                            {"explicitFileType": "wrapper.cfbundle", "includeInIndex": 0, "path": "ContrailTests.xctest",
                             "sourceTree": "BUILT_PRODUCTS_DIR"}, "ContrailTests.xctest")
# UI-test bundle product (XCUITest, runs the app in its own process).
prod["ContrailUITests"] = add("product:ContrailUITests", "PBXFileReference",
                              {"explicitFileType": "wrapper.cfbundle", "includeInIndex": 0, "path": "ContrailUITests.xctest",
                               "sourceTree": "BUILT_PRODUCTS_DIR"}, "ContrailUITests.xctest")
if WITH_MAC:
    prod["ContrailMacTests"] = add("product:ContrailMacTests", "PBXFileReference",
                                   {"explicitFileType": "wrapper.cfbundle", "includeInIndex": 0, "path": "ContrailMacTests.xctest",
                                    "sourceTree": "BUILT_PRODUCTS_DIR"}, "ContrailMacTests.xctest")
products_group = add("group:Products", "PBXGroup",
                     {"children": [prod[n] for n, _ in PRODUCTS] + [prod["ContrailTests"], prod["ContrailUITests"]]
                      + ([prod["ContrailMacTests"]] if WITH_MAC else []),
                      "name": "Products", "sourceTree": "<group>"}, "Products")

# The Mac app reuses these iPhone files as they are (AeroDataBox lookup and parsing, networking, the airport list and
# the string catalogs) instead of copying them. They are plain Foundation code; the Mac target lists them one by one,
# so nothing else from the iPhone app (UIKit, ActivityKit) comes along. The desktop widget is shared with the iPad.
MAC_REUSED_SOURCES = ["Contrail/Data/Networking.swift", "Contrail/Data/HTTPCache.swift",
                      "Contrail/Data/FlightDataProvider.swift", "Contrail/Data/AeroDataBoxProvider.swift",
                      "Contrail/Data/AirportDatabase.swift", "Contrail/Services/PlaneDay.swift",
                      "Contrail/Services/Provenance.swift"]
MAC_REUSED_RESOURCES = ["Contrail/Resources/airports.json", "Contrail/Localizable.xcstrings"]
MAC_WIDGET_SOURCES = ["ContrailWidgets/DesktopWidget.swift"]
MAC_WIDGET_RESOURCES = ["ContrailWidgets/Localizable.xcstrings"]
reuse_ref = {}
main_children = [sync[n] for n in SYNCED] + [config_group]
if WITH_MAC:
    rtype = {".swift": "sourcecode.swift", ".json": "text.json", ".xcstrings": "text.json.xcstrings"}
    for path in MAC_REUSED_SOURCES + MAC_REUSED_RESOURCES + MAC_WIDGET_SOURCES + MAC_WIDGET_RESOURCES:
        reuse_ref[path] = add("reuse:" + path, "PBXFileReference",
                              {"lastKnownFileType": rtype[os.path.splitext(path)[1]], "name": path.replace("/", " › "),
                               "path": path, "sourceTree": "SOURCE_ROOT"}, os.path.basename(path))
    main_children.append(add("group:MacReuse", "PBXGroup",
                             {"children": [reuse_ref[p] for p in reuse_ref], "name": "Reused by the Mac",
                              "sourceTree": "<group>"}, "Reused by the Mac"))
main_group = add("group:Main", "PBXGroup",
                 {"children": main_children + [products_group], "sourceTree": "<group>"})

# ---------- build settings ----------
proj_common = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS": "YES",
    "CLANG_ANALYZER_NONNULL": "YES",
    "CLANG_ANALYZER_NUMBER_OBJECT_CONVERSION": "YES_AGGRESSIVE",
    "CLANG_CXX_LANGUAGE_STANDARD": "gnu++20",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "CLANG_ENABLE_OBJC_WEAK": "YES",
    "CLANG_WARN_BLOCK_CAPTURE_AUTORELEASING": "YES",
    "CLANG_WARN_BOOL_CONVERSION": "YES",
    "CLANG_WARN_COMMA": "YES",
    "CLANG_WARN_CONSTANT_CONVERSION": "YES",
    "CLANG_WARN_DEPRECATED_OBJC_IMPLEMENTATIONS": "YES",
    "CLANG_WARN_DIRECT_OBJC_ISA_USAGE": "YES_ERROR",
    "CLANG_WARN_DOCUMENTATION_COMMENTS": "YES",
    "CLANG_WARN_EMPTY_BODY": "YES",
    "CLANG_WARN_ENUM_CONVERSION": "YES",
    "CLANG_WARN_INFINITE_RECURSION": "YES",
    "CLANG_WARN_INT_CONVERSION": "YES",
    "CLANG_WARN_NON_LITERAL_NULL_CONVERSION": "YES",
    "CLANG_WARN_OBJC_IMPLICIT_RETAIN_SELF": "YES",
    "CLANG_WARN_OBJC_LITERAL_CONVERSION": "YES",
    "CLANG_WARN_OBJC_ROOT_CLASS": "YES_ERROR",
    "CLANG_WARN_QUOTED_INCLUDE_IN_FRAMEWORK_HEADER": "YES",
    "CLANG_WARN_RANGE_LOOP_ANALYSIS": "YES",
    "CLANG_WARN_STRICT_PROTOTYPES": "YES",
    "CLANG_WARN_SUSPICIOUS_MOVE": "YES",
    "CLANG_WARN_UNGUARDED_AVAILABILITY": "YES_AGGRESSIVE",
    "CLANG_WARN_UNREACHABLE_CODE": "YES",
    "CLANG_WARN__DUPLICATE_METHOD_MATCH": "YES",
    "COPY_PHASE_STRIP": "NO",
    "ENABLE_STRICT_OBJC_MSGSEND": "YES",
    "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "GCC_NO_COMMON_BLOCKS": "YES",
    "GCC_WARN_64_TO_32_BIT_CONVERSION": "YES",
    "GCC_WARN_ABOUT_RETURN_TYPE": "YES_ERROR",
    "GCC_WARN_UNDECLARED_SELECTOR": "YES",
    "GCC_WARN_UNINITIALIZED_AUTOS": "YES_AGGRESSIVE",
    "GCC_WARN_UNUSED_FUNCTION": "YES",
    "GCC_WARN_UNUSED_VARIABLE": "YES",
    "LOCALIZATION_PREFERS_STRING_CATALOGS": "YES",
    "STRING_CATALOG_GENERATE_SYMBOLS": "YES",
    "SWIFT_EMIT_LOC_STRINGS": "YES",
}
proj_debug = dict(proj_common, **{
    "DEBUG_INFORMATION_FORMAT": "dwarf",
    "ENABLE_TESTABILITY": "YES",
    "GCC_DYNAMIC_NO_PIC": "NO",
    "GCC_OPTIMIZATION_LEVEL": "0",
    "GCC_PREPROCESSOR_DEFINITIONS": ["DEBUG=1", "$(inherited)"],
    "MTL_ENABLE_DEBUG_INFO": "INCLUDE_SOURCE",
    "MTL_FAST_MATH": "YES",
    "ONLY_ACTIVE_ARCH": "YES",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)",
    "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
})
proj_release = dict(proj_common, **{
    "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
    "ENABLE_NS_ASSERTIONS": "NO",
    "MTL_ENABLE_DEBUG_INFO": "NO",
    "MTL_FAST_MATH": "YES",
    "SWIFT_COMPILATION_MODE": "wholemodule",
    "SWIFT_OPTIMIZATION_LEVEL": "-O",
})

VERS = {"MARKETING_VERSION": "1.0", "CURRENT_PROJECT_VERSION": "1", "SWIFT_VERSION": "5.0",
        "CODE_SIGN_STYLE": "Automatic", "GENERATE_INFOPLIST_FILE": "YES",
        "SWIFT_EMIT_LOC_STRINGS": "YES"}

app_s = dict(VERS, **{
    "SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "17.0", "TARGETED_DEVICE_FAMILY": "1,2",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail", "PRODUCT_NAME": "$(TARGET_NAME)",
    "INFOPLIST_FILE": "Config/Contrail-Info.plist", "INFOPLIST_KEY_CFBundleDisplayName": "Contrail",
    "INFOPLIST_KEY_UISupportedInterfaceOrientations":
        "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
    # iPad: every orientation, which Split View, Slide Over and Stage Manager need.
    "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad":
        "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
    # Contrail Prints: add-only access, so a print can be saved to Photos without reading the library.
    "INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription":
        "Contrail saves your flight prints to Photos when you ask. It never reads your library.",
    "CODE_SIGN_ENTITLEMENTS": APP_ENTITLEMENTS,
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
    "ENABLE_PREVIEWS": "YES",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks",
    # Alternate home-screen icons (AppIcon-Night / AppIcon-Sunrise in Assets.xcassets).
    "ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES": "AppIcon-Night AppIcon-Sunrise",
    "ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS": "YES",
    # Run as "Designed for iPad" on Apple Silicon Macs and Apple Vision Pro.
    "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "YES",
    "SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD": "YES",
})
ext_s = dict(VERS, **{
    "SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "17.0", "TARGETED_DEVICE_FAMILY": "1,2",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail.widgets", "PRODUCT_NAME": "$(TARGET_NAME)",
    "INFOPLIST_FILE": "Config/ContrailWidgets-Info.plist", "INFOPLIST_KEY_CFBundleDisplayName": "Contrail",
    "CODE_SIGN_ENTITLEMENTS": "Config/ContrailWidgets.entitlements",
    "SKIP_INSTALL": "YES", "APPLICATION_EXTENSION_API_ONLY": "YES",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks",
})
watch_s = dict(VERS, **{
    "SDKROOT": "watchos", "WATCHOS_DEPLOYMENT_TARGET": "10.0", "TARGETED_DEVICE_FAMILY": "4",
    "SUPPORTED_PLATFORMS": "watchos watchsimulator",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail.watchkitapp", "PRODUCT_NAME": "$(TARGET_NAME)",
    "INFOPLIST_FILE": "Config/ContrailWatch-Info.plist", "INFOPLIST_KEY_CFBundleDisplayName": "Contrail",
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon", "SKIP_INSTALL": "YES",
    "CODE_SIGN_ENTITLEMENTS": "Config/ContrailWatch.entitlements",
    "ENABLE_PREVIEWS": "YES",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks",
})
watchwidgets_s = dict(VERS, **{
    "SDKROOT": "watchos", "WATCHOS_DEPLOYMENT_TARGET": "10.0", "TARGETED_DEVICE_FAMILY": "4",
    "SUPPORTED_PLATFORMS": "watchos watchsimulator",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail.watchkitapp.widgets", "PRODUCT_NAME": "$(TARGET_NAME)",
    "INFOPLIST_FILE": "Config/ContrailWatchWidgets-Info.plist", "INFOPLIST_KEY_CFBundleDisplayName": "Contrail",
    "CODE_SIGN_ENTITLEMENTS": "Config/ContrailWatchWidgets.entitlements",
    "SKIP_INSTALL": "YES", "APPLICATION_EXTENSION_API_ONLY": "YES",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks",
})
# macOS: Mac app IDs and App Groups need no provisioning when the group is prefixed with the team ID.
MAC_GROUP = "$(DEVELOPMENT_TEAM).$(BUNDLE_PREFIX).contrail"
mac_s = dict(VERS, **{
    "SDKROOT": "macosx", "MACOSX_DEPLOYMENT_TARGET": "14.0", "SUPPORTED_PLATFORMS": "macosx",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail.mac", "PRODUCT_NAME": "$(TARGET_NAME)",
    "INFOPLIST_FILE": "Config/ContrailMac-Info.plist", "INFOPLIST_KEY_CFBundleDisplayName": "Contrail",
    "INFOPLIST_KEY_LSApplicationCategoryType": "public.app-category.travel",
    "CODE_SIGN_ENTITLEMENTS": "Config/ContrailMac.entitlements", "CONTRAIL_APP_GROUP": MAC_GROUP,
    "ENABLE_HARDENED_RUNTIME": "NO", "COMBINE_HIDPI_IMAGES": "YES", "ENABLE_PREVIEWS": "YES",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/../Frameworks",
})
macwidgets_s = dict(VERS, **{
    "SDKROOT": "macosx", "MACOSX_DEPLOYMENT_TARGET": "14.0", "SUPPORTED_PLATFORMS": "macosx",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail.mac.widgets", "PRODUCT_NAME": "$(TARGET_NAME)",
    "INFOPLIST_FILE": "Config/ContrailMacWidgets-Info.plist", "INFOPLIST_KEY_CFBundleDisplayName": "Contrail",
    "CODE_SIGN_ENTITLEMENTS": "Config/ContrailMacWidgets.entitlements", "CONTRAIL_APP_GROUP": MAC_GROUP,
    "SKIP_INSTALL": "YES", "APPLICATION_EXTENSION_API_ONLY": "YES", "ENABLE_HARDENED_RUNTIME": "NO",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/../Frameworks @executable_path/../../../../Frameworks",
})
mactests_s = dict(VERS, **{
    "SDKROOT": "macosx", "MACOSX_DEPLOYMENT_TARGET": "14.0", "SUPPORTED_PLATFORMS": "macosx",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail.mac.tests", "PRODUCT_NAME": "$(TARGET_NAME)",
    "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/ContrailMac.app/Contents/MacOS/ContrailMac", "BUNDLE_LOADER": "$(TEST_HOST)",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/../Frameworks @loader_path/../Frameworks",
})
if NO_GROUP:
    for _s in (app_s, ext_s, watch_s, watchwidgets_s):
        _s.pop("CODE_SIGN_ENTITLEMENTS", None)

tests_s = dict(VERS, **{
    "SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "17.0", "TARGETED_DEVICE_FAMILY": "1,2",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail.tests", "PRODUCT_NAME": "$(TARGET_NAME)",
    "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/Contrail.app/Contrail", "BUNDLE_LOADER": "$(TEST_HOST)",
    "CODE_SIGN_STYLE": "Automatic",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks @loader_path/Frameworks",
})

uitests_s = dict(VERS, **{
    "SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "17.0", "TARGETED_DEVICE_FAMILY": "1,2",
    "PRODUCT_BUNDLE_IDENTIFIER": "$(BUNDLE_PREFIX).contrail.uitests", "PRODUCT_NAME": "$(TARGET_NAME)",
    "TEST_TARGET_NAME": "Contrail",
    "CODE_SIGN_STYLE": "Automatic",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks @loader_path/Frameworks",
})

base_ref = cfg_ref["Base.xcconfig"]


def cfglist(name, kind, debug, release):
    d = add(f"cfg:{name}:Debug", "XCBuildConfiguration",
            {"baseConfigurationReference": base_ref, "buildSettings": debug, "name": "Debug"}, "Debug")
    r = add(f"cfg:{name}:Release", "XCBuildConfiguration",
            {"baseConfigurationReference": base_ref, "buildSettings": release, "name": "Release"}, "Release")
    return add(f"cfglist:{name}", "XCConfigurationList",
               {"buildConfigurations": [d, r], "defaultConfigurationIsVisible": 0,
                "defaultConfigurationName": "Release"}, f'Build configuration list for {kind} "{name}"')


# ---------- targets ----------
def phases(name):
    s = add(f"phase:{name}:Sources", "PBXSourcesBuildPhase",
            {"buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0}, "Sources")
    f = add(f"phase:{name}:Frameworks", "PBXFrameworksBuildPhase",
            {"buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0}, "Frameworks")
    r = add(f"phase:{name}:Resources", "PBXResourcesBuildPhase",
            {"buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0}, "Resources")
    return s, f, r


project_id = oid("project")


def dependency(owner, dep):
    proxy = add(f"proxy:{owner}:{dep}", "PBXContainerItemProxy",
                {"containerPortal": project_id, "proxyType": 1, "remoteGlobalIDString": oid("target:" + dep),
                 "remoteInfo": dep}, "PBXContainerItemProxy")
    return add(f"dep:{owner}:{dep}", "PBXTargetDependency",
               {"target": oid("target:" + dep), "targetProxy": proxy}, "PBXTargetDependency")


def embed(owner, label, spec, path, product):
    bf = add(f"bf:{owner}:{product}", "PBXBuildFile",
             {"fileRef": prod[product], "settings": {"ATTRIBUTES": ["RemoveHeadersOnCopy"]}},
             f"{product}{'.appex' if product.endswith('Widgets') else '.app'} in {label}")
    ph = add(f"phase:{owner}:{label}", "PBXCopyFilesBuildPhase",
             {"buildActionMask": 2147483647, "dstPath": path, "dstSubfolderSpec": spec, "files": [bf],
              "name": label, "runOnlyForDeploymentPostprocessing": 0}, label)
    return ph


targets = []

# widgets
ws, wf, wr = phases("ContrailWidgets")
widgets_t = add("target:ContrailWidgets", "PBXNativeTarget", {
    "buildConfigurationList": cfglist("ContrailWidgets", "PBXNativeTarget", ext_s, ext_s),
    "buildPhases": [ws, wf, wr], "buildRules": [], "dependencies": [],
    "fileSystemSynchronizedGroups": [sync["ContrailWidgets"], sync["Shared"]],
    "name": "ContrailWidgets", "productName": "ContrailWidgets", "productReference": prod["ContrailWidgets"],
    "productType": "com.apple.product-type.app-extension"}, "ContrailWidgets")

# watch widgets (complications), only with --with-watch; embedded in the watch app
watchwidgets_t = None
watch_phases_extra, watch_deps = [], []
if WITH_WATCH:
    wws, wwf, wwr = phases("ContrailWatchWidgets")
    watchwidgets_t = add("target:ContrailWatchWidgets", "PBXNativeTarget", {
        "buildConfigurationList": cfglist("ContrailWatchWidgets", "PBXNativeTarget", watchwidgets_s, watchwidgets_s),
        "buildPhases": [wws, wwf, wwr], "buildRules": [], "dependencies": [],
        "fileSystemSynchronizedGroups": [sync["ContrailWatchWidgets"], sync["Shared"]],
        "name": "ContrailWatchWidgets", "productName": "ContrailWatchWidgets",
        "productReference": prod["ContrailWatchWidgets"],
        "productType": "com.apple.product-type.app-extension"}, "ContrailWatchWidgets")
    watch_deps.append(dependency("ContrailWatch", "ContrailWatchWidgets"))
    watch_phases_extra.append(embed("ContrailWatch", "Embed Foundation Extensions", 13, "", "ContrailWatchWidgets"))

# watch
ts, tf, tr = phases("ContrailWatch")
watch_t = add("target:ContrailWatch", "PBXNativeTarget", {
    "buildConfigurationList": cfglist("ContrailWatch", "PBXNativeTarget", watch_s, watch_s),
    "buildPhases": [ts, tf, tr] + watch_phases_extra, "buildRules": [], "dependencies": watch_deps,
    "fileSystemSynchronizedGroups": [sync["ContrailWatch"], sync["Shared"]],
    "name": "ContrailWatch", "productName": "ContrailWatch", "productReference": prod["ContrailWatch"],
    "productType": "com.apple.product-type.application"}, "ContrailWatch")

# app
as_, af, ar = phases("Contrail")
app_phases = [as_, af, ar, embed("Contrail", "Embed Foundation Extensions", 13, "", "ContrailWidgets")]
app_deps = [dependency("Contrail", "ContrailWidgets")]
if WITH_WATCH:
    app_deps.append(dependency("Contrail", "ContrailWatch"))
    app_phases.append(embed("Contrail", "Embed Watch Content", 16, "$(CONTENTS_FOLDER_PATH)/Watch", "ContrailWatch"))
app_t = add("target:Contrail", "PBXNativeTarget", {
    "buildConfigurationList": cfglist("Contrail", "PBXNativeTarget", app_s, app_s),
    "buildPhases": app_phases, "buildRules": [], "dependencies": app_deps,
    "fileSystemSynchronizedGroups": [sync["Contrail"], sync["Shared"]],
    "name": "Contrail", "productName": "Contrail", "productReference": prod["Contrail"],
    "productType": "com.apple.product-type.application"}, "Contrail")

# unit tests (hosted in the app, so `@testable import Contrail` sees app and Shared code)
xs, xf, xr = phases("ContrailTests")
tests_t = add("target:ContrailTests", "PBXNativeTarget", {
    "buildConfigurationList": cfglist("ContrailTests", "PBXNativeTarget", tests_s, tests_s),
    "buildPhases": [xs, xf, xr], "buildRules": [], "dependencies": [dependency("ContrailTests", "Contrail")],
    "fileSystemSynchronizedGroups": [sync["ContrailTests"]],
    "name": "ContrailTests", "productName": "ContrailTests", "productReference": prod["ContrailTests"],
    "productType": "com.apple.product-type.bundle.unit-test"}, "ContrailTests")

# UI tests (XCUITest): drive the built app from a separate runner process, with the DEBUG launch arguments in
# Contrail/App/ScreenshotScenario.swift for fixed demo data.
us, uf, ur = phases("ContrailUITests")
uitests_t = add("target:ContrailUITests", "PBXNativeTarget", {
    "buildConfigurationList": cfglist("ContrailUITests", "PBXNativeTarget", uitests_s, uitests_s),
    "buildPhases": [us, uf, ur], "buildRules": [], "dependencies": [dependency("ContrailUITests", "Contrail")],
    "fileSystemSynchronizedGroups": [sync["ContrailUITests"]],
    "name": "ContrailUITests", "productName": "ContrailUITests", "productReference": prod["ContrailUITests"],
    "productType": "com.apple.product-type.bundle.ui-testing"}, "ContrailUITests")

# Mac app, its widget extension and its unit tests, only with --with-mac
mac_targets = []
if WITH_MAC:
    def build_files(owner, paths):
        return [add(f"bf:{owner}:{p}", "PBXBuildFile", {"fileRef": reuse_ref[p]},
                    f"{os.path.basename(p)} in {'Resources' if not p.endswith('.swift') else 'Sources'}") for p in paths]

    mws, mwf, mwr = phases("ContrailMacWidgets")
    objs[mws][1]["files"] = build_files("ContrailMacWidgets", MAC_WIDGET_SOURCES)
    objs[mwr][1]["files"] = build_files("ContrailMacWidgets", MAC_WIDGET_RESOURCES)
    macwidgets_t = add("target:ContrailMacWidgets", "PBXNativeTarget", {
        "buildConfigurationList": cfglist("ContrailMacWidgets", "PBXNativeTarget", macwidgets_s, macwidgets_s),
        "buildPhases": [mws, mwf, mwr], "buildRules": [], "dependencies": [],
        "fileSystemSynchronizedGroups": [sync["ContrailMacWidgets"], sync["Shared"]],
        "name": "ContrailMacWidgets", "productName": "ContrailMacWidgets", "productReference": prod["ContrailMacWidgets"],
        "productType": "com.apple.product-type.app-extension"}, "ContrailMacWidgets")

    ms, mf, mr = phases("ContrailMac")
    objs[ms][1]["files"] = build_files("ContrailMac", MAC_REUSED_SOURCES)
    objs[mr][1]["files"] = build_files("ContrailMac", MAC_REUSED_RESOURCES)
    mac_t = add("target:ContrailMac", "PBXNativeTarget", {
        "buildConfigurationList": cfglist("ContrailMac", "PBXNativeTarget", mac_s, mac_s),
        "buildPhases": [ms, mf, mr, embed("ContrailMac", "Embed Foundation Extensions", 13, "", "ContrailMacWidgets")],
        "buildRules": [], "dependencies": [dependency("ContrailMac", "ContrailMacWidgets")],
        "fileSystemSynchronizedGroups": [sync["ContrailMac"], sync["Shared"]],
        "name": "ContrailMac", "productName": "ContrailMac", "productReference": prod["ContrailMac"],
        "productType": "com.apple.product-type.application"}, "ContrailMac")

    mxs, mxf, mxr = phases("ContrailMacTests")
    mactests_t = add("target:ContrailMacTests", "PBXNativeTarget", {
        "buildConfigurationList": cfglist("ContrailMacTests", "PBXNativeTarget", mactests_s, mactests_s),
        "buildPhases": [mxs, mxf, mxr], "buildRules": [], "dependencies": [dependency("ContrailMacTests", "ContrailMac")],
        "fileSystemSynchronizedGroups": [sync["ContrailMacTests"]],
        "name": "ContrailMacTests", "productName": "ContrailMacTests", "productReference": prod["ContrailMacTests"],
        "productType": "com.apple.product-type.bundle.unit-test"}, "ContrailMacTests")
    mac_targets = [mac_t, macwidgets_t, mactests_t]

# project
proj_cfg = cfglist("Contrail:project", "PBXProject", proj_debug, proj_release)
# fix list comment name
objs[proj_cfg][1]  # exists
assert project_id not in objs
objs[project_id] = ("PBXProject", {
    "isa": "PBXProject",
    "attributes": {
        "BuildIndependentTargetsInParallel": 1, "LastSwiftUpdateCheck": 1600, "LastUpgradeCheck": 1600,
        "TargetAttributes": {app_t: {"CreatedOnToolsVersion": "16.0"},
                             widgets_t: {"CreatedOnToolsVersion": "16.0"},
                             watch_t: {"CreatedOnToolsVersion": "16.0"},
                             tests_t: {"CreatedOnToolsVersion": "16.0", "TestTargetID": app_t},
                             uitests_t: {"CreatedOnToolsVersion": "16.0", "TestTargetID": app_t},
                             **({watchwidgets_t: {"CreatedOnToolsVersion": "16.0"}} if WITH_WATCH else {}),
                             **({mac_t: {"CreatedOnToolsVersion": "16.0"},
                                 macwidgets_t: {"CreatedOnToolsVersion": "16.0"},
                                 mactests_t: {"CreatedOnToolsVersion": "16.0", "TestTargetID": mac_t}} if WITH_MAC else {})}},
    "buildConfigurationList": proj_cfg, "developmentRegion": "en", "hasScannedForEncodings": 0,
    "knownRegions": ["en", "Base", "es", "fr", "de", "ja", "hi", "zh-Hans"], "mainGroup": main_group, "preferredProjectObjectVersion": 77,
    "productRefGroup": products_group, "projectDirPath": "", "projectRoot": "",
    "targets": [app_t, widgets_t, watch_t, tests_t, uitests_t] + ([watchwidgets_t] if WITH_WATCH else []) + mac_targets},
    "Project object")

# ---------- write pbxproj ----------
order = ["PBXBuildFile", "PBXContainerItemProxy", "PBXCopyFilesBuildPhase", "PBXFileReference",
         "PBXFileSystemSynchronizedRootGroup", "PBXFrameworksBuildPhase", "PBXGroup", "PBXNativeTarget",
         "PBXProject", "PBXResourcesBuildPhase", "PBXSourcesBuildPhase", "PBXTargetDependency",
         "XCBuildConfiguration", "XCConfigurationList"]
out = "// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n\tobjectVersion = 77;\n\tobjects = {\n"
for isa in order:
    items = sorted((i, o) for i, o in objs.items() if o[0] == isa)
    if not items:
        continue
    out += f"\n/* Begin {isa} section */\n"
    for i, (_, body, comment) in items:
        c = f" /* {comment} */" if comment else ""
        out += f"\t\t{i}{c} = " + fmt(body, 2).replace("\n", "\n") + ";\n"
    out += f"/* End {isa} section */\n"
out += f"\t}};\n\trootObject = {project_id} /* Project object */;\n}}\n"

xp = os.path.join(ROOT, "Contrail.xcodeproj")
os.makedirs(os.path.join(xp, "project.xcworkspace"), exist_ok=True)
os.makedirs(os.path.join(xp, "xcshareddata", "xcschemes"), exist_ok=True)
open(os.path.join(xp, "project.pbxproj"), "w").write(out)
open(os.path.join(xp, "project.xcworkspace", "contents.xcworkspacedata"), "w").write(
    '<?xml version="1.0" encoding="UTF-8"?>\n<Workspace\n   version = "1.0">\n   <FileRef\n      location = "self:">\n   </FileRef>\n</Workspace>\n')


def scheme(name, target, product_file, tests=(), storekit=None):
    """`tests`: (blueprint id, bundle name, parallelizable) for each test bundle the scheme's Test action runs.
    `storekit`: a StoreKit configuration file (path from the project folder) for the Run action."""
    def bref(ident, bname, blueprint):
        return (f'<BuildableReference\n               BuildableIdentifier = "primary"\n'
                f'               BlueprintIdentifier = "{ident}"\n'
                f'               BuildableName = "{bname}"\n               BlueprintName = "{blueprint}"\n'
                f'               ReferencedContainer = "container:Contrail.xcodeproj">\n            </BuildableReference>')
    br = bref(target, product_file, name)
    test_entry = "".join(f'''
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "NO"
            buildForProfiling = "NO"
            buildForArchiving = "NO"
            buildForAnalyzing = "NO">
            {bref(t, n + ".xctest", n)}
         </BuildActionEntry>''' for t, n, _ in tests)
    testables = ""
    if tests:
        rows = "".join(f'''
         <TestableReference
            skipped = "NO"
            parallelizable = "{'YES' if par else 'NO'}">
            {bref(t, n + ".xctest", n)}
         </TestableReference>''' for t, n, par in tests)
        testables = f'''
      <Testables>{rows}
      </Testables>
   '''
    # Xcode reads this path from inside the project bundle, two folders down.
    storekit_ref = f'''
      <StoreKitConfigurationFileReference
         identifier = "../../{storekit}">
      </StoreKitConfigurationFileReference>''' if storekit else ""
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            {br}
         </BuildActionEntry>{test_entry}
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES"
      screenCaptureFormat = "screenshots">{testables}
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         {br}
      </BuildableProductRunnable>{storekit_ref}
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         {br}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
'''


sd = os.path.join(xp, "xcshareddata", "xcschemes")
# UI tests launch the app over and over, so they don't run in parallel simulator clones.
open(os.path.join(sd, "Contrail.xcscheme"), "w").write(scheme("Contrail", app_t, "Contrail.app",
                                                             tests=[(tests_t, "ContrailTests", True),
                                                                    (uitests_t, "ContrailUITests", False)],
                                                             storekit="Config/ContrailPremium.storekit"))
open(os.path.join(sd, "ContrailWatch.xcscheme"), "w").write(scheme("ContrailWatch", watch_t, "ContrailWatch.app"))
if WITH_MAC:
    open(os.path.join(sd, "ContrailMac.xcscheme"), "w").write(
        scheme("ContrailMac", mac_t, "ContrailMac.app", tests=[(mactests_t, "ContrailMacTests", True)]))
print("wrote", xp, "(with watch)" if WITH_WATCH else "(default, watch not embedded)", *(["(with Mac)"] if WITH_MAC else []))
if FREE_ID:
    print("free Apple ID signing:", "no entitlements (no App Group)" if NO_GROUP else APP_ENTITLEMENTS)
