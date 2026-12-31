"""Interactive input with explicit cancellation and non-echoed secrets."""

import getpass
import sys

from dzsb import common, protocols


def secret(p):
    common.req(sys.stdin.isatty(), "含节点资料的操作只接受交互终端，无回显；不接受管道。")
    import warnings

    with warnings.catch_warnings():
        warnings.simplefilter("error", getpass.GetPassWarning)
        try:
            return getpass.getpass(p)
        except getpass.GetPassWarning:
            raise ValueError("终端无法关闭回显，已拒绝录入。") from None


def ask(prompt, hidden=False):
    prompt = common.paint(prompt, "prompt")
    value = (secret(prompt) if hidden else input(prompt)).strip()
    if value == "0":
        raise common.Cancel()
    return value


def field(prompt, validate, default="", hidden=False):
    while True:
        try:
            return validate(ask(prompt, hidden) or default)
        except ValueError as exc:
            common.note("bad", str(exc))


def heading(title):
    print(common.paint("\n" + title, "accent"))


def option(key, label, default="", danger=False):
    color = "bad" if danger else "ok" if key == default else "dim" if key == "0" else "txt"
    suffix = "（默认，回车即可）" if key == default else ""
    prefix = "  " + common.paint(key + ".", "number") + " "
    print(prefix + common.paint(label + suffix, color))


def choose(title, labels, default="", *, start=1, back="返回上一步"):
    keys = [str(i) for i in range(start, start + len(labels))]
    if title:
        heading(title)
    for key, label in zip(keys, labels):
        option(key, label, default, label.startswith(("删除", "清理")))
    option("0", back)

    def valid(v):
        common.req(v in keys, "请输入上方选项编号。")
        return v

    return field("请选择" + (f" [{default}]" if default else "") + "：", valid, default)


def number(n):
    option("0", "返回上一步")
    return field(
        "请选择：", lambda v: protocols.number_in_range(v, 1, n, "编号超出范围。")
    )


def yes(title, default=False):
    while True:
        value = ask(title + (" [Y/n] 回车选是：" if default else " [y/N] 回车选否：")).lower()
        if not value:
            return default
        if value in ("y", "yes", "n", "no"):
            return value.startswith("y")
        common.note("warn", "请输入 y 或 n，0 取消。")


def confirm_word(title, word):
    if ask(f"{title}。输入 {word} 确认：") != word:
        raise common.Cancel()
