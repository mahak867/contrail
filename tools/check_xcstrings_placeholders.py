#!/usr/bin/env python3
"""Check that every translation in a .xcstrings catalog uses the same format
placeholders as its English source.

For each key, the English value (the key itself when no explicit "en" entry
exists) is parsed for printf-style placeholders. Every translation (plain
stringUnit, plural variations and device variations) must use the same
multiset of argument types per position. Positional (%1$@) and sequential (%@)
forms are both accepted, so "%@ %lld" matches "%2$lld %1$@".

Exits 1 and lists every mismatch. Usage:
  python3 tools/check_xcstrings_placeholders.py Contrail/Localizable.xcstrings ...
"""
import json
import re
import sys

# %[pos$][flags][width][.precision][length]conversion, plus %%.
SPEC = re.compile(
    r"%(?:(\d+)\$)?[-+ #0']*(?:\d+|\*)?(?:\.(?:\d+|\*))?"
    r"(hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfFeEgGcCsSpaA%])"
)

INT = set("dDiuUxXoOcC")
FLOAT = set("fFeEgGaA")


def kind(length, conv):
    if conv == "@":
        return "@"
    if conv in INT:
        # Swift's String(localized:) maps Int to %lld; treat every integer
        # width as one kind so %d vs %lld is not flagged, only the type class.
        return "int"
    if conv in FLOAT:
        return "float"
    return conv


def placeholders(s):
    """Return {position: kind} for a format string, or raise ValueError."""
    out = {}
    seq = 0
    for m in SPEC.finditer(s):
        pos, length, conv = m.group(1), m.group(2), m.group(3)
        if conv == "%":
            continue
        if pos is None:
            seq += 1
            p = seq
        else:
            p = int(pos)
        k = kind(length, conv)
        if p in out and out[p] != k:
            raise ValueError(f"argument {p} used as both {out[p]} and {k}")
        out[p] = k
    return out


def units(loc):
    """Yield (label, value) for every string value inside one localization."""
    if "stringUnit" in loc:
        yield "", loc["stringUnit"].get("value", "")
    for vtype, variants in loc.get("variations", {}).items():
        for name, sub in variants.items():
            for label, value in units(sub):
                yield f"{vtype}.{name}{('.' + label) if label else ''}", value
    for key, sub in loc.get("substitutions", {}).items():
        for label, value in units(sub):
            yield f"sub.{key}.{label}", value


def check(path):
    data = json.load(open(path, encoding="utf-8"))
    source = data.get("sourceLanguage", "en")
    problems = []
    for key, entry in data.get("strings", {}).items():
        if entry.get("shouldTranslate") is False:
            continue
        locs = entry.get("localizations", {})
        if locs.get(source, {}).get("substitutions"):
            continue  # substitution strings use %#@name@ and are checked by Xcode
        en_values = list(units(locs[source])) if source in locs else [("", key)]
        try:
            # Plural forms may drop the count (e.g. "one" says "a flight"), so
            # the reference is the union over all English forms.
            ref = {}
            for _, v in en_values:
                ref.update(placeholders(v))
        except ValueError as e:
            problems.append(f"{path}: {key!r} [{source}]: {e}")
            continue
        for lang, loc in locs.items():
            if lang == source:
                continue
            for label, value in units(loc):
                try:
                    got = placeholders(value)
                except ValueError as e:
                    problems.append(f"{path}: {key!r} [{lang}{' ' + label if label else ''}]: {e}")
                    continue
                plural = label.startswith("plural.")
                extra = {p: k for p, k in got.items() if ref.get(p) != k}
                missing = {p: k for p, k in ref.items() if p not in got}
                if plural:
                    # A plural form may omit the count; only type clashes and
                    # unknown arguments are errors there.
                    missing = {}
                if extra or missing:
                    problems.append(
                        f"{path}: {key!r} [{lang}{' ' + label if label else ''}]: "
                        f"expected {sorted(ref.items())}, got {sorted(got.items())} in {value!r}"
                    )
    return problems


def main(argv):
    paths = argv[1:] or ["Contrail/Localizable.xcstrings", "ContrailWatch/Localizable.xcstrings"]
    problems = []
    for p in paths:
        problems += check(p)
    for line in problems:
        print(line)
    if problems:
        print(f"{len(problems)} placeholder mismatch(es)")
        return 1
    print("placeholders match in", ", ".join(paths))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
