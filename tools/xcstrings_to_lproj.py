#!/usr/bin/env python3
"""Convert a String Catalog (.xcstrings) into <lang>.lproj/Localizable.strings (+ .stringsdict for plurals).

Used by the xtool build: SwiftPM on Linux can't compile .xcstrings (xcstringstool is macOS-only),
but it can bundle classic .lproj string tables. Usage: xcstrings_to_lproj.py <catalog> <out_dir> [table]
"""
import json, sys, os, re
from xml.sax.saxutils import escape

def q(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'

def main(src, out, table="Localizable"):
    cat = json.load(open(src, encoding="utf-8"))
    source = cat.get("sourceLanguage", "en")
    langs = {source}
    for v in cat["strings"].values():
        langs.update(v.get("localizations", {}).keys())
    for lang in sorted(langs):
        plain, plurals = [], []
        for key, v in sorted(cat["strings"].items()):
            loc = v.get("localizations", {}).get(lang)
            if loc is None:
                continue
            if "stringUnit" in loc:
                plain.append(f"{q(key)} = {q(loc['stringUnit']['value'])};")
            elif "variations" in loc and "plural" in loc["variations"]:
                forms = {k: f["stringUnit"]["value"] for k, f in loc["variations"]["plural"].items() if "stringUnit" in f}
                if not forms:
                    continue
                # Only single-argument keys map cleanly onto a .stringsdict; for keys with several
                # arguments fall back to the general ("other") form so argument order stays correct.
                if len(re.findall(r"%(?:\d+\$)?(?:@|lld|ld|d)", key)) == 1:
                    plurals.append((key, forms))
                else:
                    plain.append(f"{q(key)} = {q(forms.get('other', next(iter(forms.values()))))};")
        d = os.path.join(out, f"{lang}.lproj")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, f"{table}.strings"), "w", encoding="utf-8") as fh:
            fh.write("\n".join(plain) + "\n")
        if plurals:
            parts = ['<?xml version="1.0" encoding="UTF-8"?>',
                     '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
                     '<plist version="1.0"><dict>']
            for key, forms in plurals:
                # The plural argument is the first integer specifier in the key.
                spec = "lld" if "%lld" in key else "d"
                parts.append(f"<key>{escape(key)}</key><dict>"
                             f"<key>NSStringLocalizedFormatKey</key><string>%#@n@</string>"
                             f"<key>n</key><dict><key>NSStringFormatSpecTypeKey</key><string>NSStringPluralRuleType</string>"
                             f"<key>NSStringFormatValueTypeKey</key><string>{spec}</string>")
                for form, text in forms.items():
                    parts.append(f"<key>{escape(form)}</key><string>{escape(text)}</string>")
                parts.append("</dict></dict>")
            parts.append("</dict></plist>")
            with open(os.path.join(d, f"{table}.stringsdict"), "w", encoding="utf-8") as fh:
                fh.write("\n".join(parts) + "\n")

if __name__ == "__main__":
    main(*sys.argv[1:])
