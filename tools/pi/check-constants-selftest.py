#!/usr/bin/env python3
"""Check check-constants.py: snippets that must pass, one per violation that must not,
and copies of the checker with one part broken, each of which must be noticed."""
import os
import re
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(HERE, "check-constants.py"), encoding="utf-8") as f:
    SOURCE = f.read()

# name, file, content, expected rules
CASES = [
    ("named number", "a.asm", "LIMIT equ 16 ; [TST-001]", ""),
    ("decision", "a.asm", "%define SIZE 0200h ; stack [DEC-003]", ""),
    ("two sources", "a.asm", "X: equ $0FF ; [TST-001, DEC-003]", ""),
    ("table", "a.asm", "; keys [TST-001]\ntable:\n  db 1, 2, 'A' ; first\n  dw 0FFh", ""),
    ("cleared variable", "a.asm", "count: dw 0", ""),
    ("table of names", "a.asm", "jump: dw first, second", ""),
    ("code without numbers", "a.asm", "bits 16\ncpu 186\nsection .text\n.l1: mov ax, LIMIT\nadd ax, 1\nxor bx, 0\nsub r8w, ax", ""),
    ("macro", "a.asm", "%macro put 2-3\nmov %1, %{2}\n%endmacro", ""),
    ("number in a comment or name", "a.asm", '%include "io8255.inc" ; see page 12\ncall key2', ""),
    ("make file", "x.mk", "SIZE = 512 # [DEC-003]\na.bin: a.asm\n\tnasm -O2 -DSIZE=$(SIZE) $< 2>&1", ""),
    ("note", "a.md", "It is 42.", ""),
    ("empty file", ".keep", "", ""),
    ("continued definition", "a.asm", "%define LIMIT \\\n 16 ; [TST-001]", ""),
    ("direct number", "a.asm", "mov ax, 16", "literal"),
    ("direct number with a source", "a.asm", "mov ax, 16 ; [TST-001]", "literal"),
    ("hexadecimal", "a.asm", "mov al, 0x1", "literal"),
    ("dollar hexadecimal", "a.asm", "mov al, $0F", "literal"),
    ("character", "a.asm", "cmp al, 'A'", "literal"),
    ("number after a string", "a.asm", "cmp al, ';' + 5", "literal"),
    ("offset", "a.asm", "mov ax, [bp+4]", "literal"),
    ("condition", "a.asm", "%if VERSION > 3", "literal"),
    ("modulo is not a parameter", "a.asm", "mov ax, LIMIT %3", "literal"),
    ("continued line", "a.asm", "mov ax, \\\n 16", "literal"),
    ("reserved space", "a.asm", "buffer: resb 64", "literal"),
    ("make recipe", "Makefile", "a:\n\ttruncate -s 512 a", "literal"),
    ("name without a source", "a.asm", "LIMIT equ 16", "define"),
    ("macro name without a source", "a.asm", "%define LIMIT 16 ; sixteen", "define"),
    ("make variable without a source", "x.mk", "SIZE = 512", "define"),
    ("table without a source", "a.asm", "table: db 1, 2", "table"),
    ("text without a source", "a.asm", "db 'abc'", "table"),
    ("filled space without a source", "a.asm", "times 16 db 0", "table"),
    ("source only on the table line", "a.asm", "db 5 ; [TST-001]", "table"),
    ("blank line ends the table", "a.asm", "; [TST-001]\ndb 5\n\ndb 6", "table"),
    ("code ends the table", "a.asm", "; [TST-001]\ndb 5\nret\ndb 6", "table"),
    ("unknown specification", "a.asm", "LIMIT equ 16 ; [TST-999]", "id"),
    ("unknown decision", "a.asm", "LIMIT equ 16 ; [DEC-999]", "id"),
    ("measurement as a source", "a.asm", "LIMIT equ 16 ; [MEAS-001]", "id"),
    ("binary include", "a.asm", 'rom: incbin "x.md"', "incbin literal"),
    ("unknown kind of file", "a.bin", "x", "type"),
    ("link", "link.asm", None, "file"),
]
RULES = sorted(set(re.findall(r'\breport\("([a-z]+)"', SOURCE)))
MUTANTS = {f"without '{r}'": (f'report("{r}"', "(lambda *a: None)(0") for r in RULES}
MUTANTS.update({
    "another number is free": ('FREE = {"0", "1"}', 'FREE = {"0", "1", "16"}'),
    "tables never end": ("                table = False\n", "                pass\n"),
    "strings are ignored": ("strings + 1, j + 1", "strings, j + 1"),
    "continued lines are missed": ('line.endswith("\\\\")', "False"),
})


def run(source):
    space = {"__name__": "checker"}
    exec(compile(source, "check-constants.py", "exec"), space)
    wrong = []
    with tempfile.TemporaryDirectory() as root:
        for folder in ("src", "specs", "docs/decisions", "measurements"):
            os.makedirs(os.path.join(root, folder))
        for name in ("specs/TST-001.md", "docs/decisions/DEC-003.md", "measurements/MEAS-001.md"):
            open(os.path.join(root, name), "w").close()
        for title, name, content, want in CASES:
            path = os.path.join(root, "src", name)
            if content is None:
                os.symlink(os.path.join(root, "specs/TST-001.md"), path)
            else:
                with open(path, "w", encoding="utf-8") as out:
                    out.write(content)
            got = " ".join(sorted({rule for rule, _ in space["check"](root, "src/" + name)}))
            if got != want:
                wrong.append(f"{title}: want '{want}', got '{got}'")
            os.remove(path)
    return wrong


failed = run(SOURCE)
for line in failed:
    print("FAIL ", line)
print(f"{'ok   ' if not failed else 'FAIL '} {len(CASES) - len(failed)} of {len(CASES)} constant cases")
for title, (old, new) in MUTANTS.items():
    if old not in SOURCE:
        failed.append(title)
        print(f"FAIL  cannot build the mutant: {title}")
    elif not run(SOURCE.replace(old, new)):
        failed.append(title)
        print(f"FAIL  nothing notices: {title}")
    else:
        print(f"ok    noticed: {title}")
sys.exit(1 if failed else 0)
