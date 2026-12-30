"""Signed SagerNet package acquisition and extraction."""

import hashlib
import http.client
import os
import pathlib
import re
import shutil
import socket
import ssl
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from email.utils import parsedate_to_datetime

_SB_PIN = "2C317FBD5D886B4E89BAE8DA6D9152172A2B2F0C"
_SB_REPO = "https://packages.sagernet.org/deb/"
_SB_KEY = "https://packages.sagernet.org/gpg.key"
_SB_HOSTS = {
    "packages.sagernet.org",
    "github.com",
    "release-assets.githubusercontent.com",
    "objects.githubusercontent.com",
}


def package_arch():
    values = dict(
        line.rstrip().split("=", 1)
        for line in pathlib.Path("/etc/os-release").read_text().splitlines()
        if "=" in line
    )
    if values.get("ID", "").strip('"') not in ("debian", "ubuntu"):
        raise RuntimeError("自动安装仅支持 Debian / Ubuntu；未更改系统。")
    arch = subprocess.check_output(
        ["/usr/bin/dpkg", "--print-architecture"], text=True, timeout=10
    ).strip()
    if arch not in ("amd64", "arm64"):
        raise RuntimeError("自动安装仅支持 amd64 / arm64。")
    return arch


def _sb_display(n):
    if n < 1024:
        return f"{n} B"
    return f"{n / 1024:.1f} KiB" if n < 1024**2 else f"{n / 1024**2:.1f} MiB"


def _sb_interactive():
    return sys.stderr.isatty() and "NO_COLOR" not in os.environ and os.environ.get("TERM") != "dumb"


def _sb_progress(label, done, total, final=False):
    interactive = _sb_interactive()
    if total:
        pct = min(100, done * 100 // total)
        bar = ("[" + "#" * (pct // 5) + "-" * (20 - pct // 5) + "] ") if interactive else ""
        msg = f"{label}  {bar}{pct}%  {_sb_display(done)} / {_sb_display(total)}"
    else:
        msg = f"{label}  已下载 {_sb_display(done)}（总量未知）"
    print(
        ("\r" if interactive else "") + msg,
        file=sys.stderr,
        end=("" if interactive and not final else "\n"),
        flush=True,
    )


def _sb_url_ok(url):
    p = urllib.parse.urlsplit(url)
    if (
        p.scheme != "https"
        or p.hostname not in _SB_HOSTS
        or p.port not in (None, 443)
        or p.username
        or p.password
    ):
        raise RuntimeError("软件源重定向到了未授权的地址。")


class _SBRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        _sb_url_ok(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _sb_get(url, out, label, cap, size=None, digest=None):
    _sb_url_ok(url)
    if size is not None and not 0 < size <= cap:
        raise RuntimeError("软件源文件大小超出限制。")
    h, done, last = hashlib.sha256(), 0, time.monotonic()
    op = urllib.request.build_opener(_SBRedirect())
    req = urllib.request.Request(
        url, headers={"User-Agent": "dz-notes-sing-box/1", "Accept-Encoding": "identity"}
    )
    print(f"连接官方软件源，获取{label}…", file=sys.stderr, flush=True)
    try:
        response = op.open(req, timeout=45)
    except urllib.error.HTTPError as err:
        raise RuntimeError(f"{label}下载失败，软件源返回 HTTP {err.code}。") from None
    except (urllib.error.URLError, OSError) as err:
        reason = getattr(err, "reason", err)
        if isinstance(reason, socket.gaierror):
            detail = "域名解析失败，请检查 DNS"
        elif isinstance(reason, TimeoutError):
            detail = "连接超时，请检查服务器外网访问"
        elif isinstance(reason, ssl.SSLCertVerificationError):
            detail = "证书校验失败，请检查 CA 和系统时间"
        else:
            detail = "请检查外网连接与 HTTPS 代理"
        raise RuntimeError(f"{label}下载失败，{detail}。") from None
    with response as res, out.open("xb") as f:
        header = res.headers.get("Content-Length")
        total = size if size is not None else (int(header) if header is not None else None)
        if total is not None and not 0 < total <= cap:
            raise RuntimeError("软件源文件大小异常。")
        if header is not None and int(header) != total:
            raise RuntimeError("软件源长度与签名索引不符。")
        if _sb_interactive():
            _sb_progress(label, 0, total)
        while True:
            block = res.read(128 * 1024)
            if not block:
                break
            done += len(block)
            if done > (total or cap):
                raise RuntimeError("软件源传输的内容过长。")
            f.write(block)
            h.update(block)
            now = time.monotonic()
            if now - last >= (0.15 if _sb_interactive() else 5):
                _sb_progress(label, done, total)
                last = now
        if not done or total is not None and done != total:
            raise RuntimeError("软件源传输不完整。")
        if digest is not None and h.hexdigest() != digest:
            raise RuntimeError("软件源 SHA-256 校验失败。")
        _sb_progress(label, done, total, True)


def _sb_release(w):
    home = w / "gpg"
    home.mkdir(0o700)
    base = [
        "/usr/bin/gpg",
        "--batch",
        "--no-options",
        "--no-autostart",
        "--homedir",
        str(home),
        "--no-auto-key-retrieve",
    ]

    def run(*args):
        p = subprocess.run(
            base + list(args),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=30,
        )
        if p.returncode:
            raise RuntimeError("官方软件源签名验证失败；未安装。")
        return p.stdout.decode("utf-8", "replace")

    run("--dearmor", "--output", str(w / "vendor.gpg"), str(w / "key"))
    base.extend(
        ["--no-default-keyring", "--keyring", str(w / "vendor.gpg"), "--trust-model", "always"]
    )
    status = run("--status-fd", "1", "--output", str(w / "release"), "--decrypt", str(w / "signed"))
    good = [line.split() for line in status.splitlines() if line.startswith("[GNUPG:] VALIDSIG ")]
    bad = {"BADSIG", "ERRSIG", "EXPSIG", "EXPKEYSIG", "REVKEYSIG", "NO_PUBKEY", "KEYREVOKED"}
    if (
        len(good) != 1
        or len(good[0]) < 12
        or good[0][-1] != _SB_PIN
        or good[0][9] not in ("8", "9", "10", "11")
        or any(
            s.split()[1] in bad
            for s in status.splitlines()
            if s.startswith("[GNUPG:] ") and len(s.split()) > 1
        )
    ):
        raise RuntimeError("签名无效，或签名者与固定的官方密钥不符。")
    return (w / "release").read_text()


def _sb_index(release, name):
    # Honor the repository's expiry when present; do not silently use expired metadata.
    dates = re.findall(r"^Valid-Until: (.+)$", release, re.M)
    if dates and parsedate_to_datetime(dates[0]).timestamp() < time.time():
        raise RuntimeError("软件源签名索引已过期。")
    sec = re.search(r"^SHA256:\n((?: [^\n]+(?:\n|$))+)", release, re.M)
    rows = [l.split() for l in (sec[1].splitlines() if sec else [])]
    rows = [
        r
        for r in rows
        if len(r) == 3 and r[2] == name and re.fullmatch("[0-9a-f]{64}", r[0]) and r[1].isdecimal()
    ]
    if len(rows) != 1:
        raise RuntimeError("签名索引缺少架构或摘要不唯一。")
    return int(rows[0][1]), rows[0][0]


def _sb_package(idx, arch):
    candidates = []
    for paragraph in re.split(r"\n\s*\n", idx.strip()):
        fields = {}
        for line in paragraph.splitlines():
            if line.startswith((" ", "\t")) or ": " not in line:
                continue
            key, val = line.split(": ", 1)
            if key in fields:
                raise RuntimeError("软件包索引字段重复。")
            fields[key] = val
        v = fields.get("Version", "")
        m = re.fullmatch(r"1\.14\.(0|[1-9][0-9]{0,5})", v)
        if fields.get("Package") == "sing-box" and fields.get("Architecture") == arch and m:
            fn = fields.get("Filename", "")
            if (
                fn != f"pool/v{v}/sing-box_{v}_linux_{arch}.deb"
                or not re.fullmatch("[0-9a-f]{64}", fields.get("SHA256", ""))
                or not fields.get("Size", "").isdecimal()
            ):
                raise RuntimeError("正式版软件包路径或摘要不符合预期。")
            candidates.append((int(m[1]), v, fn, int(fields["Size"]), fields["SHA256"]))
    if not candidates:
        raise RuntimeError("官方索引没有兼容的 1.14.x 稳定版；未安装。")
    candidates.sort(reverse=True)
    if len(candidates) > 1 and candidates[0][0] == candidates[1][0]:
        raise RuntimeError("软件包版本重复。")
    return candidates[0][1:]


def _sb_untar(stream, target, arch):
    # Never extract a pathname supplied by the tar. Only copy raw bytes of a single regular file.
    seen = False
    unpacked = 0
    count = 0
    with tarfile.open(fileobj=stream, mode="r|") as archive:
        for info in archive:
            count += 1
            unpacked += info.size
            path = pathlib.PurePosixPath(info.name)
            if path.is_absolute() or ".." in path.parts or count > 8192 or unpacked > 512 * 1024**2:
                raise RuntimeError("软件包包含不安全的路径或超出解包限制。")
            if str(path) != "usr/bin/sing-box":
                continue
            if seen or not info.isreg() or not 64 <= info.size <= 256 * 1024**2:
                raise RuntimeError("软件包的可执行文件不安全。")
            with archive.extractfile(info) as src, target.open("xb") as wb:
                head = src.read(64)
                machine = 62 if arch == "amd64" else 183
                if (
                    head[:6] != b"\x7fELF\x02\x01"
                    or int.from_bytes(head[18:20], "little") != machine
                ):
                    raise RuntimeError("软件包中的程序架构不匹配。")
                wb.write(head)
                shutil.copyfileobj(src, wb, length=128 * 1024)
            if target.stat().st_size != info.size:
                raise RuntimeError("可执行文件不完整。")
            seen = True
    if not seen:
        raise RuntimeError("官方软件包内没有预期的程序。")


def _sb_extract(w, arch):
    with subprocess.Popen(
        ["/usr/bin/dpkg-deb", "--fsys-tarfile", str(w / "payload.deb")],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    ) as proc:
        try:
            _sb_untar(proc.stdout, w / "binary", arch)
            # Consume the trailing TAR padding; never parse or execute a maintainer script.
            while proc.stdout.read(64 * 1024):
                pass
            if proc.wait(timeout=30):
                raise RuntimeError("软件包无法解包。")
        finally:
            proc.stdout.close()
            if proc.poll() is None:
                proc.kill()


def fetch_binary(dest: pathlib.Path) -> str:
    """Verify and publish one executable inside caller-owned private staging dir; return version."""
    dest = pathlib.Path(dest)
    published = None
    completed = False
    try:
        st = dest.parent.lstat()
        if (
            not stat.S_ISDIR(st.st_mode)
            or st.st_uid != os.geteuid()
            or st.st_mode & 0o077
            or os.path.lexists(dest)
        ):
            raise RuntimeError("目标必须是当前用户独占临时目录中尚不存在的文件。")
        arch = package_arch()
        with tempfile.TemporaryDirectory(prefix="sb-download-", dir=dest.parent) as td:
            w = pathlib.Path(td)
            dist = _SB_REPO + "dists/*/"
            name = f"*/binary-{arch}/Packages"
            _sb_get(_SB_KEY, w / "key", "发布公钥", 128 * 1024)
            _sb_get(dist + "InRelease", w / "signed", "签名清单", 1024**2)
            n, h = _sb_index(_sb_release(w), name)
            _sb_get(dist + name, w / "idx", "软件包索引", 8 * 1024**2, n, h)
            v, fn, n, h = _sb_package((w / "idx").read_text(), arch)
            _sb_get(_SB_REPO + fn, w / "payload.deb", "下载 sing-box", 192 * 1024**2, n, h)
            _sb_extract(w, arch)
            (w / "binary").chmod(0o755)
            ready = (w / "binary").stat()
            os.link(w / "binary", dest)
            published = (ready.st_dev, ready.st_ino)
        completed = True
        return v
    except RuntimeError:
        raise
    except TimeoutError:
        raise RuntimeError("官方包传输超时，请检查网络后重试。") from None
    except (
        ValueError,
        KeyError,
        UnicodeError,
        OSError,
        subprocess.SubprocessError,
        tarfile.TarError,
        EOFError,
        http.client.HTTPException,
    ):
        raise RuntimeError(
            "未能完成官方软件包的下载或校验。请检查网络及 gpg、dpkg-deb 是否可用。"
        ) from None
    finally:
        # Even a staging-cleanup failure must not leave a new executable on a reported error.
        if published is not None and not completed:
            try:
                st = dest.lstat()
                if (st.st_dev, st.st_ino) == published:
                    dest.unlink()
            except FileNotFoundError:
                pass
