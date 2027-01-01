#!/usr/bin/env python3
"""Prepare the pinned, redistributable Python worker runtime.

Fetch is explicit and verifies the exact published SHA-256 and byte lengths.
Staging is offline and selects only CPython standard-library files + licenses.
No installer, site-packages, arbitrary code or model request is run.
"""
import argparse
import hashlib
import json
import os
import platform
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import tarfile
import tempfile
import urllib.parse
import urllib.request

VERSION = "3.13.18"
RELEASE = "20261215"
BASE = "https://github.com/astral-sh/python-build-standalone/releases/download/" + RELEASE + "/"
ASSETS = {
    "arm64": ("aarch64", 22986874, "d48c41b0e03bb060c3a87e18b00e4b1947671fb0286fa6c9066e1637f40c82c8",
              53332445, "6ad47cac88184b0b23167ac7554c3a11f73f455c0df8420f4c32ec18a992759a"),
    "x86_64": ("x86_64", 22515558, "f42a1c210e73a27dcbecb5bafc0ef6733b5d9f2606c73fc714ecef3e3428cfc0",
                52292067, "b6f820dda322f480ac51012a3ea5ae5ea3a6bfb805dcd6869421e18c20d237f9"),
}
MAX_RUNTIME = 96 * 1024 * 1024
MAX_FILE = 32 * 1024 * 1024


def asset_info(arch):
    target, install_size, install_sha, full_size, full_sha = ASSETS[arch]
    stem = f"cpython-{VERSION}+{RELEASE}-{target}-apple-darwin"
    return [(stem + "-install_only_stripped.tar.gz", install_size, install_sha),
            (stem + "-pgo+lto-full.tar.zst", full_size, full_sha)]


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def verified(path, size, digest):
    if path.is_symlink() or not path.is_file() or path.stat().st_size != size or sha(path) != digest:
        raise ValueError(f"Missing or unverified pinned runtime archive: {path.name}")
    return path


def fetch(cache, arch):
    cache.mkdir(parents=True, exist_ok=True)
    if cache.is_symlink() or not cache.is_dir():
        raise ValueError("Runtime cache must be a regular directory")
    for name, size, digest in asset_info(arch):
        out = cache / name
        if out.exists():
            verified(out, size, digest)
            print("Verified cached", name)
            continue
        fd, temp_name = tempfile.mkstemp(prefix=".download-", dir=cache)
        temp = Path(temp_name)
        try:
            request = urllib.request.Request(BASE + urllib.parse.quote(name), headers={"User-Agent": "Chipmunk-build"})
            with os.fdopen(fd, "wb") as handle, urllib.request.urlopen(request, timeout=30) as response:
                if urllib.parse.urlsplit(response.geturl()).scheme != "https":
                    raise ValueError("Non-HTTPS runtime redirect refused")
                h = hashlib.sha256()
                count = 0
                for block in iter(lambda: response.read(1024 * 1024), b""):
                    count += len(block)
                    if count > size:
                        raise ValueError("Runtime download exceeded pinned size")
                    h.update(block)
                    handle.write(block)
                handle.flush()
                os.fsync(handle.fileno())
            if count != size or h.hexdigest() != digest:
                raise ValueError("Runtime download failed pinned SHA-256 verification")
            if out.exists():
                verified(out, size, digest)
            else:
                os.link(temp, out)  # no overwrite, same cache filesystem
            print("Fetched and verified", name)
        finally:
            temp.unlink(missing_ok=True)


def file_target(name):
    path = PurePosixPath(name)
    if path.is_absolute() or ".." in path.parts or not path.parts or path.parts[0] != "python":
        raise ValueError("Runtime archive has an unsafe member path")
    rest = path.parts[1:]
    if rest in [("bin", "python3.13"), ("lib", "libpython3.13.dylib")]:
        return Path(*rest)
    if len(rest) < 3 or rest[:2] != ("lib", "python3.13"):
        return None
    ignored = {"test", "tests", "site-packages", "__pycache__", "idlelib", "tkinter",
               "ensurepip", "pydoc_data"}
    if any(part in ignored or part.startswith("config-") for part in rest[2:]):
        return None
    if "tkinter" in rest[-1].lower() and rest[-1].endswith(".so"):
        return None
    return Path(*rest)


def stage_runtime(cache, arch, out):
    install_info, full_info = asset_info(arch)
    install = verified(cache / install_info[0], *install_info[1:])
    full = verified(cache / full_info[0], *full_info[1:])
    if out.exists() or out.is_symlink():
        raise ValueError("Runtime staging destination already exists")
    out.mkdir(parents=True)
    count = total = 0
    with tarfile.open(install, "r:gz") as archive:
        for member in archive:
            result = file_target(member.name)
            if result is None or member.isdir():
                continue
            if not member.isfile() or member.size < 0 or member.size > MAX_FILE:
                raise ValueError("Selected runtime entry is not a bounded regular file")
            total += member.size; count += 1
            if total > MAX_RUNTIME or count > 2000:
                raise ValueError("Selected runtime exceeds staging limits")
            target = out / result
            target.parent.mkdir(parents=True, exist_ok=True)
            source = archive.extractfile(member)
            if source is None:
                raise ValueError("Unable to read runtime member")
            with source, target.open("xb") as handle:
                shutil.copyfileobj(source, handle, 1024 * 1024)
            if target.stat().st_size != member.size:
                raise ValueError("Runtime member size differs")
            target.chmod(0o755 if member.mode & 0o111 else 0o644)
    # The matching verified full archive supplies authoritative license
    # inventory and metadata omitted from install-only archives. Extract only
    # the exact regular metadata paths; no full archive installation.
    listing = subprocess.run(["/usr/bin/tar", "-tf", str(full)], check=True, stdout=subprocess.PIPE).stdout.decode("utf-8")
    names = [name for name in listing.splitlines()
             if name == "python/PYTHON.json" or re.fullmatch(r"python/licenses/LICENSE\.[A-Za-z0-9_+-]+\.txt", name)]
    if len(names) < 20 or len(names) > 40 or len(set(names)) != len(names) or "python/PYTHON.json" not in names:
        raise ValueError("Unexpected runtime license inventory")
    with tempfile.TemporaryDirectory(prefix="chipmunk-python-licenses-") as temp:
        subprocess.run(["/usr/bin/tar", "-xf", str(full), "-C", temp, "--", *names], check=True)
        for name in names:
            source = Path(temp) / name
            if source.is_symlink() or not source.is_file() or source.stat().st_size > 4*1024*1024:
                raise ValueError("Invalid runtime license member")
            relative = Path(*PurePosixPath(name).parts[1:])
            target = out / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            with source.open("rb") as handle, target.open("xb") as dest:
                shutil.copyfileobj(handle, dest)
            target.chmod(0o644)
    if not (out / "bin/python3.13").is_file() or not (out / "licenses/LICENSE.cpython.txt").is_file():
        raise ValueError("Incomplete isolated Python runtime")
    print(f"Staged {count} runtime files plus {len(names)-1} matching license notices")


def inventory(root):
    if root.is_symlink() or not root.is_dir():
        raise ValueError("Runtime bundle must be a directory")
    rows=[]; size=0
    for p in sorted(root.rglob("*"),key=lambda p:p.relative_to(root).as_posix()):
        if p.is_symlink():
            raise ValueError("Runtime must contain no symbolic links")
        if p.is_dir():
            continue
        info=p.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_size>MAX_FILE:
            raise ValueError("Unexpected runtime file")
        size+=info.st_size
        if size>MAX_RUNTIME or len(rows)>=2000:
            raise ValueError("Runtime inventory exceeds limits")
        rows.append({"path":p.relative_to(root).as_posix(),"sha256":sha(p)})
    return rows


def manifest(service, arch, write):
    root=service/"Contents/Resources/PythonRuntime"
    manifest=service/"Contents/Resources/IsolatedRuntimeManifest.json"
    launcher=service/"Contents/MacOS/ChipmunkIsolatedPythonLauncher"
    harness=service/"Contents/Resources/named_unittest.py"
    for file in [launcher,harness]:
        if file.is_symlink() or not file.is_file():
            raise ValueError("Missing or redirected isolated runner executable/harness")
    install,full=asset_info(arch)
    value={"version":VERSION,"archiveSHA256":install[2],"licensesArchiveSHA256":full[2],
           "launcherSHA256":sha(launcher),"harnessSHA256":sha(harness),"files":inventory(root)}
    raw=json.dumps(value,sort_keys=True,separators=(",",":"),ensure_ascii=False).encode("utf-8")
    if write:
        with manifest.open("xb") as handle:handle.write(raw)
        manifest.chmod(0o644)
    else:
        if manifest.is_symlink() or not manifest.is_file() or manifest.read_bytes()!=raw:
            raise ValueError("Isolated worker runtime manifest mismatch")
    print("Verified isolated worker runtime inventory",len(value["files"]),"files",hashlib.sha256(raw).hexdigest())


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--arch", choices=ASSETS, default=platform.machine())
    parser.add_argument("--cache", type=Path, default=Path(".build/isolated-python-cache"))
    group=parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--fetch",action="store_true")
    group.add_argument("--check-cache",action="store_true")
    group.add_argument("--stage",type=Path)
    group.add_argument("--manifest",type=Path)
    group.add_argument("--verify-bundle",type=Path)
    args=parser.parse_args()
    try:
        if args.fetch: fetch(args.cache,args.arch)
        elif args.check_cache:
            for info in asset_info(args.arch): verified(args.cache/info[0],*info[1:])
            print("Pinned isolated Python cache verified")
        elif args.stage: stage_runtime(args.cache,args.arch,args.stage)
        else: manifest(args.manifest or args.verify_bundle,args.arch,write=args.manifest is not None)
    except (OSError,ValueError,subprocess.CalledProcessError,tarfile.TarError) as e:
        parser.exit(1,"Isolated Python runtime: "+str(e)+"\n")

if __name__=="__main__":main()
