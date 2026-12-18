#!/usr/bin/env python3
"""Verify the main app binary carries the four iCloud entitlements.

TrollStore installs the binary's code-signature entitlements without a
provisioning profile. AltStore/Sideloadly re-signing strips them, and the app
then reports iCloud as unavailable at runtime. This script makes a missing
entitlement a build error instead of a silent downgrade.

It parses the Mach-O LC_CODE_SIGNATURE blob directly, so it also works when the
archive was ad-hoc signed on a macOS runner and no `codesign` binary is wanted.
"""

import argparse
import plistlib
import struct
import sys
import zipfile
from pathlib import Path


LC_CODE_SIGNATURE = 0x1D
CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xFADE7171
CSSLOT_ENTITLEMENTS = 5

ICLOUD_CONTAINER_KEYS = "com.apple.developer.icloud-container-identifiers"
ICLOUD_UBIQUITY_KEYS = "com.apple.developer.ubiquity-container-identifiers"
ICLOUD_SERVICES_KEY = "com.apple.developer.icloud-services"
ICLOUD_ENVIRONMENT_KEY = "com.apple.developer.icloud-container-environment"


def macho_entitlements(data):
    """Return the XML entitlements dictionary from a thin 64-bit little-endian Mach-O."""
    if len(data) < 32:
        raise ValueError("main binary is too small to be a Mach-O executable")
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != 0xFEEDFACF:
        raise ValueError("expected a 64-bit little-endian Mach-O main binary")

    command_count = struct.unpack_from("<I", data, 16)[0]
    command_size = struct.unpack_from("<I", data, 20)[0]
    offset = 32
    end = min(len(data), 32 + command_size)
    signature = None
    for _ in range(command_count):
        if offset + 8 > end:
            break
        command, size = struct.unpack_from("<II", data, offset)
        if size < 8:
            raise ValueError("invalid Mach-O load command")
        if command == LC_CODE_SIGNATURE:
            if offset + 16 > end:
                raise ValueError("truncated LC_CODE_SIGNATURE")
            signature = struct.unpack_from("<II", data, offset + 8)
            break
        offset += size

    if signature is None:
        raise ValueError("main binary has no code signature; iCloud entitlements are missing")

    data_offset, data_size = signature
    blob = data[data_offset:data_offset + data_size]
    if len(blob) < 12:
        raise ValueError("truncated code-signature blob")
    blob_magic, blob_length, count = struct.unpack_from(">III", blob, 0)
    if blob_magic != CSMAGIC_EMBEDDED_SIGNATURE or blob_length > len(blob):
        raise ValueError("unexpected code-signature superblob")

    for index in range(count):
        slot_type, slot_offset = struct.unpack_from(">II", blob, 12 + index * 8)
        if slot_type != CSSLOT_ENTITLEMENTS:
            continue
        if slot_offset + 8 > len(blob):
            raise ValueError("truncated entitlements slot")
        entitlements_magic, entitlements_length = struct.unpack_from(">II", blob, slot_offset)
        if entitlements_magic != CSMAGIC_EMBEDDED_ENTITLEMENTS or entitlements_length < 8:
            raise ValueError("unexpected entitlements blob")
        payload = blob[slot_offset + 8:slot_offset + entitlements_length].rstrip(b"\x00")
        return plistlib.loads(payload)
    raise ValueError("code signature has no entitlements blob")


def app_from_path(path):
    path = Path(path)
    if path.suffix == ".xcarchive":
        with (path / "Info.plist").open("rb") as source:
            archive = plistlib.load(source)
        relative = archive["ApplicationProperties"]["ApplicationPath"]
        products = (path / "Products").resolve()
        app = (products / relative).resolve()
        if not app.is_relative_to(products):
            raise ValueError("archive application path escapes Products")
        return app
    return path


def read_app_info(app):
    with (app / "Info.plist").open("rb") as source:
        return plistlib.load(source)


def read_app_binary(app, info):
    name = info.get("CFBundleExecutable", "")
    if not name or Path(name).name != name:
        raise ValueError("invalid CFBundleExecutable")
    return (app / name).read_bytes()


def validate_entitlements(entitlements, container, team_id, application_identifier):
    if not isinstance(entitlements, dict):
        raise ValueError("entitlements are not a dictionary")

    containers = entitlements.get(ICLOUD_CONTAINER_KEYS) or []
    if container not in containers:
        raise ValueError(f"{ICLOUD_CONTAINER_KEYS} does not contain {container}")
    ubiquity = entitlements.get(ICLOUD_UBIQUITY_KEYS) or []
    if container not in ubiquity:
        raise ValueError(f"{ICLOUD_UBIQUITY_KEYS} does not contain {container}")
    services = set(entitlements.get(ICLOUD_SERVICES_KEY) or [])
    missing_services = {"CloudKit", "CloudDocuments"} - services
    if missing_services:
        raise ValueError(f"{ICLOUD_SERVICES_KEY} is missing {sorted(missing_services)}")
    environment = entitlements.get(ICLOUD_ENVIRONMENT_KEY)
    if not environment:
        raise ValueError(f"{ICLOUD_ENVIRONMENT_KEY} is missing")
    if team_id:
        actual_team = entitlements.get("com.apple.developer.team-identifier")
        if actual_team != team_id:
            raise ValueError(f"team identifier is {actual_team!r}, expected {team_id!r}")
    if application_identifier:
        actual_application = entitlements.get("application-identifier")
        if actual_application != application_identifier:
            raise ValueError(
                f"application-identifier is {actual_application!r}, expected {application_identifier!r}"
            )
    return entitlements


def verify_app(path, container=None, team_id=None, application_identifier=None):
    app = app_from_path(path)
    if app.suffix != ".app" or not app.is_dir():
        raise ValueError("expected an .app bundle or .xcarchive")
    info = read_app_info(app)
    declared = info.get("NSUbiquitousContainers") or {}
    info_container = info.get("MTSKICloudContainerIdentifier") or ""
    expected_container = container or info_container
    if expected_container and not expected_container.startswith("$(") and info_container and not info_container.startswith("$("):
        if info_container != expected_container:
            raise ValueError(f"Info.plist container {info_container!r} does not match {expected_container!r}")
    if (not expected_container or expected_container.startswith("$(")) and len(declared) == 1:
        expected_container = next(iter(declared))
    if not expected_container or expected_container.startswith("$("):
        raise ValueError("Info.plist has no concrete MTSKICloudContainerIdentifier")
    if expected_container not in declared:
        raise ValueError(f"Info.plist NSUbiquitousContainers does not declare {expected_container}")
    entitlements = macho_entitlements(read_app_binary(app, info))
    validate_entitlements(entitlements, expected_container, team_id, application_identifier)
    return expected_container


def verify_ipa(path, container=None, team_id=None, application_identifier=None):
    path = Path(path)
    with zipfile.ZipFile(path) as ipa:
        app_dirs = sorted({name.split("/")[1] for name in ipa.namelist()
                           if name.startswith("Payload/") and name.count("/") >= 2 and name.split("/")[1].endswith(".app")})
        if len(app_dirs) != 1:
            raise ValueError("IPA must contain exactly one app bundle")
        app = "Payload/" + app_dirs[0]
        info = plistlib.loads(ipa.read(app + "/Info.plist"))
        declared = info.get("NSUbiquitousContainers") or {}
        info_container = info.get("MTSKICloudContainerIdentifier") or ""
        expected_container = container or info_container
        if expected_container and not expected_container.startswith("$(") and info_container and not info_container.startswith("$("):
            if info_container != expected_container:
                raise ValueError(f"Info.plist container {info_container!r} does not match {expected_container!r}")
        if (not expected_container or expected_container.startswith("$(")) and len(declared) == 1:
            expected_container = next(iter(declared))
        if not expected_container or expected_container.startswith("$("):
            raise ValueError("Info.plist has no concrete MTSKICloudContainerIdentifier")
        if expected_container not in declared:
            raise ValueError(f"Info.plist NSUbiquitousContainers does not declare {expected_container}")
        executable = info.get("CFBundleExecutable", "")
        if not executable or Path(executable).name != executable:
            raise ValueError("invalid CFBundleExecutable")
        entitlements = macho_entitlements(ipa.read(app + "/" + executable))
        validate_entitlements(entitlements, expected_container, team_id, application_identifier)
    return expected_container


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help=".app, .xcarchive or .ipa")
    parser.add_argument("--container", help="expected iCloud container identifier")
    parser.add_argument("--team-id")
    parser.add_argument("--application-identifier")
    args = parser.parse_args()
    try:
        if args.path.suffix == ".ipa":
            container = verify_ipa(args.path, args.container, args.team_id, args.application_identifier)
        else:
            container = verify_app(args.path, args.container, args.team_id, args.application_identifier)
        print(f"Verified iCloud entitlements: {container}")
    except (ValueError, OSError, KeyError, plistlib.InvalidFileException, zipfile.BadZipFile) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
