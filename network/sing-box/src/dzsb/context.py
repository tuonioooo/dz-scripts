"""Runtime locations and the complete distributable used for installation."""

from dataclasses import dataclass
from pathlib import Path
from typing import Optional

VERSION = "2.3.0"


@dataclass(frozen=True)
class AppPaths:
    root: Path = Path("/opt/dz-sb-client")
    unit: Path = Path("/etc/systemd/system/dz-sb-client.service")
    lock: Path = Path("/run/lock/dz-sb-client-v1.lock")
    owner: int = 0


paths = AppPaths()
# Set by the single-file launcher only, never by a remote source or environment variable.
artifact: Optional[Path] = None


def distribution() -> Path:
    if artifact is None:
        raise ValueError("请使用构建后的 dz-singbox.sh 安装或更新管理器。")
    return artifact
