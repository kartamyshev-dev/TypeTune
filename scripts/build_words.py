#!/usr/bin/env python3
"""Word forms for the typo candidates (build 35): Hunspell ru_RU by A. I. Lebedev, expanded, and Words/ru-extra.txt.

build_words.py DIR OUT     DIR holds ru_RU.dic and ru_RU.aff (LibreOffice/dictionaries, ru_RU; not in Git, checked by SHA-256).
OUT: "TTWF2\\n", the number of keys from ru-extra.txt (4 bytes), those keys, then all the others: 40-bit keys, each part sorted, 5 bytes each,
big-endian (Sources/Decisions/WordForms.swift).
Only lower-case forms: names stay with the system's checker."""
import collections, hashlib, pathlib, re, sys

SHA = {"ru_RU.dic": "f6047416a0204adbecf3a451b874ec8a97ee37e2cbc714466ef04d8dbcc0d6fc",
       "ru_RU.aff": "38ce7d4af78e211e9bafe4bf7e3d6a2c420591136cb738ec6648f8fdf6524cd7"}
MASK = (1 << 64) - 1


def key(word):
    h = 0xCBF29CE484222325
    for byte in word.encode():
        h = ((h ^ byte) * 0x100000001B3) & MASK
    h ^= h >> 32
    h = (h * 0xFF51AFD7ED558CCD) & MASK
    h ^= h >> 32
    return h & ((1 << 40) - 1)


def main(source, out):
    source = pathlib.Path(source)
    for name, sha in SHA.items():
        found = hashlib.sha256((source / name).read_bytes()).hexdigest()
        assert found == sha, f"{name}: {found}"
    rules = collections.defaultdict(list)
    for line in (source / "ru_RU.aff").read_text(encoding="utf-8").splitlines():
        p = line.split()
        if len(p) < 5 or p[0] not in ("SFX", "PFX"):
            continue
        strip, add = p[2].replace("0", ""), p[3].split("/")[0].replace("0", "")
        rules[p[1]].append((p[0], strip, add, re.compile(p[4] + "$" if p[0] == "SFX" else "^" + p[4])))

    def forms(word, flags):
        found = [word] + [word[:len(word) - len(s)] + a for f in flags for k, s, a, c in rules[f]
                          if k == "SFX" and word.endswith(s) and c.search(word)]
        return found + [a + x[len(s):] for f in flags for k, s, a, c in rules[f] if k == "PFX"
                        for x in found if x.startswith(s) and c.search(x)]

    flags, words = {}, set()
    for line in (source / "ru_RU.dic").read_text(encoding="utf-8").splitlines()[1:]:
        word, _, marks = line.strip().partition("/")
        if word:
            flags.setdefault(word, marks)
            words.update(forms(word, marks))
    picked = set()
    extra = pathlib.Path(__file__).resolve().parent.parent / "Words/ru-extra.txt"
    for line in extra.read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#"):
            word, *like = line.split()
            assert not like or flags.get(like[0]), f"no pattern {like}"
            picked.update(forms(word, flags[like[0]] if like else ""))
    first = sorted({key(w) for w in picked if w and w == w.lower()})
    rest = sorted({key(w) for w in words if w and w == w.lower()} - set(first))
    pathlib.Path(out).write_bytes(b"TTWF2\n" + len(first).to_bytes(4, "big") + b"".join(k.to_bytes(5, "big") for k in first + rest))
    print(f"own {len(first)}, all {len(first) + len(rest)}, bytes {pathlib.Path(out).stat().st_size}")
    return forms, flags


if __name__ == "__main__":
    forms, flags = main(sys.argv[1], sys.argv[2])
    if "--show" in sys.argv:
        for w in ("промпт концерт", "мёрж пляж", "фича дача", "репозиторий сценарий", "деплой музей", "кеш марш", "туннель портфель"):
            a, b = w.split(); print(a, sorted(set(forms(a, flags[b]))))
