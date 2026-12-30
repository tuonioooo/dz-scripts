"""Optional non-root integration check of the official release and generated configs."""

import hashlib
import json
import os
import runpy
import sys
import tempfile
from pathlib import Path

if os.geteuid() == 0:
    raise SystemExit("Use a non-root account for this test")
p = Path(__file__).resolve().parents[1] / "dz-singbox.sh"
runpy.run_path(str(p))["load_client"]()
from dzsb import common, config, download, protocols

with tempfile.TemporaryDirectory() as d:
    base = Path(d)
    binary = base / "core"
    if len(sys.argv) > 1:
        import shutil

        def get(url, out, label, cap, size=None, digest=None):
            src = Path(sys.argv[1]) / out.name
            shutil.copyfile(src, out)
            n = out.stat().st_size
            if not 0 < n <= cap or size not in (None, n):
                raise RuntimeError("Invalid cached file size")
            if digest and hashlib.sha256(out.read_bytes()).hexdigest() != digest:
                raise RuntimeError("Invalid cached file digest")

        download._sb_get = get
    v = download.fetch_binary(binary)
    print("Verified official core", v, flush=True)
    s = config.empty()

    def verify():
        f = base / "config.json"
        f.write_text(json.dumps(config.render(s)))
        r = common.run(binary, "check", "-c", f, check=False)
        if r.returncode:
            raise SystemExit(r.stderr or r.stdout or r.returncode)
        print("OK", s["mode"], s["selected"])

    verify()
    for kind in ("vless", "vmess"):
        s = config.empty()
        s["selected"] = kind
        s["nodes"][kind] = protocols.manual_node(
            dict(
                type=kind,
                server="demo.example",
                server_port=443,
                uuid="00000000-0000-4000-8000-000000000001",
                tls=True,
                transport="ws",
                path="/test",
            )
        )
        verify()
        s.update(mode="global", lit="192.0.2.1", exclude=["127.0.0.0/8", "192.0.2.1/32"])
        verify()
        s.update(mode="split", include=["203.0.113.0/24"])
        verify()
