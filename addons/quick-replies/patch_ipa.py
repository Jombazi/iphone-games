#!/usr/bin/env python3
"""Put QuickReplies.dylib into an app: patch_ipa.py binary <app-binary>
                                      patch_ipa.py ipa <in.ipa> <dylib> <out.ipa> <bundle-id> <name> [Key=Value ...]

The app's machine code is not changed. The dylib is added to the list of libraries
to load, and a few imported functions are pointed at it. The result is unsigned.
"""
import plistlib
import shutil
import struct
import sys
import tempfile
import zipfile
from pathlib import Path

DYLIB = "@executable_path/Frameworks/QuickReplies.dylib"
REDIRECT = {  # imported name -> name exported by QuickReplies.dylib (never longer)
    b"_$s7SwiftUI7AnyViewVyACxcAA0D0RzlufC": b"_hqr_anyview",
    b"_SecItemAdd": b"_hqrItemAdd",
    b"_SecItemCopyMatching": b"_hqrItemCopyMatching",
    b"_SecItemUpdate": b"_hqrItemUpdate",
    b"_SecItemDelete": b"_hqrItemDelete",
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


def patch_ipa(source: Path, dylib: Path, target: Path, bundle: str, title: str,
              extra: dict[str, str]) -> None:
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        with zipfile.ZipFile(source) as archive:
            modes = {i.filename: i.external_attr >> 16 for i in archive.infolist()}
            archive.extractall(root)
        app, = (root / "Payload").glob("*.app")
        info = plistlib.loads((app / "Info.plist").read_bytes())
        binary = app / info["CFBundleExecutable"]
        binary.write_bytes(patch_binary(binary.read_bytes()))
        info["CFBundleIdentifier"] = bundle
        info["CFBundleName"] = info["CFBundleDisplayName"] = title
        # Links and sharing stay with the original app; its extensions need its own signature.
        info.pop("CFBundleURLTypes", None)
        info.update(extra)
        (app / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        for name in ("PlugIns", "_CodeSignature", "SC_Info", "Watch"):
            shutil.rmtree(app / name, ignore_errors=True)
        (app / "embedded.mobileprovision").unlink(missing_ok=True)
        (app / "Frameworks").mkdir(exist_ok=True)
        shutil.copyfile(dylib, app / "Frameworks/QuickReplies.dylib")
        with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
            for path in sorted((root / "Payload").rglob("*")):
                if path.is_dir():
                    continue
                name = path.relative_to(root).as_posix()
                entry = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
                runs = path == binary or path.suffix == ".dylib"
                entry.external_attr = ((0o100755 if runs else modes.get(name) or 0o100644) & 0xFFFF) << 16
                entry.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(entry, path.read_bytes())


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "binary":
        file = Path(sys.argv[2])
        file.write_bytes(patch_binary(file.read_bytes()))
    elif len(sys.argv) >= 7 and sys.argv[1] == "ipa":
        patch_ipa(Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4]), sys.argv[5], sys.argv[6],
                  dict(pair.split("=", 1) for pair in sys.argv[7:]))
    else:
        raise SystemExit(__doc__)
