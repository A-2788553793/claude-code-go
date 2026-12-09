"""Shared, dependency-free helpers for the offline runtime build."""
from __future__ import annotations
import base64, gzip, hashlib, io, json, os, pathlib, shutil, stat, struct, subprocess, tarfile, urllib.request, zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
LOCK = json.loads((ROOT / "runtime/lock/sources.json").read_text())
EPOCH = LOCK["sourceDateEpoch"]


def log(message):
    print(message, flush=True)


def run(args, cwd=None, env=None):
    log("+ " + " ".join(str(a) for a in args))
    subprocess.run([str(a) for a in args], cwd=cwd, env=env, check=True)


def digest(path, algorithm="sha256"):
    h = hashlib.new(algorithm)
    with pathlib.Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def check_digest(path, source):
    if "sha256" in source:
        good = digest(path) == source["sha256"]
    else:
        algorithm, expected = source["integrity"].split("-", 1)
        actual = bytes.fromhex(digest(path, algorithm))
        good = actual == base64.b64decode(expected)
    if not good:
        raise ValueError(f"CHECKSUM_MISMATCH: {path.name}")


def fetch(source, cache, offline=False):
    cache.mkdir(parents=True, exist_ok=True)
    name = source["url"].split("/")[-1]
    # URLs can share basenames, e.g. GitHub v0.7.tar.gz.
    tag = hashlib.sha256(source["url"].encode()).hexdigest()[:12]
    target = cache / (tag + "-" + name)
    if target.exists():
        check_digest(target, source)
        log("cache verified: " + name)
        return target
    if offline:
        raise RuntimeError("OFFLINE_CACHE_MISS: " + name)
    log("download: " + source["url"])
    partial = target.with_suffix(target.suffix + ".part")
    request = urllib.request.Request(source["url"], headers={"User-Agent": "claude-code-go-runtime/0.2"})
    with urllib.request.urlopen(request, timeout=90) as response, partial.open("wb") as stream:
        total = int(response.headers.get("Content-Length", "0"))
        count = mark = 0
        while block := response.read(1024 * 1024):
            stream.write(block)
            count += len(block)
            if count - mark >= 32 * 1024 * 1024:
                log(f"  {name}: {count // 1048576} MiB" + (f" / {total // 1048576} MiB" if total else ""))
                mark = count
    check_digest(partial, source)
    partial.replace(target)
    return target


def member_path(name, strip=0):
    p = pathlib.PurePosixPath(name)
    if p.is_absolute() or ".." in p.parts:
        raise ValueError("UNSAFE_ARCHIVE_PATH: " + name)
    parts = p.parts[strip:]
    return pathlib.Path(*parts) if parts else None


def safe_parent(root, dest):
    # Never extract through a symlink, even one pointing inside the tree.
    for parent in [dest.parent, *dest.parents]:
        if parent == root:
            break
        if parent.is_symlink():
            raise ValueError("SYMLINK_PARENT: " + str(parent))
    dest.parent.mkdir(parents=True, exist_ok=True)


def extract(archive, dest, strip=0):
    """Extract regular files first; preserve rootfs links but no devices/FIFOs."""
    dest.mkdir(parents=True, exist_ok=True)
    links = []
    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as z:
            for info in z.infolist():
                rel = member_path(info.filename, strip)
                if rel is None:
                    continue
                out = dest / rel
                safe_parent(dest, out)
                if info.is_dir():
                    out.mkdir(exist_ok=True)
                else:
                    out.write_bytes(z.read(info))
                    out.chmod((info.external_attr >> 16) & 0o777 or 0o644)
        return
    with tarfile.open(archive, "r:*") as tar:
        for item in tar:
            rel = member_path(item.name, strip)
            if rel is None:
                continue
            out = dest / rel
            safe_parent(dest, out)
            if item.isdir():
                out.mkdir(exist_ok=True)
                out.chmod(0o755)
            elif item.isfile():
                with tar.extractfile(item) as src, out.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
                out.chmod(item.mode & 0o777)
            elif item.issym() or item.islnk():
                links.append((item, out))
            # Android app does not own mknod; /dev is bound by the launcher.
        # Hardlinks become regular files: installer does not need link() support.
        for item, out in links:
            if not item.islnk():
                continue
            rel = member_path(item.linkname, strip)
            source = dest / rel if rel else None
            if source is None or not source.is_file() or source.is_symlink():
                raise ValueError("INVALID_HARDLINK: " + item.name)
            safe_parent(dest, out)
            shutil.copy2(source, out)
        for item, out in links:
            if item.issym():
                safe_parent(dest, out)
                if out.exists() or out.is_symlink():
                    out.unlink()
                out.symlink_to(item.linkname)


def fresh(path, allowed):
    path, allowed = pathlib.Path(path).resolve(), pathlib.Path(allowed).resolve()
    if path == allowed or allowed not in path.parents:
        raise ValueError("Refusing cleanup outside build subtree")
    if path.exists():
        shutil.rmtree(path)
    path.mkdir(parents=True)
    return path


def write(path, text, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        path.unlink()
    path.write_text(text)
    path.chmod(mode)


def elf(path, machine, android=False):
    data = pathlib.Path(path).read_bytes()
    if len(data) < 64 or data[:6] != b"\x7fELF\x02\x01":
        raise ValueError("NOT_ELF64_LE: " + str(path))
    if struct.unpack_from("<H", data, 18)[0] != machine:
        raise ValueError("ELF_MACHINE_MISMATCH: " + str(path))
    if android and b"ld-linux" in data:
        raise ValueError("GLIBC_EXECUTOR_IS_NOT_ANDROID: " + str(path))
    return {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def pack(root, output):
    output.parent.mkdir(parents=True, exist_ok=True)
    partial = output.with_suffix(output.suffix + ".part")
    count = 0
    with partial.open("wb") as raw, gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=EPOCH, compresslevel=6) as gz, tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for current, dirs, files in os.walk(root, followlinks=False):
            dirs.sort(); files.sort()
            for name in sorted(dirs + files):
                file = pathlib.Path(current) / name
                rel = file.relative_to(root).as_posix()
                st = file.lstat()
                info = tarfile.TarInfo(rel)
                info.uid = info.gid = 0
                info.uname = info.gname = "root"
                info.mtime = EPOCH
                if stat.S_ISLNK(st.st_mode):
                    info.type = tarfile.SYMTYPE
                    info.linkname = os.readlink(file)
                    info.mode = 0o777
                    tar.addfile(info)
                elif stat.S_ISDIR(st.st_mode):
                    info.type = tarfile.DIRTYPE
                    info.mode = 0o755
                    tar.addfile(info)
                elif stat.S_ISREG(st.st_mode):
                    info.mode = 0o755 if st.st_mode & 0o111 else 0o644
                    info.size = st.st_size
                    count += st.st_size
                    with file.open("rb") as stream:
                        tar.addfile(info, stream)
                else:
                    raise ValueError("Unsupported rootfs member: " + rel)
    partial.replace(output)
    return {"asset": "bootstrap/runtime.tar.gz", "sha256": digest(output), "bytes": output.stat().st_size, "unpackedBytes": count}
