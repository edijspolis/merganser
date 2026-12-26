#!/usr/bin/env python3
"""Prints the licences of the Rust libraries that end up in the engine, each text once."""

import json
import pathlib
import subprocess


def cargo(*args):
    return subprocess.run(["cargo", *args], cwd="engine", check=True, capture_output=True, text=True).stdout


tree = cargo("tree", "--locked", "--edges", "normal", "--prefix", "none", "--format", "{p}")
used = {tuple(line.split()[:2]) for line in tree.splitlines() if line}
texts = {}
for package in json.loads(cargo("metadata", "--locked", "--format-version", "1"))["packages"]:
    name, version = package["name"], package["version"]
    if (name, f"v{version}") not in used or not package["source"]:
        continue
    folder = pathlib.Path(package["manifest_path"]).parent
    names = ("LICENSE", "LICENCE", "COPYING", "COPYRIGHT", "NOTICE", "UNLICENSE")
    files = sorted(f for f in folder.iterdir() if f.is_file() and f.name.upper().startswith(names))
    # some only name their licence
    found = [f.read_text(errors="replace").strip() for f in files] or [f"{package['license']}\n{package['repository']}"]
    for text in found:
        texts.setdefault(text, []).append(f"{name} {version}")

for text, users in texts.items():
    print("=" * 80, ", ".join(dict.fromkeys(users)), "=" * 80, text, "", sep="\n")
