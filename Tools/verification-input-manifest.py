#!/usr/bin/env python3
"""Hash the exact current test/phone fixture inputs alongside Build-Inputs.

This is an inventory of selected local verification inputs, not a signature,
a build attestation, or evidence that the listed tests were actually run.
"""
import argparse
import hashlib
import os
from pathlib import Path
import stat
import tempfile

ROOT = Path(__file__).resolve().parent.parent
FIXED = (
    "Package.swift", "Package.resolved", "Tools/verification-input-manifest.py",
    "Tools/coding-comparison-fixtures.py", "Tools/opencode-local-fixture.py",
    "Tools/coding-benchmark-report.py", "Tools/verify-local-startup.py", "Tools/qualify-local.sh",
    "Tools/custom-mcp-fixture.py", "Tools/test-package-publish.sh",
    "Tools/test-release-signing.sh", "Tools/verify-candidate.sh",
)
DIRS = ("tests", "Phone/App", "Phone/Tests", "Phone/Chipmunk.xcodeproj")
PHONE_FIXED = ("Phone/App.xcconfig", "Phone/Project.xcconfig")


def inventory():
    paths = [ROOT / relative for relative in FIXED + PHONE_FIXED]
    for relative in DIRS:
        root = ROOT / relative
        if root.is_symlink() or not root.is_dir():
            raise ValueError(f"Expected a real verification directory: {relative}")
        for base, dirs, files in os.walk(root, followlinks=False):
            visible = [name for name in dirs if not name.startswith(".") and name != "xcuserdata"]
            if any((Path(base) / name).is_symlink() for name in visible):
                raise ValueError("Symbolic link in verification inputs")
            dirs[:] = visible
            paths.extend(Path(base) / name for name in files if not name.startswith("."))
    rows = []
    for path in sorted(set(paths), key=lambda p: p.relative_to(ROOT).as_posix()):
        relative = path.relative_to(ROOT).as_posix()
        if any(c in relative for c in ("\n", "\r", "\\")):
            raise ValueError("Unsupported input path")
        if not stat.S_ISREG(path.lstat().st_mode) or any(parent.is_symlink() for parent in path.parents if parent != ROOT.parent):
            raise ValueError(f"Non-regular or redirected verification input: {relative}")
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for block in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(block)
        rows.append(f"{digest.hexdigest()}  {relative}\n")
    return "".join(rows).encode("utf-8"), len(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    method = parser.add_mutually_exclusive_group(required=True)
    method.add_argument("--write", type=Path)
    method.add_argument("--verify", type=Path)
    args = parser.parse_args()
    try:
        output = (args.write or args.verify).absolute()
        if output.name != "Verification-Inputs.sha256" or output.is_symlink() or any(p.is_symlink() for p in output.parents):
            raise ValueError("Use a non-redirected Verification-Inputs.sha256 in an existing output directory")
        data, count = inventory()
        if args.verify:
            if not output.is_file() or output.read_bytes() != data:
                raise ValueError("Manifest differs from selected current verification input inventory")
            print(f"Verified {count} verification-input digests.")
        else:
            if not output.parent.is_dir():
                raise ValueError("Choose an existing output directory")
            fd, temporary = tempfile.mkstemp(prefix=".verification-inputs-", dir=output.parent)
            try:
                with os.fdopen(fd, "wb") as handle:
                    handle.write(data); handle.flush(); os.fsync(handle.fileno())
                os.replace(temporary, output)
            finally:
                if os.path.exists(temporary):
                    os.unlink(temporary)
            print(f"Wrote {count} verification-input digests.")
    except (ValueError, OSError) as problem:
        parser.exit(1, f"Verification input inventory failed: {problem}\n")


if __name__ == "__main__":
    main()
