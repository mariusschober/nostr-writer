#!/usr/bin/env python3
"""Reads every sentence the app can say and fails on what it should never say.

The words of an app are part of it: they are calm, exact and short, and they tell
where the text is before they tell what happened. This finds the slips; whether a
sentence is good, somebody has to read.
    words.py          check
    words.py --list   print every sentence, for reading
"""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
sources = [*sorted((root / "NostrWriter").rglob("*.swift")), *sorted((root / "Packages").glob("*/Sources/**/*.swift"))]

# What must stay, and why.
allowed = {
}

rules = [
    (r"\.\.\.", "three dots instead of …"),
    (r"(?<=\w)'(?=\w)|\"", "a straight quote"),
    (r"!(?!\[)", "an exclamation mark"),
    (r"(?i)\b(please|sorry|oops|successfully|invalid|error|sync|syncing|synced)\b", "a word of machines, or a plea"),
    (r"(?i)\bfailed to\b|\bdata loss\b", "a word of machines"),
]
# Words written as names wherever they stand.
names = set("Nostr Writer Mac Finder Settings Keychain Markdown Word Help Nostr’s I Esc Return Tab Undo PDF Notes Safari Shortcuts Spotlight Siri iCloud Drive Google Dropbox Clara Voss".split())
silent = re.compile(r"accessibilityIdentifier|setAccessibilityIdentifier|NSLog|Logger|\blog\.|fatalError|precondition|assert|forKey|UserDefaults|NSRegularExpression|try! Regex|environment\[|Notification\.Name|DispatchQueue\(|identifier:|\.sql|execute\(|prepare\(|reason:")


def literals(text):
    """Every string literal with the line it begins on; what is put in between is shown as ◦."""
    at, line = 0, 1
    while at < len(text):
        two = text[at:at + 2]
        if two == "//":
            end = text.find("\n", at); at = len(text) if end < 0 else end
        elif two == "/*":
            end = text.find("*/", at); line += text.count("\n", at, end); at = end + 2
        elif text[at] == '"' or (text[at] == "#" and re.match(r'#+"', text[at:])):
            hashes = re.match(r"#*", text[at:]).group(); start = at + len(hashes); began = line
            mark = '"""' if text.startswith('"""', start) else '"'
            close, escape = mark + hashes, "\\" + hashes
            at = start + len(mark); said = []; inner = []
            while not text.startswith(close, at):
                if text.startswith(escape + "(", at):
                    at += len(escape) + 1; depth, begin = 1, at
                    while depth:
                        if text[at] == '"':
                            quote = '"""' if text.startswith('"""', at) else '"'
                            stop = at + len(quote)
                            nested = 0
                            while nested or not text.startswith(quote, stop):
                                if text.startswith("\\(", stop): nested += 1; stop += 2; continue
                                if nested and text[stop] == "(": nested += 1
                                if nested and text[stop] == ")": nested -= 1
                                stop += 2 if text[stop] == "\\" else 1
                            at = stop + len(quote); continue
                        depth += {"(": 1, ")": -1}.get(text[at], 0); at += 1
                    inner += literals(text[begin:at - 1]); said.append("◦")
                elif text.startswith(escape, at):
                    code = text[at + len(escape)]; at += len(escape) + 1
                    if code == "u": at = text.index("}", at) + 1; said.append("◦")
                    else: said.append({"n": "\n", "t": "\t", "\n": ""}.get(code, code))
                else:
                    said.append(text[at]); at += 1
            line += text.count("\n", start, at); at += len(close)
            yield began, "".join(said)
            for other, words in inner: yield began + other - 1, words
        else:
            line += text[at] == "\n"; at += 1


def is_said(words, code):
    if silent.search(code) or not re.search(r"[A-Za-z’]{2,}[ \n]+[a-zA-Z◦0-9“]", words): return False
    if re.search(r"^\s*(SELECT|INSERT|UPDATE|DELETE|CREATE|DROP|PRAGMA|BEGIN|COMMIT|ALTER|WITH|FROM|WHERE|AND|ORDER)\b|</?\w+[^>]*>|\w+: \w+;|\\[wsbdp]", words): return False
    return bool(re.match(r"[\s“‘(◦*#+-]*[A-Z0-9◦]", words)) or words.endswith((".", "…", "?"))


def problems(words, is_menu):
    # Signs of Markdown and its code are not read out.
    words = re.sub(r"`[^`\n]*`", "‘…’", words).replace("*", "")
    for sentence in [words] if len(words) <= 140 else re.split(r"(?<=[.?…:])\s+|\n", words):
        if len(sentence) > 140: yield f"a sentence of {len(sentence)} characters"
    for pattern, what in rules:
        if re.search(pattern, words): yield what
    parts = re.findall(r"[A-Za-z’]+", words)
    big = [word for word in parts[1:] if word[0].isupper() and word not in names and not word.isupper()]
    if not is_menu and len(parts) > 5 and not re.search(r"[.?:]", words) and len(big) >= 2 and len(big) >= (len(parts) - 1) * 0.6: yield "Capitals In Every Word"


found, count, used = [], 0, set()
for path in sources:
    text = path.read_text(); lines = text.split("\n"); name = str(path.relative_to(root))
    for line, words in literals(text):
        if not is_said(words, lines[line - 1]): continue
        count += 1
        if "--list" in sys.argv: print(f"{name}:{line}: {words!r}"); continue
        # Menus and the names of their windows are set as macOS sets them.
        is_menu = name.endswith("AppMenus.swift") or "menu" in lines[line - 1].lower() or "Button(" in lines[line - 1] or words.endswith("…")
        if words in allowed: used.add(words); continue
        found += [f"{name}:{line}: {what}: {words!r}" for what in problems(words, is_menu)]
for words in sorted(set(allowed) - used if "--list" not in sys.argv else []): found.append(f"words.py: nobody says this any more: {words!r}")
print("\n".join(found))
print(f"{'FAIL' if found else 'PASS'}: {count} sentences read, {len(found)} to change")
sys.exit(bool(found))
