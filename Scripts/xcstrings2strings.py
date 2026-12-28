#!/usr/bin/env python3
"""Compile a String Catalog (.xcstrings) into .lproj/Localizable.strings (+ .stringsdict for plurals).

Xcode does this natively with xcstringstool; this project builds without Xcode, so we do it here.
Usage: xcstrings2strings.py <Localizable.xcstrings> <output Resources dir>
"""
import json, os, plistlib, re, sys

def esc(s: str) -> str:
    return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")

def main(src: str, out_dir: str) -> None:
    cat = json.load(open(src, encoding="utf-8"))
    base = cat.get("sourceLanguage", "en")
    table = os.path.splitext(os.path.basename(src))[0]
    langs = {base}
    for entry in cat["strings"].values():
        langs.update(entry.get("localizations", {}).keys())

    missing = []
    for lang in sorted(langs):
        lines, plurals = [], {}
        for key, entry in sorted(cat["strings"].items()):
            locs = entry.get("localizations", {})
            loc = locs.get(lang) or locs.get(base)
            if loc is None:
                missing.append((lang, key)); continue
            if lang not in locs:
                missing.append((lang, key))
            if "stringUnit" in loc:
                lines.append(f'"{esc(key)}" = "{esc(loc["stringUnit"]["value"])}";')
            elif "variations" in loc and "plural" in loc["variations"]:
                forms = {c: v["stringUnit"]["value"] for c, v in loc["variations"]["plural"].items()}
                spec = re.search(r"%(l{0,2}[duif@])", forms.get("other", "")) or re.search(r"%(l{0,2}[duif@])", key)
                rule = {"NSStringFormatSpecTypeKey": "NSStringPluralRuleType",
                        "NSStringFormatValueTypeKey": spec.group(1) if spec else "lld"}
                rule.update(forms)
                plurals[key] = {"NSStringLocalizedFormatKey": "%#@value@", "value": rule}
                lines.append(f'"{esc(key)}" = "{esc(forms.get("other", key))}";')
        d = os.path.join(out_dir, f"{lang}.lproj")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, f"{table}.strings"), "w", encoding="utf-8") as f:
            f.write("/* Generated from %s. Do not edit. */\n" % os.path.basename(src))
            f.write("\n".join(lines) + "\n")
        if plurals:
            with open(os.path.join(d, f"{table}.stringsdict"), "wb") as f:
                plistlib.dump(plurals, f)
    for lang, key in missing:
        print(f"warning: [{lang}] missing translation for '{key}'", file=sys.stderr)
    print(f"{table}: {len(cat['strings'])} keys × {len(langs)} languages")

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
