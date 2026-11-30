#!/usr/bin/env python3
"""Check unsigned Lingxi IPA packaging before sideload signing. Never extracts a ZIP.

This validates bundle structure and offline resources, not certificate validity,
provisioning entitlements or whether a particular device accepts the signature.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path, PurePosixPath
import plistlib
import sys
import zipfile


class PackageError(ValueError):
    pass


def verify_ipa(path: Path) -> dict:
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        names = [entry.filename for entry in entries]
        if len(names) != len(set(names)):
            raise PackageError("Duplicate archive entries")
        for name in names:
            parts = PurePosixPath(name).parts
            if name.startswith("/") or "\\" in name or ":" in name or ".." in parts:
                raise PackageError(f"Invalid archive path: {name}")

        apps = {"/".join(PurePosixPath(name).parts[:2]) + "/" for name in names
                if len(PurePosixPath(name).parts) >= 3
                and PurePosixPath(name).parts[0] == "Payload"
                and PurePosixPath(name).parts[1].endswith(".app")}
        if len(apps) != 1:
            raise PackageError("Expected exactly one application in Payload")
        app = apps.pop()
        extensions = set()
        for name in names:
            parts = PurePosixPath(name).parts
            for index, part in enumerate(parts):
                if part.endswith(".appex"):
                    extensions.add("/".join(parts[:index + 1]) + "/")
        if len(extensions) != 1:
            raise PackageError("Expected one keyboard extension; additional extensions require extra App IDs")
        keyboard = extensions.pop()
        if not keyboard.startswith(app + "PlugIns/"):
            raise PackageError("Keyboard must be embedded in the app's PlugIns directory")

        def read_small(name: str, limit: int = 1024 * 1024) -> bytes:
            try:
                info = archive.getinfo(name)
            except KeyError as exc:
                raise PackageError(f"Missing required file: {name}") from exc
            if info.file_size <= 0 or info.file_size > limit:
                raise PackageError(f"Invalid file size: {name}")
            return archive.read(info)

        def read_plist(prefix: str) -> dict:
            data = read_small(prefix + "Info.plist")
            try:
                value = plistlib.loads(data)
            except plistlib.InvalidFileException as exc:
                raise PackageError(f"Invalid Info.plist: {prefix}") from exc
            if not isinstance(value, dict):
                raise PackageError(f"Info.plist is not a dictionary: {prefix}")
            return value

        main_info = read_plist(app)
        extension_info = read_plist(keyboard)
        main_id = main_info.get("CFBundleIdentifier", "")
        keyboard_id = extension_info.get("CFBundleIdentifier", "")
        if not main_id or keyboard_id != main_id + ".keyboard":
            raise PackageError("Keyboard bundle identifier must match the host app plus .keyboard")
        for key in ("CFBundleShortVersionString", "CFBundleVersion"):
            if not main_info.get(key) or main_info.get(key) != extension_info.get(key):
                raise PackageError(f"App and keyboard must use the same {key}")
        for prefix, info in ((app, main_info), (keyboard, extension_info)):
            try:
                minimum = tuple(int(part) for part in str(info["MinimumOSVersion"]).split("."))
            except (KeyError, ValueError) as exc:
                raise PackageError(f"Missing or invalid MinimumOSVersion: {prefix}") from exc
            if not 1 <= len(minimum) <= 3 or any(part < 0 for part in minimum):
                raise PackageError(f"Invalid MinimumOSVersion: {prefix}")
            minimum = minimum + (0,) * (3 - len(minimum))
            if minimum > (16, 0, 0):
                raise PackageError(f"MinimumOSVersion exceeds iOS 16.0: {prefix}")
            executable = info.get("CFBundleExecutable", "")
            if not executable or "/" in executable or "\\" in executable:
                raise PackageError(f"Missing or invalid executable name: {prefix}")
            try:
                with archive.open(prefix + executable) as stream:
                    magic = stream.read(4)
            except KeyError as exc:
                raise PackageError(f"Missing executable: {prefix + executable}") from exc
            if magic not in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"):
                raise PackageError(f"Executable is not a supported Mach-O binary: {prefix + executable}")

        extension = extension_info.get("NSExtension", {})
        if extension.get("NSExtensionPointIdentifier") != "com.apple.keyboard-service":
            raise PackageError("Embedded extension is not a keyboard service")
        principal = extension.get("NSExtensionPrincipalClass", "")
        if not principal.endswith(".KeyboardViewController"):
            raise PackageError("Keyboard principal class is missing")
        attributes = extension.get("NSExtensionAttributes", {})
        if not attributes.get("IsASCIICapable") or not attributes.get("RequestsOpenAccess"):
            raise PackageError("Keyboard capability declarations are missing")
        schemes = [scheme for item in main_info.get("CFBundleURLTypes", [])
                   for scheme in item.get("CFBundleURLSchemes", [])]
        if "lingxi" not in schemes:
            raise PackageError("Missing lingxi callback URL scheme")
        try:
            with archive.open(keyboard + "pinyin.sqlite") as stream:
                if stream.read(16) != b"SQLite format 3\x00":
                    raise PackageError("pinyin.sqlite has no SQLite header")
        except KeyError as exc:
            raise PackageError("Missing keyboard resource: pinyin.sqlite") from exc
        read_small(keyboard + "supplement_lexicon.tsv", limit=32 * 1024 * 1024)

        return {
            "status": "ok",
            "app_bundle_id": main_id,
            "keyboard_bundle_id": keyboard_id,
            "app_id_count": 2,
            "version": main_info["CFBundleShortVersionString"],
            "build": main_info["CFBundleVersion"],
            "offline_resources_present": True,
            "signature_verified": False,
        }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    args = parser.parse_args()
    try:
        report = verify_ipa(args.ipa)
    except (OSError, ValueError, zipfile.BadZipFile, RuntimeError) as exc:
        print(f"IPA verification failed: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(report, ensure_ascii=True, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
