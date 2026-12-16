#!/usr/bin/env python3
"""Validate Pro build settings and reject preview archives in the App Store export flow."""

import argparse
import os
from pathlib import Path
import plistlib
import shlex
import sys

MARKERS = {
    "app-store": b"MTSK_STOREKIT_PURCHASE_ONLY_V1",
    "testflight": b"MTSK_TESTFLIGHT_PRO_PREVIEW_V1",
    "self-signed": b"MTSK_SELF_SIGNED_FULL_ACCESS_V1",
}


def validate_build(env):
    configuration = env.get("CONFIGURATION", "")
    expected = {"Debug": "development", "Release": "app-store", "TestFlight": "testflight", "SelfSigned": "self-signed"}
    if configuration not in expected:
        raise ValueError(f"Unsupported Pro build configuration: {configuration}")
    preview = configuration == "TestFlight"
    conditions = shlex.split(env.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", ""))
    flags = shlex.split(env.get("OTHER_SWIFT_FLAGS", ""))
    definitions = set(conditions)
    for index, flag in enumerate(flags):
        if flag == "-D" and index + 1 < len(flags):
            definitions.add(flags[index + 1])
        elif flag.startswith("-D"):
            definitions.add(flag[2:])
    if ("TESTFLIGHT_PRO" in definitions) != preview:
        raise ValueError("TESTFLIGHT_PRO must be enabled only for the TestFlight configuration")
    if ("SELF_SIGNED_FULL_ACCESS" in definitions) != (configuration == "SelfSigned"):
        raise ValueError("SELF_SIGNED_FULL_ACCESS must be enabled only for SelfSigned")
    if env.get("MTSK_BUILD_CHANNEL") != expected[configuration]:
        raise ValueError("MTSK_BUILD_CHANNEL does not match the archive configuration")
    if env.get("MTSK_TESTFLIGHT_PRO") != ("YES" if preview else "NO"):
        raise ValueError("MTSK_TESTFLIGHT_PRO does not match the compiled entitlement policy")


def validate_archive(path, channel):
    path = Path(path)
    if path.suffix == ".xcarchive":
        with (path / "Info.plist").open("rb") as source:
            archive = plistlib.load(source)
        relative = archive["ApplicationProperties"]["ApplicationPath"]
        products = (path / "Products").resolve()
        app = (products / relative).resolve()
        if not app.is_relative_to(products):
            raise ValueError("Archive application path escapes Products")
    else:
        app = path.resolve()
    if app.suffix != ".app" or not app.is_dir():
        raise ValueError("Expected an .app bundle or .xcarchive")
    with (app / "Info.plist").open("rb") as source:
        info = plistlib.load(source)
    expected_id = "com.baili.yy" if channel == "self-signed" else "com.mantou.mtsk"
    if info.get("CFBundleIdentifier") != expected_id:
        raise ValueError("Unexpected application bundle identifier")
    if info.get("MTSKBuildChannel") != channel:
        raise ValueError(f"Archive is not a {channel} build; refusing export")
    if info.get("MTSKTestFlightPro") != ("YES" if channel == "testflight" else "NO"):
        raise ValueError("Archive Pro preview marker does not match the requested channel")
    name = info.get("CFBundleExecutable", "")
    if not name or Path(name).name != name:
        raise ValueError("Invalid executable name")
    executable = (app / name).resolve()
    if not executable.is_relative_to(app):
        raise ValueError("Executable escapes the app bundle")
    binary = executable.read_bytes()
    if MARKERS[channel] not in binary:
        raise ValueError("Compiled Pro policy marker is missing or inconsistent with Info.plist")
    if any(marker in binary for other, marker in MARKERS.items() if other != channel):
        raise ValueError("Executable contains the other channel's Pro policy marker")
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="operation", required=True)
    sub.add_parser("build")
    archive = sub.add_parser("archive")
    archive.add_argument("path", type=Path)
    archive.add_argument("--channel", choices=MARKERS, default="app-store")
    args = parser.parse_args()
    try:
        if args.operation == "build":
            validate_build(os.environ)
            print("Pro build policy matches configuration")
        else:
            app = validate_archive(args.path, args.channel)
            print(f"Verified {args.channel} Pro policy: {app}")
    except (ValueError, OSError, KeyError, plistlib.InvalidFileException) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
