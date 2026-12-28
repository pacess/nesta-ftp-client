#!/usr/bin/env python3
"""Lists localization keys used in Swift sources that are missing from Resources/Localizable.xcstrings,
and catalog keys missing a translation in any of the 4 languages (§10).

Keys are dotted identifiers such as "toolbar.refresh" or "status.items \\(count)"; an interpolation
matches any format specifier (%@, %lld, …) in the catalog key.
Usage: python3 Scripts/check-strings.py [--unused]
"""
import json, re, sys, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
LANGS = ["en", "ja", "zh-Hant", "zh-Hans"]
KEY = re.compile(r'"((?:[a-z][A-Za-z0-9]*)(?:\.[A-Za-z0-9]+)+(?: \\\((?:[^"()]|\([^"()]*\))*\))*)"')
NOT_KEYS = re.compile(r'^(com\.|nesta\.|status\.show|NSWindow|public\.)|\.(json|txt|html|swift|plist|strings|pem|sh)$')

def code_keys():
    keys = {}
    for f in list((ROOT / "Sources/NestaFTPClient").rglob("*.swift")) + list((ROOT / "Sources/NestaCore").rglob("*.swift")):
        for n, line in enumerate(f.read_text().splitlines(), 1):
            if line.strip().startswith("//") or "AppStorage(" in line or "forKey" in line or "Identifier(" in line:
                continue
            line = re.sub(r'(?:system(?:Name|Image)|icon):\s*[^,)]*', '', line)   # SF Symbol names are not keys
            line = re.sub(r'iconButton\("[^"]*"', '', line)
            if re.search(r'"[a-z]+(\.[A-Za-z0-9]+)+ \\\([^)]*"', line):
                print(f"WARNING  string literal inside an interpolated key: {f.relative_to(ROOT)}:{n}")
            for m in KEY.finditer(line):
                k = m.group(1)
                if not NOT_KEYS.search(k):
                    keys.setdefault(k, f"{f.relative_to(ROOT)}:{n}")
    return keys

def pattern(code_key):
    parts = re.split(r'\\\((?:[^()]|\([^()]*\))*\)', code_key)
    return re.compile("^" + r"%(?:\d+\$)?(?:@|lld|ld|d|u|llu|f|\.\d+f)".join(re.escape(p) for p in parts) + "$")

cat = json.loads((ROOT / "Resources/Localizable.xcstrings").read_text())["strings"]
missing, used = [], set()
for k, where in sorted(code_keys().items()):
    pat = pattern(k)
    hits = [ck for ck in cat if pat.match(ck)]
    if hits: used.update(hits)
    else: missing.append((k, where))
untranslated = [(k, l) for k, v in cat.items() for l in LANGS if l not in v.get("localizations", {})]
for k, w in missing: print(f"MISSING  {k:60} {w}")
for k, l in untranslated: print(f"NO-{l:8}{k}")
if "--unused" in sys.argv:
    for k in sorted(set(cat) - used): print(f"UNUSED   {k}")
print(f"{len(missing)} missing, {len(untranslated)} untranslated, {len(cat)} in catalog", file=sys.stderr)
sys.exit(1 if missing or untranslated else 0)
