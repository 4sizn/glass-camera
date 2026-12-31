#!/usr/bin/env python3
"""Fail when Korean interface text has no English or Japanese translation."""
import json, re, sys
from pathlib import Path

APP = Path(__file__).resolve().parent.parent/"QuadraCamera"
HANGUL = re.compile("[가-힣]")

used = {c["name"] for c in json.loads((APP/"Resources/quadra.json").read_text())["controls"]}
for file in APP.glob("*.swift"):
    code = re.sub(r"(?m)(^|\s)//.*$", "", file.read_text())
    for text in re.findall(r'"((?:[^"\\\n]|\\.)*)"', re.sub(r"\\\([^\n\"]*?\)(?=[^)])", "%@", code)):
        if HANGUL.search(text): used.add(text)

failed = False
def entries(path): return dict(re.findall(r'(?m)^"(.*)" = "(.+)";$', path.read_text()))
for language in ("ko", "en", "ja"):
    table = entries(APP/f"{language}.lproj/Localizable.strings")
    problems = [("missing", k) for k in sorted(used-set(table))]
    problems += [("unused", k) for k in sorted(k for k in set(table)-used if HANGUL.search(k))]
    problems += [("placeholder", k) for k, v in table.items() if k.count("%@") != v.count("%@")]
    problems += [("Korean left", k) for k, v in table.items() if language != "ko" and HANGUL.search(v)]
    for kind, key in problems: print(f"{language} {kind}: {key}"); failed = True
keys = {l: set(entries(APP/f"{l}.lproj/InfoPlist.strings")) for l in ("ko", "en", "ja")}
if not keys["ko"] == keys["en"] == keys["ja"]: print("InfoPlist keys differ"); failed = True
sys.exit("FAIL" if failed else print(f"PASS {len(used)} Korean strings translated into en and ja"))
