"""Measure exact punctuation insertions independently of the Swift generator."""
import json
import math
import sys
from pathlib import Path


def additions(original, proposal):
    signs = set()
    index = offset = 0
    inserted = False
    for ch in proposal:
        if index < len(original) and ch == original[index]:
            index += 1
            offset += len(ch.encode("utf-16-le")) // 2
            inserted = False
            continue
        terminal = index == len(original) and ch in ".?"
        comma = ch == "," and original[index:index + 1] == " "
        if inserted or not index or not original[index - 1].isalpha() or not (terminal or comma):
            raise ValueError("Недопустимое изменение исходной строки")
        signs.add((offset, ch))
        inserted = True
    if index != len(original):
        raise ValueError("Потерян исходный текст")
    return signs


def measure(examples, results, field):
    keys = [row["id"] for row in examples]
    if not keys or len(set(keys)) != len(keys) or keys != [row["id"] for row in results]:
        raise ValueError("Не совпадают примеры и ответы")
    tp = fp = fn = exact = offered = false_edits = 0
    for row, result in zip(examples, results):
        expected = additions(row["text"], row["expected"])
        actual = additions(row["text"], result[field])
        tp += len(expected & actual)
        fp += len(actual - expected)
        fn += len(expected - actual)
        exact += actual == expected
        offered += bool(actual)
        false_edits += bool(actual) and not expected
    return dict(total=len(keys), exact=exact, offered=offered, falseEditsOnKeep=false_edits,
                tp=tp, fp=fp, fn=fn, f1=2 * tp / (2 * tp + fp + fn) if tp + fp + fn else None)


def read_rows(filename):
    return [json.loads(line) for line in Path(filename).read_text(encoding="utf-8").splitlines()]


if __name__ == "__main__":
    examples, results = map(read_rows, sys.argv[1:])
    report = {name: measure(examples, results, name) for name in ("actual", "leader")}
    timings = sorted(row["milliseconds"] for row in results if row["count"] > 1)
    if timings:
        report["modelCalls"] = len(timings)
        for pct in (50, 95):
            report[f"p{pct}Ms"] = timings[math.ceil(pct * len(timings) / 100) - 1]
    print(json.dumps(report, indent=2, allow_nan=False))
