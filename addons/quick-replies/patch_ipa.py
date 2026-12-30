#!/usr/bin/env python3
"""Put QuickReplies.dylib into an app and move the app to your own Apple team.

patch_ipa.py binary <app-binary>
patch_ipa.py ipa <in.ipa> <dylib> <out.ipa> <bundle-id> <name> <team-id> <app-group> <push-server>

The app's machine code is not changed. The dylib is added to the list of libraries
to load, and one imported function is pointed at it. The app, its extensions, keychain
groups and shared folder get your own IDs. The result is unsigned; the entitlements
to sign with are written next to it as <out>.entitlements/<bundle-id>.plist.
"""
import plistlib
import re
import shutil
import struct
import sys
import tempfile
import zipfile
from pathlib import Path

DYLIB = "@executable_path/Frameworks/QuickReplies.dylib"
REDIRECT = {  # imported name -> name exported by QuickReplies.dylib (never longer)
    b"_$s7SwiftUI7AnyViewVyACxcAA0D0RzlufC": b"_hqr_anyview",
}
LC_SEGMENT_64, LC_CHAINED_FIXUPS = 0x19, 0x80000034
LC_DYLIBS = {0xC, 0x80000018, 0x8000001F, 0x80000023}


def patch_binary(data: bytes) -> bytes:
    out = bytearray(data)
    magic, _, _, _, ncmds, size = struct.unpack_from("<6I", out)
    if magic != 0xFEEDFACF:
        raise SystemExit("not a single-architecture 64-bit binary")
    offset, dylibs, first_section, fixups = 32, 0, len(out), None
    for _ in range(ncmds):
        command, length = struct.unpack_from("<II", out, offset)
        if command in LC_DYLIBS:
            dylibs += 1
            if DYLIB.encode() in out[offset:offset + length]:
                raise SystemExit("already patched")
        elif command == LC_SEGMENT_64:
            for i in range(struct.unpack_from("<I", out, offset + 64)[0]):
                start = struct.unpack_from("<I", out, offset + 72 + 80 * i + 48)[0]
                if start:
                    first_section = min(first_section, start)
        elif command == LC_CHAINED_FIXUPS:
            fixups = struct.unpack_from("<I", out, offset + 8)[0]
        elif command == 0x2C and struct.unpack_from("<I", out, offset + 16)[0]:
            raise SystemExit("the app is still encrypted")
        offset += length
    if fixups is None:
        raise SystemExit("no chained fixups")

    path = DYLIB.encode() + b"\0"
    length = (24 + len(path) + 7) & ~7
    if offset + length > first_section or any(out[offset:offset + length]):
        raise SystemExit("no room for another library")
    ordinal = dylibs + 1
    if ordinal > 0xEF:
        raise SystemExit("too many libraries")
    struct.pack_into("<6I", out, offset, 0xC, length, 24, 2, 0x10000, 0x10000)
    out[offset + 24:offset + 24 + len(path)] = path
    struct.pack_into("<II", out, 16, ncmds + 1, size + length)

    _, _, imports, symbols, count, form, _ = struct.unpack_from("<7I", out, fixups)
    if form != 1:
        raise SystemExit(f"unsupported import format {form}")
    found = {}
    entries = [struct.unpack_from("<I", out, fixups + imports + 4 * i)[0] for i in range(count)]
    for i, entry in enumerate(entries):
        start = fixups + symbols + (entry >> 9)
        name = bytes(out[start:out.index(b"\0", start)])
        if name in REDIRECT:
            found[name] = (i, entry, start)
    if b"_$s7SwiftUI7AnyViewVyACxcAA0D0RzlufC" not in found:
        raise SystemExit("the app no longer has the place for the replies row")
    for name, (i, entry, start) in found.items():
        end = start + len(name)
        if any(j != i and start <= fixups + symbols + (other >> 9) <= end for j, other in enumerate(entries)):
            raise SystemExit(f"{name.decode()} shares its name with another import")
        new = REDIRECT[name]
        assert len(new) <= len(name)
        out[start:end] = new.ljust(len(name), b"\0")
        struct.pack_into("<I", out, fixups + imports + 4 * i, (entry & ~0xFF) | ordinal)
    return bytes(out)


def signed_entitlements(data: bytes) -> dict:
    start = data.rindex(b"\xfa\xde\x71\x71")
    return plistlib.loads(data[start + 8:start + struct.unpack_from(">I", data, start + 4)[0]])


def move(value, old_team: str, team: str, old_id: str, bundle: str, old_group: str, group: str):
    """The same setting with your team, bundle ID and App Group in it."""
    if isinstance(value, dict):
        return {k: move(v, old_team, team, old_id, bundle, old_group, group) for k, v in value.items()}
    if isinstance(value, list):
        return [move(v, old_team, team, old_id, bundle, old_group, group) for v in value]
    if not isinstance(value, str):
        return value
    if value == old_group:
        return group
    if value == old_team:
        return team
    prefix, rest = (team + ".", value[len(old_team) + 1:]) if value.startswith(old_team + ".") else ("", value)
    if rest == old_id or rest.startswith(old_id + "."):
        rest = bundle + rest[len(old_id):]
    return prefix + rest


def keychain_groups(bundle: str) -> dict:
    """The app only accepts keychain names with these endings. As App Groups they reach
    the extensions with any signer, while keychain groups get narrowed to each bundle ID."""
    owner = "group." + ".".join(bundle.split(".")[:2])
    main = owner + ".ai.nousresearch.hermes.mobile"
    return {"HMKeychainGroup": main, "NotificationKeychainGroup": main + ".notifications"}


def patch_ipa(source: Path, dylib: Path, target: Path, bundle: str, title: str, team: str, group: str, push: str) -> None:
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise SystemExit("the team ID has 10 letters and digits")
    if not push.startswith("https://"):
        raise SystemExit("the app only accepts an https push server")
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        with zipfile.ZipFile(source) as archive:
            modes = {i.filename: i.external_attr >> 16 for i in archive.infolist()}
            archive.extractall(root)
        app, = (root / "Payload").glob("*.app")
        original = plistlib.loads((app / "Info.plist").read_bytes())
        old_id, old_title = original["CFBundleIdentifier"], original["CFBundleDisplayName"]
        executables, entitlements = set(), {}
        for part in [app, *sorted((app / "PlugIns").glob("*.appex"))]:
            info = plistlib.loads((part / "Info.plist").read_bytes())
            binary = part / info["CFBundleExecutable"]
            executables.add(binary)
            data = binary.read_bytes()
            rights = signed_entitlements(data)
            old_team = rights["com.apple.developer.team-identifier"]
            old_group, = rights["com.apple.security.application-groups"]
            if len(group) != len(old_group):
                raise SystemExit(f"the App Group must have exactly {len(old_group)} characters")
            # The App Group is fixed text in the app: replace it with one of the same length.
            fixed = b"\0" + old_group.encode() + b"\0"
            if data.count(fixed) != 1:
                raise SystemExit(f"{binary.name}: expected the App Group once, found {data.count(fixed)}")
            data = data.replace(fixed, b"\0" + group.encode() + b"\0")
            ids = (old_team, team, old_id, bundle, old_group, group)
            if part == app:
                data = patch_binary(data)
                info["CFBundleName"] = title
                if "HMPushRelayURL" not in info:
                    raise SystemExit("the app no longer reads its push server from Info.plist")
            binary.write_bytes(data)
            info = move(info, *ids)
            info["CFBundleDisplayName"] = info["CFBundleDisplayName"].replace(old_title, title)
            shared = {k: v for k, v in keychain_groups(bundle).items() if k in info}
            info.update(shared)
            rights["com.apple.security.application-groups"] = [old_group, *shared.values()]
            if part == app:
                info["HMPushRelayURL"] = push
            (part / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
            # Sign in with Apple belongs to the original team.
            rights.pop("com.apple.developer.applesignin", None)
            entitlements[info["CFBundleIdentifier"]] = move(rights, *ids)
            for name in ("_CodeSignature", "SC_Info"):
                shutil.rmtree(part / name, ignore_errors=True)
            (part / "embedded.mobileprovision").unlink(missing_ok=True)
        (app / "Frameworks").mkdir(exist_ok=True)
        shutil.copyfile(dylib, app / "Frameworks/QuickReplies.dylib")
        rights_folder = target.with_suffix(".entitlements")
        rights_folder.mkdir(exist_ok=True)
        for name, rights in entitlements.items():
            (rights_folder / f"{name}.plist").write_bytes(plistlib.dumps(rights))
        with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
            for path in sorted((root / "Payload").rglob("*")):
                if path.is_dir():
                    continue
                name = path.relative_to(root).as_posix()
                entry = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
                runs = path in executables or path.suffix == ".dylib"
                entry.external_attr = ((0o100755 if runs else modes.get(name) or 0o100644) & 0xFFFF) << 16
                entry.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(entry, path.read_bytes())


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "binary":
        file = Path(sys.argv[2])
        file.write_bytes(patch_binary(file.read_bytes()))
    elif len(sys.argv) == 10 and sys.argv[1] == "ipa":
        patch_ipa(Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4]), *sys.argv[5:])
    else:
        raise SystemExit(__doc__)
