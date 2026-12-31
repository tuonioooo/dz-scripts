"""Reproduce the standalone Shell/Python entry using only the standard library."""

import argparse
import ast
import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "dz-singbox.sh"


def source_literal(text):
    # Keep the release readable even when source files contain docstrings.
    for delimiter in ("'''", '"""'):
        if delimiter not in text:
            return "r" + delimiter + text + delimiter
    return repr(text)


def build():
    src = ROOT / "src"
    packages = []
    modules = {}
    for file in sorted((src / "dzsb").rglob("*.py"), key=lambda p: p.as_posix()):
        parts = list(file.relative_to(src).with_suffix("").parts)
        package = parts[-1] == "__init__"
        if package:
            parts.pop()
        name = ".".join(parts)
        if name in modules or not all(part.isidentifier() for part in parts):
            raise ValueError(f"Duplicate or invalid module name: {file}")
        if package:
            packages.append(name)
        text = file.read_text(encoding="utf-8").rstrip("\n") + "\n"
        compile(text, name, "exec")
        modules[name] = text

    for name in modules:
        parent = name.rpartition(".")[0]
        if parent and parent not in packages:
            raise ValueError(f"Missing __init__.py in {parent}")

    template = (ROOT / "tools" / "launcher.py.in").read_text(encoding="utf-8")
    version = next(
        ast.literal_eval(node.value)
        for node in ast.parse(modules["dzsb.context"]).body
        if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") == "VERSION"
    )
    shell = "\n".join(
        (ROOT / "tools" / name).read_text(encoding="utf-8")
        for name in ("terminal.sh", "docker.sh", "deployment.sh")
    )
    template = template.replace("# BOOTSTRAP", shell.replace("@VERSION@", version))
    marker = "# MODULES"
    if template.count(marker) != 1:
        raise ValueError("Invalid launch template")
    lines = [f"PACKAGES = {packages!r}", "SOURCES = {}"]
    for name, text in modules.items():
        lines.append(f"\nSOURCES[{name!r}] = {source_literal(text)}")
    result = template.replace(marker, "\n".join(lines)).encode("utf-8")
    compile(result, OUTPUT.name, "exec")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check", action="store_true", help="Fail if the checked-in script is stale"
    )
    args = parser.parse_args()
    data = build()
    if args.check:
        if not OUTPUT.is_file() or OUTPUT.read_bytes() != data:
            raise SystemExit("Stale dz-singbox.sh. Run python3 tools/build.py")
    else:
        OUTPUT.write_bytes(data)
    print(hashlib.sha256(data).hexdigest(), OUTPUT.name)


if __name__ == "__main__":
    main()
