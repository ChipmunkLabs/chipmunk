#!/usr/bin/env python3
"""Deterministic local Mac candidate input inventory, not a signature.

Use after a frozen candidate build; verification compares the full inventory
including newly added or missing source files, rather than just checking hashes
of files in an older manifest. This is not provenance or dependency attestation.
"""
import argparse
import hashlib
import os
from pathlib import Path
import stat
import tempfile

ROOT = Path(__file__).resolve().parent.parent
FIXED = (
    "LICENSE", "Package.swift", "Package.resolved",
    "Tools/Chipmunk.entitlements", "Tools/MakeAppIcon.swift", "Tools/SmokeLaunch.swift",
    "Tools/build-input-manifest.py", "Tools/make-app.sh", "Tools/package-publish.sh",
    "Tools/release-signing.sh", "Tools/verify-app.sh", "Tools/verify-candidate.sh",
    "Tools/verify-distribution.sh", "Tools/verify-local-startup.py",
)


def inventory():
    paths = [ROOT / item for item in FIXED]
    source = ROOT / "Sources"
    if source.is_symlink() or not source.is_dir():
        raise ValueError("Sources must be a real directory")
    for base, dirs, files in os.walk(source, followlinks=False):
        visible = [d for d in dirs if not d.startswith('.')]
        if any((Path(base) / d).is_symlink() for d in visible):
            raise ValueError("Symbolic link in visible source directories")
        dirs[:] = visible
        paths.extend(Path(base) / name for name in files if not name.startswith('.'))
    worker_tools = ROOT / "Tools" / "IsolatedRunner"
    if worker_tools.is_symlink() or not worker_tools.is_dir():
        raise ValueError("IsolatedRunner source directory must be real")
    for base, dirs, files in os.walk(worker_tools, followlinks=False):
        visible = [d for d in dirs if not d.startswith('.') and d != '__pycache__']
        if any((Path(base) / d).is_symlink() for d in visible):
            raise ValueError("Symbolic link in isolated worker tools")
        dirs[:] = visible
        paths.extend(Path(base) / name for name in files if not name.startswith('.'))
    rows = []
    for path in sorted(paths, key=lambda p: p.relative_to(ROOT).as_posix()):
        relative = path.relative_to(ROOT).as_posix()
        if any(c in relative for c in ('\n', '\r', '\\')):
            raise ValueError("Unsupported input path")
        if not stat.S_ISREG(path.lstat().st_mode) or any(parent.is_symlink() for parent in path.parents if parent != ROOT.parent):
            raise ValueError(f"Non-regular input or redirected path: {relative}")
        with path.open('rb') as handle:
            digest = hashlib.file_digest(handle, 'sha256').hexdigest() if hasattr(hashlib, 'file_digest') else _digest(handle)
        rows.append(f"{digest}  {relative}\n")
    return ''.join(rows).encode('utf-8'), len(rows)


def _digest(handle):
    digest = hashlib.sha256()
    for block in iter(lambda: handle.read(1024 * 1024), b''):
        digest.update(block)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    method = parser.add_mutually_exclusive_group(required=True)
    method.add_argument('--write', type=Path, metavar='MANIFEST')
    method.add_argument('--verify', type=Path, metavar='MANIFEST')
    args = parser.parse_args()
    try:
        output = (args.write or args.verify).absolute()
        if output.is_symlink() or any(p.is_symlink() for p in output.parents):
            raise ValueError('Manifest path must not be redirected')
        data, count = inventory()
        if args.verify:
            if not output.is_file() or output.read_bytes() != data:
                raise ValueError('Manifest differs from the complete current inventory')
            print(f'Verified {count} build-input digests against the current checkout.')
        else:
            # Only write a manifest, not a project source or arbitrary
            # destination with an existing non-manifest file name.
            if output.name != 'Build-Inputs.sha256' or not output.parent.is_dir():
                raise ValueError('Use Build-Inputs.sha256 in an existing output directory')
            fd, temp = tempfile.mkstemp(prefix='.build-inputs-', dir=output.parent)
            try:
                with os.fdopen(fd, 'wb') as handle:
                    handle.write(data)
                    handle.flush()
                    os.fsync(handle.fileno())
                os.replace(temp, output)
            finally:
                if os.path.exists(temp):
                    os.unlink(temp)
            print(f'Wrote {count} build-input digests.')
    except (OSError, ValueError) as problem:
        parser.exit(1, f'Build input inventory failed: {problem}\n')


if __name__ == '__main__':
    main()
