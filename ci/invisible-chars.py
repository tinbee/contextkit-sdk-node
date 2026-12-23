#!/usr/bin/env python3
# Copied by ci-toolkit: edit there, not here.
"""Fails when a source file holds an invisible or bidi-control character.

Such a character is unreadable in a review and a diff, and it can disguise a reordered string
(Trojan Source) or carry hidden data. It matches the Unicode general categories Cf (format), Zl
(line separator) and Zp (paragraph separator), plus the other invisible characters listed in EXTRA,
and it scans the files git counts as part of the checkout, so a new file is checked before it is
staged. `.invisible-chars` is scanned too, with nothing allowed.

Run from the repository root:  python3 ci/invisible-chars.py
Exit 0: none found. Exit 1: found, one `file:line:column U+XXXX NAME` per line. Exit 2: it could
not run (not a git checkout, a bad .invisible-chars).

An optional `.invisible-chars` at the root changes what it looks at, one directive per line:
    allow U+200D U+0600-U+0605   a code point or a range that is allowed (emoji joiner, Arabic marks)
    ext .kt .proto               more extensions to scan
    skip docs/generated/*        a path glob to leave out (`*` also crosses `/`)
    all                          read every text file (no NUL byte in the first 8 KB), not just the
                                 known source files; `skip` still applies
Blank lines and `#` comments are ignored. Lines end at a line feed only, and a control character in
the file is an error, so nothing can hide in it.
"""
import fnmatch
import os
import re
import subprocess
import sys
import unicodedata

CATEGORIES = {"Cf", "Zl", "Zp"}
# Invisible characters outside those categories (Unicode's Default_Ignorable_Code_Point, which the
# standard library does not expose): the combining grapheme joiner, the Hangul fillers, the Khmer
# and Mongolian invisible vowels and selectors, variation selectors 1 to 14, the unassigned code
# points Unicode reserves as invisible (U+2065, U+FFF0 to U+FFF8) and all of plane 14 past the
# tags and the variation selectors supplement (U+E0000 to U+E0FFF). The two selectors every emoji
# carries, U+FE0E and U+FE0F, are PRESENTATION.
EXTRA = [
    (0x034F, 0x034F), (0x115F, 0x1160), (0x17B4, 0x17B5), (0x180B, 0x180D), (0x180F, 0x180F),
    (0x2065, 0x2065), (0x3164, 0x3164), (0xFE00, 0xFE0D), (0xFFA0, 0xFFA0), (0xFFF0, 0xFFF8),
    (0xE0000, 0xE0FFF),
]
PRESENTATION = (0xFE0E, 0xFE0F)
KEYCAP = "\u20e3"
# Emoji bases (Unicode's emoji-variation-sequences.txt) that are not category So: left-right arrow,
# the two curved arrows (Sm), and the double exclamation, !?, wavy dash and part alternation mark.
EMOJI_BASES = "\u2194\u2934\u2935\u203c\u2049\u3030\u303d"
EXTENSIONS = {
    ".astro", ".bash", ".bat", ".c", ".cc", ".cfg", ".cjs", ".clj", ".cmd", ".conf", ".cpp", ".cs", ".css", ".cts",
    ".cxx", ".dart", ".env", ".erl", ".ex", ".exs", ".go", ".gql", ".gradle", ".graphql", ".h", ".hcl",
    ".hh", ".hpp", ".hs", ".html", ".ini", ".j2", ".java", ".js", ".json", ".jsx", ".kt", ".kts", ".lua",
    ".m", ".md", ".mdx", ".mjs", ".mk", ".mm", ".mod", ".mts", ".php", ".pl", ".plist", ".pm",
    ".properties", ".proto", ".ps1", ".py", ".r", ".rb", ".rs", ".scala", ".scss", ".sh", ".sql",
    ".svelte", ".swift", ".tf", ".tfvars", ".tmpl", ".toml", ".tpl", ".ts", ".tsx", ".txt", ".vim",
    ".vue", ".xml", ".yaml", ".yml", ".zig", ".zsh",
}
NAMES = {
    ".env", ".envrc", "Brewfile", "Dockerfile", "Gemfile", "Jenkinsfile", "Makefile", "Podfile", "Procfile",
    "Rakefile", "Vagrantfile", "justfile",
}
# Vendored and installed code is not ours to change.
SKIP = ["vendor/*", "*/vendor/*", "node_modules/*", "*/node_modules/*"]
CONFIG = ".invisible-chars"


class ConfigError(Exception):
    pass


def parse_codepoint(text):
    if not text.upper().startswith("U+"):
        raise ConfigError("expected U+XXXX, got %r" % text)
    try:
        return int(text[2:], 16)
    except ValueError:
        raise ConfigError("expected U+XXXX, got %r" % text)


def parse_config(text):
    """Returns (allowed ranges, extensions, skip globs, whether to read every text file)."""
    allowed, exts, skips, everything = [], set(EXTENSIONS), list(SKIP), False
    # Split on a line feed only: str.splitlines() and str.split() also break at U+2028, U+0085 and
    # the like, which would turn the rest of a comment into a directive nobody can see.
    for number, raw in enumerate(text.split("\n"), 1):
        raw = raw.rstrip("\r")
        for ch in raw:
            if unicodedata.category(ch) == "Cc" and ch != "\t":
                raise ConfigError("%s:%d: a control character (U+%04X)" % (CONFIG, number, ord(ch)))
        words = [w for w in re.split(r"[ \t]+", raw.split("#", 1)[0]) if w]
        if not words:
            continue
        word, args = words[0], words[1:]
        if word == "all":
            if args:
                raise ConfigError("%s:%d: all takes no value" % (CONFIG, number))
            everything = True
        elif not args:
            raise ConfigError("%s:%d: %s needs a value" % (CONFIG, number, word))
        elif word == "allow":
            for arg in args:
                low, _, high = arg.partition("-")
                low = parse_codepoint(low)
                allowed.append((low, parse_codepoint(high) if high else low))
        elif word == "ext":
            for arg in args:
                if not arg.startswith("."):
                    raise ConfigError("%s:%d: an extension starts with a dot, got %r" % (CONFIG, number, arg))
                exts.add(arg.lower())
        elif word == "skip":
            skips.extend(args)
        else:
            raise ConfigError("%s:%d: unknown directive %r" % (CONFIG, number, word))
    return allowed, exts, skips, everything


def is_invisible(ch):
    cp = ord(ch)
    return (unicodedata.category(ch) in CATEGORIES or cp in PRESENTATION
            or any(low <= cp <= high for low, high in EXTRA))


def presentation_ok(text, i):
    """U+FE0E and U+FE0F are fine directly after a character that has an emoji form (a non-ASCII symbol
    of category So, the three arrows and the four punctuation characters in EMOJI_BASES), or after a
    keycap base (a digit, # or *) when U+20E3 follows. After a letter, a space, ASCII (`+`, `<`, `=`
    and the like are symbols too), another invisible character, at the start, or in a run, they could
    carry hidden data."""
    if i == 0:
        return False
    prev = text[i - 1]
    if prev in "0123456789#*":
        return text[i + 1:i + 2] == KEYCAP
    return ord(prev) >= 0x80 and (unicodedata.category(prev) == "So" or prev in EMOJI_BASES)


def scan_text(text, allowed=()):
    """Yields (line, column, code point) for each invisible character. Lines end at \\n only, so a
    line separator inside a line is reported, not treated as a break. A column counts characters, so a
    character outside the BMP is one."""
    line, column = 1, 0
    for i, ch in enumerate(text):
        column += 1
        if ch == "\n":
            line, column = line + 1, 0
        elif is_invisible(ch):
            cp = ord(ch)
            if cp in PRESENTATION and presentation_ok(text, i):
                continue
            if not any(low <= cp <= high for low, high in allowed):
                yield line, column, cp


def named_source(path, exts):
    base = os.path.basename(path)
    # A dotfile has no extension to splitext, so `.env` and `.env.local` are matched by name.
    return (base in NAMES or base.startswith(("Dockerfile.", ".env.")) or
            os.path.splitext(base)[1].lower() in exts)


def tracked_files():
    out = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        stdout=subprocess.PIPE, check=True,
    ).stdout
    return sorted({p.decode("utf-8", "surrogateescape") for p in out.split(b"\0") if p})


def report(path, data, allowed):
    count = 0
    for line, column, cp in scan_text(data.decode("utf-8", "replace"), allowed):
        count += 1
        print("%s:%d:%d U+%04X %s" % (path, line, column, cp, unicodedata.name(chr(cp), "(unnamed)")))
    return count


def main():
    try:
        top = subprocess.run(["git", "rev-parse", "--show-toplevel"], stdout=subprocess.PIPE, check=True)
        os.chdir(top.stdout.decode().strip())
        config = open(CONFIG, "rb").read() if os.path.exists(CONFIG) else b""
        allowed, exts, skips, everything = parse_config(config.decode("utf-8"))
        files = tracked_files()
    except (subprocess.CalledProcessError, FileNotFoundError, ConfigError, UnicodeDecodeError) as err:
        print("invisible-chars: could not run: %s" % err, file=sys.stderr)
        return 2

    found = report(CONFIG, config, ())  # the file that allows things allows nothing in itself
    for path in files:
        # A tracked file deleted from disk, a symlink and a submodule are not files to read.
        if path == CONFIG or any(fnmatch.fnmatchcase(path, pattern) for pattern in skips):
            continue
        if os.path.islink(path) or not os.path.isfile(path):
            continue
        named = named_source(path, exts)
        if not (everything or named or "." not in os.path.basename(path)):
            continue
        with open(path, "rb") as handle:
            data = handle.read()
        # A known source file is always read, NUL or not, and so is a script (it starts with #!).
        # Any other file is read only under `all`, and then only if it does not look binary.
        if not named and not data.startswith(b"#!"):
            if not everything or b"\0" in data[:8192]:
                continue
        found += report(path, data, allowed)
    if found:
        print("invisible-chars: %d found. Remove them, or allow a code point in %s." % (found, CONFIG), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
