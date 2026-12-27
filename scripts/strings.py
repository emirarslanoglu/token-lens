#!/usr/bin/env python3
"""Adds and checks translations in Localizable.xcstrings.

  scripts/strings.py add new.json    add or replace strings
  scripts/strings.py remove "Key"    remove a string that is no longer used
  scripts/strings.py check           what CI runs

new.json holds every language for each string:
  {"Update Now": {"de": "Jetzt aktualisieren", "es": "...", ...}}

The file is always written in the same order and format, so two branches that
add different strings merge without a conflict.
"""
import json
import pathlib
import re
import sys

CATALOG = pathlib.Path(__file__).parent.parent / "Shared/Resources/Localizable.xcstrings"
LANGUAGES = ("de", "es", "fr", "he", "ja", "kk", "ko", "nl", "pt", "ru", "tr", "uz")


def written(catalog):
    catalog["strings"] = dict(sorted(catalog["strings"].items()))
    return json.dumps(catalog, ensure_ascii=False, indent=2) + "\n"


def placeholders(text):
    """%@ and %1$@ stand for the same thing; their order may differ."""
    return sorted(re.findall(r"%(?:\d+\$)?(l*[@dfu]|%)", text))


def problems(strings):
    for key, entry in strings.items():
        found = entry.get("localizations", {})
        # Some old strings are the same in every language and have no entry.
        missing = [code for code in LANGUAGES if code not in found] if found else []
        if missing:
            yield f"{key!r} is missing {', '.join(missing)}"
        for code, value in found.items():
            text = value.get("stringUnit", {}).get("value")
            if text is not None and (not text or placeholders(text) != placeholders(key)):
                yield f"{key!r} has the wrong placeholders in {code}: {text!r}"


def main(arguments):
    raw = CATALOG.read_text(encoding="utf-8")
    catalog = json.loads(raw)
    strings = catalog["strings"]
    match arguments:
        case ["add", file]:
            for key, translations in json.loads(pathlib.Path(file).read_text(encoding="utf-8")).items():
                if set(translations) != set(LANGUAGES):
                    sys.exit(f"{key!r} needs exactly these languages: {', '.join(LANGUAGES)}")
                strings[key] = {"localizations": {
                    code: {"stringUnit": {"state": "translated", "value": translations[code]}} for code in LANGUAGES}}
        case ["remove", *keys] if keys:
            for key in keys:
                if key not in strings:
                    sys.exit(f"{key!r} is not in the catalog")
                del strings[key]
        case ["check"]:
            if raw != written(catalog):
                sys.exit("Localizable.xcstrings isn't in the usual order. Run: scripts/strings.py format")
        case ["format"]:
            pass
        case _:
            sys.exit(__doc__)
    if found := list(problems(strings)):
        sys.exit("\n".join(found))
    if arguments[0] != "check":
        CATALOG.write_text(written(catalog), encoding="utf-8")


if __name__ == "__main__":
    main(sys.argv[1:])
