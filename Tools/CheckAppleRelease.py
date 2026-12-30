"""Read-only checks for Zeroria's local Release products and Xcode archives.

Use the original bundle ID. An unsigned iOS archive is useful for inspecting
the payload, but these checks do not establish distribution eligibility.
"""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
BUNDLE = "com.wjnocal.novelreader"
PLATFORMS = {
    "ios": ("iPhoneOS", "IOS", [1, 2]),
    "sim": ("iPhoneSimulator", "IOSSIMULATOR", [1, 2]),
    "mac": ("MacOSX", "MACCATALYST", [2]),
}


def require(condition, description):
    if not condition:
        raise ValueError(description)


def command(*args):
    result = subprocess.run(args, capture_output=True, text=True, check=False)
    require(result.returncode == 0, f"{args[0]} failed with exit code {result.returncode}")
    return result.stdout


def dimensions(image):
    # Xcode's iOS PNGs may start with a CgBI chunk before the normal IHDR.
    details = command("sips", "-g", "pixelWidth", "-g", "pixelHeight", image)
    values = dict(re.findall(r"pixel(Width|Height):\s*(\d+)", details))
    return int(values["Width"]), int(values["Height"])


def check_resources(resources, mac):
    originals = ROOT / "NovelReader" / "Resources"
    for name in ("QidianBoardScript.txt", "QidianBoards.json", "online_sources.json", "source_versions.json"):
        require((resources / name).read_bytes() == (originals / name).read_bytes(), f"resource mismatch: {name}")
    for name in ("River.png", "Jackets.png"):
        require(dimensions(resources / name) == dimensions(originals / name), f"image size changed: {name}")
    require((resources / "Assets.car").stat().st_size > 0, "missing asset catalog")
    if mac:
        require((resources / "AppIcon.icns").read_bytes()[:4] == b"icns", "invalid Mac icon")
    else:
        for icon, size in (("AppIcon60x60@2x.png", 120), ("AppIcon76x76@2x~ipad.png", 152)):
            require(dimensions(resources / icon) == (size, size), f"invalid icon: {icon}")


def check_metadata(info, kind, version, build):
    platform, _, devices = PLATFORMS[kind]
    expected = {
        "CFBundleIdentifier": BUNDLE,
        "CFBundleExecutable": "NovelReader",
        "CFBundleDisplayName": "Zeroria",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "CFBundleSupportedPlatforms": [platform],
        "UIDeviceFamily": devices,
    }
    if kind == "mac":
        expected.update(LSMinimumSystemVersion="14.0", CFBundleIconFile="AppIcon",
                        LSApplicationCategoryType="public.app-category.books")
    else:
        expected["MinimumOSVersion"] = "17.0"
        for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
            require(info[key]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon", f"missing {key}")
    for key, value in expected.items():
        require(info.get(key) == value, f"unexpected {key}")
    require(info["UIApplicationSceneManifest"]["UIApplicationSupportsMultipleScenes"], "multi-window disabled")
    require("processing" in info["UIBackgroundModes"], "background processing disabled")
    tasks = {BUNDLE + "." + s for s in ("online-download", "manga-updates", "download.*")}
    require(set(info["BGTaskSchedulerPermittedIdentifiers"]) == tasks, "background task IDs changed")
    types = {t for d in info["CFBundleDocumentTypes"] for t in d.get("LSItemContentTypes", [])}
    require({"public.plain-text", "org.idpf.epub-container", "com.wjnocal.cbz", "public.zip-archive"} <= types,
            "incomplete document support")


def uuids(path):
    values = re.findall(r"UUID:\s+([\da-fA-F-]+) \((\w+)\)", command("xcrun", "dwarfdump", "--uuid", path))
    return {arch: value for value, arch in values}


def check_binary(executable, kind, archive):
    arches = set(command("xcrun", "lipo", "-archs", executable).split())
    expected = {"arm64"} if kind == "ios" else {"arm64", "x86_64"}
    require(arches == expected, "unexpected architecture set")
    for arch in sorted(arches):
        details = command("xcrun", "vtool", "-arch", arch, "-show-build", executable)
        require(re.search(r"\bplatform\s+" + PLATFORMS[kind][1] + r"\b", details), f"wrong platform for {arch}")
        require(re.search(r"\bminos\s+17\.0\b", details), f"wrong minimum OS for {arch}")
    binary = executable.read_bytes()
    for marker in (b"-ReaderUITest", b"-GuideChanges", b"-LongPagedFixture", b"PARITY_METRICS"):
        require(marker not in binary, "test marker in executable")
    if archive:
        require(b"/Users/" not in binary, "local build path in archived executable")
        symbols = archive / "dSYMs" / "NovelReader.app.dSYM"
        ids = uuids(executable)
        require(set(ids) == arches and ids == uuids(symbols), "missing or mismatched dSYM")
    return arches


def check_signature(app, kind, archive):
    if kind == "ios" and not (app / "_CodeSignature").exists():
        # An incomplete signed app must not pass as a deliberate unsigned build.
        details = command("xcrun", "otool", "-l", app / "NovelReader")
        require("LC_CODE_SIGNATURE" not in details and not (app / "embedded.mobileprovision").exists(),
                "incomplete iOS signature")
        return "unsigned device payload"
    command("codesign", "--verify", "--deep", "--strict", app)
    if kind == "mac":
        # Recent Xcode versions can emit DER-only entitlements. Read the
        # decoded key/value pairs instead of assuming an XML blob is present.
        output = command("codesign", "-d", "--entitlements", "-", app)
        enabled = set(re.findall(r"\[Key\]\s+(\S+)\s+\[Value\]\s+\[Bool\]\s+true", output))
        for capability in ("app-sandbox", "network.client", "files.user-selected.read-write"):
            require("com.apple.security." + capability in enabled, f"missing Mac entitlement: {capability}")
        if "com.apple.security.get-task-allow" in enabled:
            require(not archive, "Mac archive permits debugger attachment")
            return "local signature valid, debugger attachment allowed"
    return "local signature valid"


def verify(path, kind, version, build):
    archive = path if path.suffix == ".xcarchive" else None
    app = archive / "Products/Applications/NovelReader.app" if archive else path
    require(app.is_dir() and app.suffix == ".app", f"{kind}: expected an app or archive")
    mac = kind == "mac"
    base = app / "Contents" if mac else app
    resources = base / "Resources" if mac else base
    executable = base / "MacOS/NovelReader" if mac else base / "NovelReader"
    info = plistlib.loads((base / "Info.plist").read_bytes())
    check_metadata(info, kind, version, build)
    check_resources(resources, mac)
    for item in app.rglob("*"):
        require(not item.name.lower().endswith((".xctest", ".xctestrun", ".debug.dylib", "__preview.dylib",
                                                ".p12", ".p8", ".pem", ".key", ".xcresult")),
                "unexpected test or key file")
    arches = check_binary(executable, kind, archive)
    if archive:
        properties = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
        require(properties["ApplicationPath"] == "Applications/NovelReader.app", "archive application path mismatch")
        require(set(properties["Architectures"]) == arches, "archive architecture mismatch")
        for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"):
            require(properties[key] == info[key], f"archive mismatch: {key}")
    arch = "+".join(sorted(arches))
    signature = check_signature(app, kind, archive)
    return f"{kind} {version} ({build}) {arch}, {signature}" + (", dSYM matched" if archive else "")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    for kind in PLATFORMS:
        parser.add_argument("--" + kind, type=Path, metavar="APP_OR_XCARCHIVE")
    args = parser.parse_args()
    selected = [kind for kind in PLATFORMS if getattr(args, kind)]
    if not selected:
        parser.error("select at least one of --ios, --sim or --mac")
    failed = False
    for kind in selected:
        try:
            print(verify(getattr(args, kind), kind, args.version, args.build))
        except (KeyError, OSError, ValueError, plistlib.InvalidFileException) as error:
            print(f"{kind} check failed: {error}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
