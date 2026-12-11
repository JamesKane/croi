#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
"""The ABI user space is built against only grows.

Every constant, structure size, alignment, field offset and field size of
the headers user space sees (user/include/croi/syscall.h and the CroiAbi
module of kernel/include/module.modulemap) is listed in
tests/abi/facts-<arch>.txt as "<kind> <name> <value>". This script has
clang compute them again for each arch and fails on a line that no longer
holds (a program built before now would no longer work) and on a
declaration not listed. A meant ABI change edits the file by hand.

  tools/abi-facts.py [--arch amd64|arm64|rv64] [--add]

--add appends the lines of new declarations; it never changes or removes
one. Needs clang with the three targets (the Swift toolchain's has them).

Not in the headers, so not frozen here: which argument of a call means what
(and the packing, such as vmar_map's handle | options << 32), how a handle
value is made up, the numbers the vDSO writes, and the signedness of a field.
The kernel's handlers read some items with their own sizes and offsets
rather than the imported types (object_bind, handle_duplicate, channel
read/write items, vmar_map, counter_add items, port packets): a change
there passes this check, and only the user suites can catch it. See
docs/design/user.md, "The frozen ABI facts".
"""

import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TARGETS = {
    "amd64": "x86_64-unknown-none-elf",
    "arm64": "aarch64-unknown-none-elf",
    "rv64": "riscv64-unknown-none-elf",
}
HEADER_LINE = ("# The ABI user space is built against (tools/abi-facts.py): "
               "<kind> <name> <value>.\n")


def clang(target, source, args):
    with tempfile.TemporaryDirectory() as tmp:
        probe = Path(tmp) / "probe.c"
        probe.write_text(source)
        command = ["clang", "-target", target, "-ffreestanding", "-std=c23",
                   "-I", str(ROOT / "user/include"), "-I", str(ROOT / "kernel/include"),
                   *args, str(probe)]
        done = subprocess.run(command, capture_output=True, text=True)
        if done.returncode != 0:
            sys.exit(f"clang failed for {target}:\n{done.stderr}")
        return done.stdout


def includes():
    """syscall.h and every header of the CroiAbi module."""
    text = (ROOT / "kernel/include/module.modulemap").read_text()
    module = re.search(r"module CroiAbi \{(.*?)\}", text, re.S)
    if not module:
        sys.exit("no CroiAbi module")
    headers = re.findall(r'^\s*header "([^"]+)"', module.group(1), re.M)
    return "".join(f'#include "{h}"\n' for h in ["croi/syscall.h", *headers])


def owned_record(node):
    """The id of the record a typedef declares, wherever the dump puts it."""
    tag = node.get("ownedTagDecl")
    if tag:
        return tag.get("id")
    for child in node.get("inner", []):
        found = owned_record(child)
        if found:
            return found
    return None


def declared(target, source):
    """(name, C expression) for every fact the headers declare."""
    dump = clang(target, source, ["-fsyntax-only", "-Xclang", "-ast-dump=json"])
    tree = json.loads(dump)
    facts = []
    records = {}

    def fields(record, ctype, name, prefix):
        nested = {}
        for child in record.get("inner", []):
            if child.get("kind") == "RecordDecl":
                nested = child
            if child.get("kind") != "FieldDecl":
                continue
            kind = child.get("type", {}).get("qualType", "")
            unnamed = "(unnamed" in kind or "(anonymous" in kind
            field = child.get("name")
            if field is None:
                fields(nested, ctype, name, prefix)  # an anonymous member's fields are ours
                continue
            path = prefix + field
            facts.append((f"offsetof {name}.{path}", f"__builtin_offsetof({ctype}, {path})"))
            size = "0" if kind.endswith("[]") else f"sizeof((({ctype} *)0)->{path})"
            facts.append((f"fieldsize {name}.{path}", size))
            if unnamed and "[" not in kind:
                fields(nested, ctype, name, path + ".")

    def record(node, ctype, name):
        facts.append((f"sizeof {name}", f"sizeof({ctype})"))
        facts.append((f"alignof {name}", f"_Alignof({ctype})"))
        fields(node, ctype, name, "")

    for node in tree.get("inner", []):
        kind = node.get("kind")
        if kind == "EnumDecl":
            for constant in node.get("inner", []):
                name = constant.get("name", "")
                if constant.get("kind") == "EnumConstantDecl" and name.startswith("CROI_"):
                    facts.append((f"const {name}", name))
        elif kind == "RecordDecl":
            if "id" in node:
                records[node["id"]] = node
            name = node.get("name", "")
            if name.startswith("croi_") and node.get("completeDefinition"):
                record(node, f"{node.get('tagUsed', 'struct')} {name}", name)
        elif kind == "TypedefDecl":
            name = node.get("name", "")
            if name.startswith("croi_"):
                owned = records.get(owned_record(node))
                if owned is not None and "name" not in owned:
                    record(owned, name, name)
    return facts


def current(target):
    """Sorted "kind name value" lines for `target`."""
    source = includes()
    facts = declared(target, source)
    probe = source + "".join(
        f"const unsigned long long fact_{i} = (unsigned long long)({expr});\n"
        for i, (_, expr) in enumerate(facts))
    ir = clang(target, probe, ["-S", "-emit-llvm", "-o", "-"])
    values = {}
    for line in ir.splitlines():
        m = re.match(r"@fact_([0-9]+) = .*constant i64 (-?[0-9]+)", line)
        if m:
            values[int(m.group(1))] = m.group(2)
    if len(values) != len(facts):
        sys.exit(f"{len(values)} values for {len(facts)} facts")
    return sorted(f"{name} {values[i]}" for i, (name, _) in enumerate(facts))


def name_of(line):
    return line.rsplit(" ", 1)[0]


def check(arch, add):
    now = current(TARGETS[arch])
    manifest = ROOT / f"tests/abi/facts-{arch}.txt"
    text = manifest.read_text() if manifest.exists() else ""
    frozen = [l for l in text.splitlines() if l and not l.startswith("#")]
    values = {}
    for line in now:
        values.setdefault(name_of(line), line)
    problems = [f"{arch}: the ABI changed: was '{line}', now '{values.get(name_of(line), 'gone')}'"
                for line in frozen if values.get(name_of(line)) != line]
    known = {name_of(l) for l in frozen}
    new = [l for l in now if name_of(l) not in known]
    if new and add:
        manifest.parent.mkdir(parents=True, exist_ok=True)
        manifest.write_text(HEADER_LINE + "\n".join(sorted(frozen + new)) + "\n")
        print(f"{arch}: {len(new)} new lines added")
    elif new:
        problems.append(f"{arch}: not in {manifest.relative_to(ROOT)} (add with --add): "
                        f"{new[:10]} ({len(new)} in all)")
    if not problems:
        print(f"{arch}: {len(frozen)} frozen lines hold")
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    parser.add_argument("--arch", choices=TARGETS, help="one arch (default: all)")
    parser.add_argument("--add", action="store_true", help="append lines for new declarations")
    args = parser.parse_args()
    problems = []
    for arch in [args.arch] if args.arch else TARGETS:
        problems += check(arch, args.add)
    for problem in problems:
        print(problem, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
