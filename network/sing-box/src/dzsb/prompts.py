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


def choose(title, keys, default=""):
    def valid(v):
        common.req(v in tuple(keys), "请选择列出的编号，0 返回。")
        return v

    return field(title + " / 0 返回 > ", valid, default)


def number(n):
    return field(
        "输入编号，0 返回 > ", lambda v: protocols.number_in_range(v, 1, n, "编号超出范围。")
    )


def yes(title, default=False):
    while True:
        value = ask(title + (" [Y/n] " if default else " [y/N] ")).lower()
        if not value:
            return default
        if value in ("y", "yes", "n", "no"):
            return value.startswith("y")
        common.note("warn", "请输入 y 或 n，0 取消。")


def confirm_word(title, word):
    if ask(f"{title}。输入 {word} 确认：") != word:
        raise common.Cancel()
