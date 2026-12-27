#!/usr/bin/env python3
"""Run the isolated Swift vault tests without modifying the application project.

Requires an existing Swift 5.9+ toolchain. No network or dependencies are used.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main():
    swift = shutil.which("swift")
    if not swift:
        print("Swift 5.9+ is required; no toolchain was installed.", file=sys.stderr)
        return 2
    source = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory(prefix="notts-tests-") as tmp:
        root = Path(tmp)
        (root / "Sources/NottsVault").mkdir(parents=True)
        (root / "Tests/NottsVaultTests").mkdir(parents=True)
        (root / "Package.swift").write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "NottsVault", platforms: [.macOS(.v12)], targets: [
    .target(name: "NottsVault"),
    .testTarget(name: "NottsVaultTests", dependencies: ["NottsVault"])
])
''')
        shutil.copyfile(source / "Vault.swift", root / "Sources/NottsVault/Vault.swift")
        tests = (source / "VaultTests.swift").read_text()
        (root / "Tests/NottsVaultTests/VaultTests.swift").write_text("@testable import NottsVault\n" + tests)
        return subprocess.run([swift, "test", "--package-path", str(root)]).returncode


if __name__ == "__main__":
    sys.exit(main())
