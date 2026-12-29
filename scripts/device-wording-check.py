#!/usr/bin/env python3
# SPDX-FileCopyrightText: Outwright contributors
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Text written for the phone names the device it shows on: this iPad on the iPad, this Mac on the
Mac (DeviceKind.naming). Every String Catalog text that names the phone must have its iPad and Mac
text in the catalog, in every language the catalog has. The OpenPGP catalog has no Mac texts (the
Mac's key sheets have texts of their own)."""
import glob
import json
import sys

PHONE = ["this phone", "the phone", "The phone", "your phone", "iPhone"]
NAMES = {"pad": "iPad", "mac": "Mac"}
PAD_ONLY = ("OutwrightOpenPGPUI",)
# Names the three devices in one list ("a new iPhone, iPad or Mac"): not text for one device.
SKIPPED = ("OutwrightSyncUI",)


def naming(text, name):
    for phrase, make in (
        ("this phone", f"this {name}"), ("the phone", f"the {name}"), ("The phone", f"The {name}"),
        ("your phone", f"your {name}"), ("iPhone", name),
    ):
        text = text.replace(phrase, make)
    return text


def missing(path, kinds):
    catalog = json.load(open(path, encoding="utf-8"))
    strings = catalog.get("strings", {})
    source = catalog.get("sourceLanguage", "en")
    languages = {source}
    for entry in strings.values():
        languages |= set(entry.get("localizations", {}))
    out = []
    for text in sorted(k for k in strings if any(p in k for p in PHONE)):
        for kind in kinds:
            variant = naming(text, NAMES[kind])
            entry = strings.get(variant)
            if entry is None:
                out.append(f"{path}: no text for {variant!r}")
                continue
            have = set(entry.get("localizations", {})) | {source}
            for language in sorted(languages - have):
                out.append(f"{path}: {language}: no translation of {variant!r}")
    return out


def main():
    # The packages to read are the arguments (the open one when none is given).
    paths = sorted(p for root in (sys.argv[1:] or ["."])
                   for p in glob.glob(f"{root}/Sources/*/Resources/Localizable.xcstrings"))
    problems = []
    for path in paths:
        if any(name in path for name in SKIPPED):
            continue
        kinds = ["pad"] if any(name in path for name in PAD_ONLY) else ["pad", "mac"]
        problems += missing(path, kinds)
    for line in problems:
        print(line, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
