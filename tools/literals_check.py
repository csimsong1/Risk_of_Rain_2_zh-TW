"""確認 mods 檔的 literals 在新版 DLL 裡還找得到：literals_check.py <mod> <IL 匯出> [<IL 匯出> ...]

<mod> 是 mods 檔名，可以只寫一部分（例如 Kizuna）；IL 匯出是 ildump.ps1 的輸出。
外掛依「最外層類別的名稱」分組（plugin/HardcodedText.cs 的 InGroup），所以每條英文都要是
那個類別或它的巢狀類別裡某個方法的 ldstr；大小寫或標點差一個字，遊戲裡就翻不到。
walk 列出的分組例外：文字在模組啟動時就存進資料，只要整個 DLL 裡有就好。
找不到的條目會列出來，結束碼是 1。
"""
import json
import re
import sys

import _paths
from ildiff import load

HEADER = re.compile(r"^\S+(?:<.*?>)? (?P<type>[^ :]+)::")


def unescape(literal):
    """ildump 的 C# 跳脫字串 -> 原文。"""
    body = literal[1:-1]
    return re.sub(r'\\(.)', lambda m: {"n": "\n", "r": "\r", "t": "\t"}.get(m.group(1), m.group(1)), body)


def outer_class(method):
    """方法全名 -> 最外層類別的名稱（不含命名空間）。"""
    m = HEADER.match(method)
    if not m:
        return None
    return m.group("type").split("/")[0].rsplit(".", 1)[-1]


def strings_by_class(paths):
    by_class, every = {}, set()
    for path in paths:
        for method, body in load(path).items():
            group = outer_class(method)
            for ins in body:
                if ins.startswith("ldstr "):
                    s = unescape(ins[6:])
                    every.add(s)
                    by_class.setdefault(group, set()).add(s)
    return by_class, every


def find_mod(name):
    hits = [p for p in sorted(_paths.MODS.glob("*.json")) if name.lower() in p.stem.lower()]
    if len(hits) != 1:
        raise SystemExit(f"{name} 對到 {len(hits)} 個 mods 檔：{[p.stem for p in hits]}")
    return hits[0]


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    path = find_mod(sys.argv[1])
    data = json.load(open(path, encoding="utf-8"))
    by_class, every = strings_by_class(sys.argv[2:])
    walk = set(data.get("walk", []))
    missing = 0
    for group, entries in data.get("literals", {}).items():
        pool = every if group in walk else by_class.get(group, set())
        if group not in walk and group not in by_class:
            print(f"找不到類別 {group}（{len(entries)} 條）")
            missing += len(entries)
            continue
        for en in entries:
            if en not in pool:
                missing += 1
                print(f"{group}：找不到 {en[:100]!r}")
    total = sum(len(v) for v in data.get("literals", {}).values())
    print(f"{path.stem}：literals {total} 條，找不到 {missing} 條")
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
