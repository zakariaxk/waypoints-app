#!/usr/bin/env python3
"""String Catalogs for WaypointsKit (PRD L10N-1, plan 9.10).

    tools/l10n/extract.py           regenerate Sources/<Module>/Resources/Localizable.xcstrings
    tools/l10n/extract.py --apply   also add `bundle: .module` to plain Text("…") and
                                    String(localized: "…") calls so they resolve from the module

Keys are the English copy. Interpolations become %@ placeholders. Existing entries are kept,
so translations added in Xcode survive a re-run.

Every run also writes ios/App/Localizable.xcstrings, the union of the module catalogs, into the
app target. Copy handed to a DesignSystem component or a SwiftUI modifier as a
`LocalizedStringKey` (`PrimaryButton("…")`, `.navigationTitle("…")`) is looked up in the main
bundle, not the module's, so the union is what makes those resolve. Translate in the module
catalogs; the union is generated and a key translated differently in two modules is reported.
"""
import itertools
import json
import os
import re
import sys

APP_CATALOG = os.path.join(os.path.dirname(__file__), "..", "..", "ios", "App", "Localizable.xcstrings")
ROOT = os.path.join(os.path.dirname(__file__), "..", "..", "ios", "Packages", "WaypointsKit", "Sources")

# A Swift string literal that may contain interpolations with up to three levels of
# nested parentheses (e.g. \(Set(list.map(\.id)).count)).
P1 = r'\([^"()\n]*\)'
P2 = r'\((?:[^"()\n]|%s)*\)' % P1
P3 = r'\((?:[^"()\n]|%s)*\)' % P2
EXPR = r'\\\((?:[^"()\n]|%s)*\)' % P3
LIT = r'"((?:[^"\\\n]|\\[^(\n]|%s)*)"' % EXPR

# Calls whose literal argument is user-facing copy (DesignSystem components take LocalizedStringKey).
COMPONENTS = ("Text|PrimaryButton|SecondaryButton|QuietButton|DestructiveButton|EmptyState|SectionLabel|"
              "Field|Chip|NavRow|Button|Label|Toggle|Link|ToastMessage|ErrorState|Sheet|Banner|Menu")
PATTERNS = [
    re.compile(r'\b(?:%s)\(\s*%s' % (COMPONENTS, LIT)),
    re.compile(r'String\(localized:\s*%s' % LIT),
    re.compile(r'LocalizedStringKey\(\s*%s' % LIT),
    re.compile(r'\b(?:label|prompt|actionTitle|confirmTitle|consequence|title|subtitle|placeholder|noneTitle):\s*%s' % LIT),
    re.compile(r'\.(?:navigationTitle|accessibilityLabel|accessibilityHint|alert|confirmationDialog)\(\s*%s' % LIT),
    # Copy chosen by a condition or held in a String before it is shown: both arms of a ternary,
    # switch arms, and assignments. Sentence-case literals only, so identifiers stay out.
    re.compile(r'[?:]\s+%s' % LIT.replace('"(', '"((?=[A-Z][a-z\'])', 1)),
    re.compile(r'\b\w+\s+=\s+%s' % LIT.replace('"(', '"((?=[A-Z][a-z\'])', 1)),
    # Option tuples like (0, "Going") in SegmentedSwitch and similar pickers.
    re.compile(r'[(,]\s*%s' % LIT.replace('"(', '"((?=[A-Z][a-z\'])', 1)),
]
SKIP = ("Core/Preview", "DesignSystem/Gallery", "AppShell/DebugLinks", "Backend", "GatewayAPI", "WireProtocol")

# String contexts, where a bare literal would be shown as written and never looked up.
SENTENCE = LIT.replace('"(', '"((?=[A-Z][a-z\'])', 1)
STRING_CONTEXTS = [
    re.compile(r'(\b(?:self\.)?(?:\w*[eE]rror|\w*[mM]essage|notice)\s+=\s+)%s(?=\s*$)' % SENTENCE, re.M),
    re.compile(r'(\bfallback:\s+)%s' % SENTENCE),
    re.compile(r'(^\s*static let \w+\s+=\s+)%s(?=\s*$)' % SENTENCE, re.M),
    re.compile(r'(^\s*case [^"\n]*:\s+)%s(?=\s*$)' % SENTENCE, re.M),
]
INTERP = re.compile(EXPR)

# SwiftUI's LocalizedStringKey picks the format specifier from the interpolation's
# type: %@ for objects/strings, %lld for integers, %f for floating point. The
# extractor cannot see types, so an interpolated literal yields every specifier
# combination (bounded) and each variant is a catalog key. Values keep %@
# placeholders, which format any argument type.
SPECIFIERS = ("%@", "%lld", "%f")
MAX_VARIANTS = 32


def key_of(literal: str) -> str | None:
    if not re.search(r'[A-Za-z]', literal) or literal.startswith(("http", "waypoints:", "mailto:")):
        return None
    if re.fullmatch(r'[a-z0-9_.]+', literal) and "." in literal:      # symbol names, keys
        return None
    return literal


def unescape(s: str) -> str:
    """The runtime text of a Swift literal body: \\" \\\\ \\n \\t, in one pass so "\\\\n" stays a backslash and n."""
    return re.sub(r'\\(["\\nt])', lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), s)


def key_variants(literal: str) -> set[str]:
    """All catalog keys a literal can produce: %@ base plus specifier variants."""
    matches = list(INTERP.finditer(literal))
    n = len(matches)
    if n == 0 or n > 3 or 3 ** n > MAX_VARIANTS:
        # Beyond the variant budget: emit %@ plus uniform-typed fallbacks so that
        # e.g. an all-int literal still hits the catalog (Swift emits typed keys).
        return {unescape(INTERP.sub(spec, literal)) for spec in SPECIFIERS}
    parts = INTERP.split(literal)
    out = set()
    for combo in itertools.product(SPECIFIERS, repeat=n):
        s = parts[0]
        for i, spec in enumerate(combo):
            s += spec + parts[i + 1]
        out.add(unescape(s))
    return out


def keys_in(text: str) -> set[str]:
    out = set()
    for p in PATTERNS:
        for m in p.finditer(text):
            lit = key_of(m.group(1))
            if lit is not None:
                out |= key_variants(lit)
    return out


def apply_bundle(text: str) -> str:
    for p in STRING_CONTEXTS:
        text = p.sub(lambda m: '%sString(localized: "%s", bundle: .module)' % (m.group(1), m.group(2)), text)
    text = re.sub(r'\bText\(\s*%s\s*\)' % LIT, lambda m: 'Text("%s", bundle: .module)' % m.group(1), text)
    text = re.sub(r'String\(localized:\s*%s\s*\)' % LIT,
                  lambda m: 'String(localized: "%s", bundle: .module)' % m.group(1), text)
    return text


def main() -> None:
    apply = "--apply" in sys.argv
    union: dict[str, dict] = {}
    for module in sorted(os.listdir(ROOT)):
        src = os.path.join(ROOT, module)
        if not os.path.isdir(src):
            continue
        keys: set[str] = set()
        for dp, _, fns in os.walk(src):
            for fn in fns:
                if not fn.endswith(".swift"):
                    continue
                path = os.path.join(dp, fn)
                if any(skip in path.replace(os.sep, "/") for skip in SKIP):
                    continue
                with open(path, encoding="utf-8") as f:
                    text = f.read()
                keys |= keys_in(text)
                if apply:
                    new = apply_bundle(text)
                    if new != text:
                        with open(path, "w", encoding="utf-8") as f:
                            f.write(new)
        if not keys:
            continue
        res = os.path.join(src, "Resources")
        os.makedirs(res, exist_ok=True)
        cat_path = os.path.join(res, "Localizable.xcstrings")
        existing = {}
        if os.path.exists(cat_path):
            with open(cat_path, encoding="utf-8") as f:
                existing = json.load(f).get("strings", {})
        strings = {k: existing.get(k, {"extractionState": "manual"}) for k in sorted(keys)}
        with open(cat_path, "w", encoding="utf-8") as f:
            json.dump({"sourceLanguage": "en", "strings": strings, "version": "1.0"},
                      f, indent=2, ensure_ascii=False, sort_keys=True)
        print(f"{module:20s} {len(keys)} keys")
        for k, v in strings.items():
            if k in union and union[k] != v and v.get("localizations"):
                if union[k].get("localizations"):
                    print(f"  conflict: {k!r} is translated differently in {module}; the first one wins", file=sys.stderr)
                    continue
                union[k] = v
            union.setdefault(k, v)
    with open(APP_CATALOG, "w", encoding="utf-8") as f:
        json.dump({"sourceLanguage": "en", "strings": dict(sorted(union.items())), "version": "1.0"},
                  f, indent=2, ensure_ascii=False, sort_keys=True)
    print(f"{'App (union)':20s} {len(union)} keys")


if __name__ == "__main__":
    main()
