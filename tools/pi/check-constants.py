#!/usr/bin/env python3
"""Refuse numbers in src/ that do not say where they come from.

    check-constants.py ROOT [FILE...]     FILE is relative to ROOT; default: all of src/

NASM source (.asm .inc .mac) and make files (Makefile .mk):
  NAME equ 16        ; [KBD-012]     a named number carries its source on the same line
  %define NAME 16    ; [DEC-003]     (in a make file: NAME = 16  # [DEC-003])
  ; [KBD-012]                        a table carries it on the line before it; a blank
  table: db 1, 2, 3                  line or any other statement ends the table
Anywhere else only 0 and 1 may be written as numbers, and no character constants.

An ID must exist: specs/ID.md (the caller provides approved ones only) or
docs/decisions/DEC-nnn.md. Notes (.md) are not checked. Any other file is refused.
This shows that a source is named and exists, not that the value is right.
"""
import os
import re
import sys

ID = r"[A-Z][A-Z0-9]*-[0-9]{3,}"
CITE = re.compile(rf"\[({ID}(?:\s*,\s*{ID})*)\]")
NUMBER = re.compile(r"(?<![\w.$?@~#])\$?[0-9][\w.]*")
FREE = {"0", "1"}
NAME = r"[\w.$?@~#%{}]+"
DEFINE = re.compile(rf"\s*(?:{NAME}\s*:?\s*\bequ\b|%i?(?:define|xdefine|assign|defstr|deftok)\b)", re.I)
DATA = re.compile(rf"\s*(?:{NAME}\s*:\s*|{NAME}\s+)?(?:times\b.+?)?\bd[bwdqtoyz]\b", re.I)
LABEL = re.compile(rf"\s*{NAME}\s*:\s*$")
MODE = re.compile(r"\s*\[?\s*(?:bits|cpu)\s+\w+\s*\]?\s*$", re.I)
MACRO = re.compile(r"(\s*%i?macro\s+\S+\s+)[0-9]+(?:-(?:[0-9]+|\*))?\+?", re.I)
TEXT = re.compile(r"\s*(?:%(?:include|use|error|warning|fatal|pragma|ifn?idni?|elifn?idni?|(?:el)?ifidni?|(?:el)?ifnidni?)\b|\[?\s*(?:section|segment)\b)", re.I)


def split(line, mark):
    """Return (code with every string replaced by a quote pair, strings, comment)."""
    code, strings, i = "", 0, 0
    while i < len(line):
        c = line[i]
        if c == mark:
            return code, strings, line[i + 1:]
        if mark == ";" and c in "'\"`":
            j = i + 1
            while j < len(line) and line[j] != c:
                j += 2 if c == "`" and line[j] == "\\" else 1
            code, strings, i = code + '""', strings + 1, j + 1
            continue
        code, i = code + c, i + 1
    return code, strings, ""


def check(root, name):
    found = []

    def report(rule, line, text):
        found.append((rule, f"{name}:{line}: {text}"))

    path = os.path.join(root, name)
    base = os.path.basename(name)
    make = base == "Makefile" or base.endswith(".mk")
    if os.path.islink(path) or not os.path.isfile(path):
        report("file", 0, "not a regular file")
        return found
    if base.endswith(".md") or os.path.getsize(path) == 0:
        return found
    if not make and not base.endswith((".asm", ".inc", ".mac")):
        report("type", 0, "this kind of file cannot be checked")
        return found

    def exists(ident):
        folder = "docs/decisions" if ident.startswith("DEC-") else "specs"
        return os.path.isfile(os.path.join(root, folder, ident + ".md"))

    with open(path, encoding="utf-8", errors="replace") as source:
        lines = source.read().split("\n")
    table = False  # is there a source for the table at this point?
    in_macro = False
    number = 0
    while number < len(lines):
        first = number + 1
        line = lines[number]
        while line.endswith("\\") and number + 1 < len(lines):
            number += 1
            line = line[:-1] + " " + lines[number]
        number += 1
        code, strings, comment = split(line, "#" if make else ";")
        cited = [i.strip() for group in CITE.findall(comment) for i in group.split(",")]
        for ident in cited:
            if not exists(ident):
                report("id", first, f"{ident} is not an approved specification or a recorded decision")

        if not code.strip():
            if not comment.strip():
                table = False
            elif cited:
                table = True
            continue
        if make:
            code = re.sub(r"[0-9]?>(?:&[0-9])?", " ", code)
            defines = re.match(r"\s*[\w.-]+\s*[:?+]?=", code)
        else:
            if re.match(r"\s*incbin\b|.*\bincbin\b", code, re.I):
                report("incbin", first, "a binary file cannot be checked")
            if MODE.match(code):
                table = False
                continue
            if re.match(r"\s*%i?macro\b", code, re.I):
                in_macro = True
                code = MACRO.sub(r"\1", code)
            elif re.match(r"\s*%endm(?:acro)?\b", code, re.I):
                in_macro = False
            if in_macro:
                code = re.sub(r"%\{?[-+]?[0-9]+\}?", " ", code)
            if TEXT.match(code):
                strings = 0
            defines = DEFINE.match(code)
        literals = [n for n in NUMBER.findall(code) if n not in FREE]

        if not make and not defines and DATA.match(code):
            numbers = NUMBER.findall(code)
            if (strings or any(n != "0" for n in numbers)) and not table:
                report("table", first, "a table needs its source on the line before it")
            continue
        if not (not make and LABEL.match(code)):
            table = False
        if not literals and not strings:
            continue
        what = ", ".join(literals) or "a character constant"
        if defines:
            if not cited:
                report("define", first, f"{what} has no source")
        else:
            report("literal", first, f"{what} is written directly; give it a name")
    return found


def main():
    root, names = sys.argv[1], sys.argv[2:]
    if not names:
        for folder, dirs, files in os.walk(os.path.join(root, "src")):
            links = [d for d in dirs if os.path.islink(os.path.join(folder, d))]
            names += [os.path.relpath(os.path.join(folder, f), root) for f in files + links]
    found = [message for name in sorted(names) for _, message in check(root, name)]
    print("\n".join(found) if found else "check-constants: every number has a source")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
