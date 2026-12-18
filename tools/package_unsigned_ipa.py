#!/usr/bin/env python3
"""Package a TrollStore/unsigned IPA and verify its iCloud entitlements.

The self-signed TrollStore package keeps bundle id com.baili.yy, but embeds the
mtsk iCloud entitlements in the main binary exactly like the Plus package. A
plain re-sign by AltStore/Sideloadly strips those entitlements; the app then
reports iCloud as unavailable at runtime.

Info.plist is adjusted on the archived .app before signing (if signing is
requested), because modifying a plist after signing invalidates the signature.
"""

import argparse
from fnmatch import fnmatchcase
import os
from pathlib import Path
import plistlib
import stat
import struct
import subprocess
import tempfile
import zipfile

from verify_icloud_entitlements import verify_ipa


APP = "Payload/mtsk.app/"
REMOVED_KEYS = ("NSSupportsLiveActivities",)
EXCLUDED_ASSETS = ("VideoPlaybackFixture.mp4", "builtin-comic-*.jpg", "builtin-novel.txt",
                   "sample_*_source.json", "sample_*_source.xbs")


def xcconfig_value(key):
    config = Path(__file__).resolve().parent.parent / "Config" / "Version.xcconfig"
    if not config.is_file():
        return None
    for line in config.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped.startswith(key + " ="):
            return stripped.split("=", 1)[1].strip()
    return None


def prepare_app(app):
    """Apply the only plist edits that used to happen while zipping, before signing."""
    info_path = app / "Info.plist"
    data = info_path.read_bytes()
    info = plistlib.loads(data)
    for key in REMOVED_KEYS:
        info.pop(key, None)
    scenes = info.get("UIApplicationSceneManifest", {}).get("UISceneConfigurations", {})
    scenes.pop("CPTemplateApplicationSceneSessionRoleApplication", None)
    fmt = plistlib.FMT_BINARY if data.startswith(b"bplist00") else plistlib.FMT_XML
    info_path.write_bytes(plistlib.dumps(info, fmt=fmt, sort_keys=False))


def sign_app(app, entitlements, container, team_id, application_identifier):
    entitlements = Path(entitlements)
    if not entitlements.is_file():
        raise ValueError(f"entitlements file does not exist: {entitlements}")
    with entitlements.open("rb") as source:
        values = plistlib.load(source)
    if not isinstance(values, dict):
        raise ValueError("entitlements file is not a dictionary")
    if container:
        values["com.apple.developer.icloud-container-identifiers"] = [container]
        values["com.apple.developer.ubiquity-container-identifiers"] = [container]
    if team_id:
        values["com.apple.developer.team-identifier"] = team_id
    if application_identifier:
        values["application-identifier"] = application_identifier
    with tempfile.NamedTemporaryFile("wb", suffix=".plist", delete=False) as rendered:
        rendered.write(plistlib.dumps(values))
        rendered_path = rendered.name
    try:
        result = subprocess.run(
            ["/usr/bin/codesign", "--force", "--deep", "--sign", "-", "--timestamp=none",
             "--entitlements", rendered_path, str(app)],
            capture_output=True, text=True,
        )
        if result.returncode != 0:
            raise ValueError(f"codesign failed: {result.stderr.strip() or result.stdout.strip()}")
    finally:
        Path(rendered_path).unlink(missing_ok=True)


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
        else:
            ipa.write(path, name)


def verify(output, require_icloud, container, team_id, application_identifier):
    with zipfile.ZipFile(output) as ipa:
        bad = ipa.testzip()
        if bad:
            raise ValueError(f"Corrupt IPA member: {bad}")
        for name in ipa.namelist():
            if (name.startswith(APP + "PlugIns/")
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
                # LC_CODE_SIGNATURE is expected when --sign-entitlements was used.
                offset += length
    if require_icloud:
        verify_ipa(output, container, team_id, application_identifier)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--output-dir", type=Path, default=Path("build"))
    parser.add_argument("--sign-entitlements", type=Path,
                        help="ad-hoc sign the app with this entitlements plist before packaging")
    parser.add_argument("--container", help="expected iCloud container (defaults to Config/Version.xcconfig)")
    parser.add_argument("--team-id", help="expected team identifier (defaults to Config/Version.xcconfig)")
    parser.add_argument("--application-identifier",
                        help="expected application-identifier (defaults to Config/Version.xcconfig)")
    args = parser.parse_args()
    output = args.output_dir / "mtsk-unsigned.ipa"
    output.parent.mkdir(parents=True, exist_ok=True)
    container = args.container or xcconfig_value("MTSK_ICLOUD_CONTAINER_ID")
    team_id = args.team_id or xcconfig_value("MTSK_ICLOUD_TEAM_ID")
    application_identifier = args.application_identifier or xcconfig_value("MTSK_ICLOUD_APPLICATION_IDENTIFIER")

    prepare_app(args.app)
    if args.sign_entitlements:
        sign_app(args.app, args.sign_entitlements, container, team_id, application_identifier)

    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as ipa:
        ipa.write(args.app.parent, "Payload/")
        ipa.write(args.app, APP)
        add_directory(ipa, args.app, APP)
    verify(output, bool(args.sign_entitlements), container, team_id, application_identifier)
    state = "ad-hoc signed with entitlements" if args.sign_entitlements else "unsigned"
    print(f"Verified {output}: iOS 16.0, ARM64, {state}, no extensions ({output.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
