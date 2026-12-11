# -*- coding: utf-8 -*-
"""把 MapRoute 写进 godot.log 的分析结果画成 ASCII 图，方便和游戏里的地图对照。

用法：
    py tools/render.py                     # 读最新的 godot.log
    py tools/render.py <log 路径>
"""
import os
import re
import sys

LOG_DEFAULT = os.path.join(os.environ["APPDATA"], "SlayTheSpire2", "logs", "godot.log")
GLYPH = {"火": "火", "商": "商", "精": "精", "宝": "宝", "怪": "怪", "B": "B", "A": "A", "?": "?"}
ROUTES = [("篝火最多", "1"), ("精英最多", "2"), ("商店最靠后", "3")]


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else LOG_DEFAULT
    raw = open(path, encoding="utf-8", errors="replace").read().splitlines()

    # 只看最后一块分析（最新一局）
    start = None
    for i, line in enumerate(raw):
        if "===== 地图分析" in line:
            start = i
    if start is None:
        print("日志里没有 [MapRoute] 地图分析")
        return 1
    block = [l for l in raw[start:] if "[MapRoute]" in l]

    rows = {}
    paths = {}
    header = ""
    for line in block:
        m = re.search(r"\[MapRoute\] r\s*(\d+) (\S+)\s*$", line)
        if m:
            rows[int(m.group(1))] = m.group(2)
            continue
        m = re.search(r"\[MapRoute\] (篝火最多|精英最多|商店最靠后) 路径：(.+)$", line)
        if m:
            coords = [tuple(int(x) for x in p.strip().split(",")) for p in m.group(2).split("->")]
            paths[m.group(1)] = coords
            continue
        if "地图分析" in line:
            header = line.split("[MapRoute]", 1)[1].strip()
        elif any(k in line for k in ("篝火最多：", "精英最多：", "商店最靠后：")):
            print(line.split("[MapRoute]", 1)[1].strip())

    print(header)
    width = len(rows[max(rows)]) if rows else 7
    cols = "    " + "".join(f" {c}  " for c in range(width))
    for row in sorted(rows):
        cells = "".join(f" {ch}  " if ch != "." else " .  " for ch in rows[row])
        print(f"r{row:>2} {cells}")
    print(cols)

    for label, mark in ROUTES:
        if label not in paths:
            continue
        on = set(paths[label])
        print(f"\n== {label} ==")
        for row in sorted(rows):
            cells = "".join("  # " if (c, row) in on else (" .  " if ch == "." else f" {ch}  ")
                            for c, ch in enumerate(rows[row]))
            print(f"r{row:>2} {cells}")

    # 合并视图：格子写节点类型，后面跟路线编号（1 篝火 2 精英 3 商店）
    if paths:
        marks = {}
        for label, mark in ROUTES:
            for c, r in paths.get(label, []):
                marks.setdefault((c, r), "")
                if mark not in marks[(c, r)]:
                    marks[(c, r)] += mark
        print("\n== 合并（火/精/商/宝/怪/? = 节点类型，紧跟的数字 = 属于哪条路线）==")
        for row in sorted(rows):
            cells = "".join(
                f"{(ch if ch != '.' else ' ')}{marks.get((c, row), '.')}  " for c, ch in enumerate(rows[row])
            )
            print(f"r{row:>2} {cells}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
