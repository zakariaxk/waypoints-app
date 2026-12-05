#!/usr/bin/env python3
"""`make test-site`: every page in site/ is well-formed enough to ship. Prints PASS/FAIL per check."""
import html.parser, os, sys

ROOT = os.path.join(os.path.dirname(__file__), "..", "..", "site")
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}


class Page(html.parser.HTMLParser):
    def __init__(self):
        super().__init__()
        self.stack, self.errors, self.refs, self.tags, self.attrs = [], [], [], [], []

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        self.tags.append(tag)
        self.attrs.append((tag, a))
        for key in ("href", "src"):
            if a.get(key):
                self.refs.append(a[key])
        if tag not in VOID:
            self.stack.append(tag)

    def handle_endtag(self, tag):
        if tag in VOID:
            return
        if not self.stack or self.stack[-1] != tag:
            self.errors.append(f"unbalanced </{tag}> (open: {self.stack[-3:]})")
            if tag in self.stack:
                while self.stack.pop() != tag:
                    pass
            return
        self.stack.pop()


failures = 0


def check(ok, what):
    global failures
    print(("PASS " if ok else "FAIL ") + what)
    failures += not ok


pages = sorted(f for f in os.listdir(ROOT) if f.endswith(".html"))
check(bool(pages), "site has pages")
for name in pages:
    p = Page()
    p.feed(open(os.path.join(ROOT, name), encoding="utf-8").read())
    check(not p.errors and not p.stack, f"{name}: balanced markup {p.errors or ''}{p.stack or ''}")
    html_attrs = next((a for t, a in p.attrs if t == "html"), {})
    check(bool(html_attrs.get("lang")), f"{name}: <html lang>")
    check("title" in p.tags, f"{name}: <title>")
    check(any(t == "meta" and a.get("name") == "viewport" for t, a in p.attrs), f"{name}: viewport meta")
    check(not any(t == "script" and a.get("src") for t, a in p.attrs), f"{name}: no external scripts (PRD 2.1 rule 9)")
    check(all(t != "img" or a.get("alt") is not None for t, a in p.attrs), f"{name}: every <img> has alt")
    for ref in p.refs:
        if ref.startswith(("http://", "https://", "mailto:", "#")):
            continue
        path = ref.split("#")[0].split("?")[0]
        target = os.path.normpath(os.path.join(ROOT, path.lstrip("/")))
        ok = os.path.exists(target) or os.path.exists(target + ".html") or os.path.isdir(target)
        check(ok, f"{name}: link {ref} resolves")
check(os.path.exists(os.path.join(ROOT, ".well-known", "apple-app-site-association")), "AASA file present")
print(f"test-site: {failures} FAIL")
sys.exit(1 if failures else 0)
