#!/usr/bin/env python3
"""Build a single extension-free IPA without modifying the archived app."""

import argparse
from fnmatch import fnmatchcase
import os
from pathlib import Path
import plistlib
import stat
import struct
import zipfile


APP = "Payload/mtsk.app/"
REMOVED_KEYS = ("NSUbiquitousContainers", "NSSupportsLiveActivities")
EXCLUDED_ASSETS = ("VideoPlaybackFixture.mp4", "builtin-comic-*.jpg", "builtin-novel.txt",
                   "sample_*_source.json", "sample_*_source.xbs")


def add_directory(ipa, directory, prefix):
    for path in sorted(directory.iterdir()):
        if prefix == APP and path.name == "PlugIns":
            continue
        if any(fnmatchcase(path.name, pattern) for pattern in EXCLUDED_ASSETS):
            continue
        name = prefix + path.name
        if path.is_symlink():
            # ZipFile.write follows symlinks. Store the target text and Unix link mode instead.
            link = zipfile.ZipInfo(name)
            link.create_system = 3
            link.external_attr = path.lstat().st_mode << 16
            ipa.writestr(link, os.fsencode(os.readlink(path)))
        elif path.is_dir():
            ipa.write(path, name + "/")
            add_directory(ipa, path, name + "/")
        elif name == APP + "Info.plist":
            data = path.read_bytes()
            info = plistlib.loads(data)
            for key in REMOVED_KEYS:
                info.pop(key, None)
            scenes = info.get("UIApplicationSceneManifest", {}).get("UISceneConfigurations", {})
            scenes.pop("CPTemplateApplicationSceneSessionRoleApplication", None)
            fmt = plistlib.FMT_BINARY if data.startswith(b"bplist00") else plistlib.FMT_XML
            ipa.writestr(zipfile.ZipInfo.from_file(path, name),
                         plistlib.dumps(info, fmt=fmt, sort_keys=False),
                         compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
        else:
            ipa.write(path, name)


def verify(output):
    with zipfile.ZipFile(output) as ipa:
        bad = ipa.testzip()
        if bad:
            raise ValueError(f"Corrupt IPA member: {bad}")
        for name in ipa.namelist():
            if (name.startswith((APP + "PlugIns/", APP + "_CodeSignature/"))
                    or name == APP + "embedded.mobileprovision"
                    or any(fnmatchcase(Path(name).name, pattern) for pattern in EXCLUDED_ASSETS)):
                raise ValueError(f"Unexpected IPA member: {name}")
        info = plistlib.loads(ipa.read(APP + "Info.plist"))
        if (info.get("CFBundleIdentifier") != "com.baili.yy"
                or info.get("MinimumOSVersion") != "16.0"
                or info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]
                or info.get("MTSKBuildChannel") != "self-signed"
                or any(key in info for key in REMOVED_KEYS)):
            raise ValueError("Unexpected app identity, deployment target, channel or plist metadata")
        binary = ipa.getinfo(APP + info["CFBundleExecutable"])
        mode = binary.external_attr >> 16
        if not stat.S_ISREG(mode) or not mode & stat.S_IXUSR:
            raise ValueError("Missing executable permissions on the app binary")
        with ipa.open(binary) as stream:
            magic, cpu, _, _, count, size, _, _ = struct.unpack("<8I", stream.read(32))
            if magic != 0xFEEDFACF or cpu != 0x0100000C:
                raise ValueError("Expected a 64-bit ARM Mach-O executable")
            commands = stream.read(size)
            offset = 0
            for _ in range(count):
                command, length = struct.unpack_from("<II", commands, offset)
                if command == 0x1D:  # LC_CODE_SIGNATURE
                    raise ValueError("Expected unsigned app executable")
                offset += length


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--output-dir", type=Path, default=Path("build"))
    args = parser.parse_args()
    output = args.output_dir / "mtsk-unsigned.ipa"
    output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as ipa:
        ipa.write(args.app.parent, "Payload/")
        ipa.write(args.app, APP)
        add_directory(ipa, args.app, APP)
    verify(output)
    print(f"Verified {output}: iOS 16.0, ARM64, unsigned, no extensions ({output.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
