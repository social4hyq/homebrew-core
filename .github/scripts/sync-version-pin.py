#!/usr/bin/env python3
"""Copy a formula's version, and for a vendor manifest its url and checksum,
into a file the formula lists in VERSION_PINS.

Called by autobump.sh after `brew bump-formula-pr` has rewritten the formula.

  sync-version-pin.py <formula.rb> <pin.json>...

The version comes from the formula the same way check-desktop-standards.py
derives it, so a pin this script writes passes that check.
"""
import importlib.util
import json
import os
import re
import sys

ELECTRON_RELEASE = "/CPF-Electron/Electron/releases/download/"
HERE = os.path.dirname(os.path.abspath(__file__))


def load_standards_check():
    spec = importlib.util.spec_from_file_location("standards", os.path.join(HERE, "check-desktop-standards.py"))
    module = importlib.util.module_from_spec(spec)
    sys.argv = [spec.origin]
    spec.loader.exec_module(module)
    return module


def main():
    formula, *pins = sys.argv[1:]
    text = open(formula, encoding="utf-8").read()
    standards = load_standards_check()
    version = standards.formula_version(text)
    if not version:
        sys.exit(f"sync-version-pin: no version can be determined from {formula}")
    url = standards.STABLE_URL.search(text).group(1)
    sha256 = standards.STABLE_SHA256.search(text).group(1)

    for pin in pins:
        with open(pin, encoding="utf-8") as fh:
            data = json.load(fh)
        entries = data if isinstance(data, list) else [data]
        for entry in entries:
            entry["version"] = version
            # A vendor manifest points at the app package. Only a formula whose
            # url is that package can supply it; the Electron runtime is not the app.
            if ELECTRON_RELEASE not in url:
                for field, value in (("url", url), ("sha256", sha256)):
                    if field in entry:
                        entry[field] = value
        with open(pin + ".tmp", "w", encoding="utf-8") as fh:
            fh.write(json.dumps(data, indent=2) + "\n")
        os.replace(pin + ".tmp", pin)


if __name__ == "__main__":
    sys.exit(main())
