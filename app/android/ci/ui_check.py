#!/usr/bin/env python3
"""检查模拟器导出的界面结构：可点击区域是否不小于 48 dp，可点击的控件是否有朗读用的文字。

用法：ui_check.py <截图目录>
目录里要有 screenshots.sh 导出的 *.xml 和 density.txt。结果按 Markdown 输出。
这一步只报告，不让构建失败：导出的结构和真实的无障碍体验还没有在真机上对照过。
"""
import glob
import os
import re
import sys
import xml.etree.ElementTree as ET

PACKAGE = "app.sport.vbt"
MIN_DP = 48


def read_density(folder):
    """从 `wm density` 的输出里取每英寸点数，换算成每 dp 的像素数。读不到时按 420 算。"""
    try:
        text = open(os.path.join(folder, "density.txt"), encoding="utf-8").read()
    except OSError:
        return 420 / 160
    override = re.search(r"Override density:\s*(\d+)", text)
    physical = re.search(r"Physical density:\s*(\d+)", text)
    found = override or physical
    return int(found.group(1)) / 160 if found else 420 / 160


def bounds(node):
    m = re.match(r"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]", node.get("bounds", ""))
    return tuple(int(v) for v in m.groups()) if m else None


def label(node):
    """控件自己或它里面任何一层的文字、朗读标签或提示文字。"""
    for n in node.iter("node"):
        for key in ("text", "content-desc", "hint"):
            value = (n.get(key) or "").strip()
            if value:
                return value
    return ""


def check_file(path, density):
    """返回这一页的问题列表和检查过的可点击控件个数。"""
    problems = []
    count = 0
    min_px = MIN_DP * density - 1  # 留 1 像素的取整余量
    root = ET.parse(path).getroot()

    def walk(node, clip):
        nonlocal count
        b = bounds(node)
        if node.get("scrollable") == "true" and b:
            clip = b
        if node.get("clickable") == "true" and node.get("package") == PACKAGE and b:
            count += 1
            name = label(node)
            width, height = b[2] - b[0], b[3] - b[1]
            # 滚动区域边缘被裁掉一部分的控件，量到的不是它的真实大小，不判。
            clipped = clip is not None and (b[1] <= clip[1] or b[3] >= clip[3])
            if not name:
                problems.append(f"没有朗读用的文字：{node.get('class')} {node.get('bounds')}")
            if not clipped and (width < min_px or height < min_px):
                problems.append(f"点击区域 {width / density:.0f}×{height / density:.0f} dp，小于 {MIN_DP} dp：{name or node.get('class')}")
        for child in node.findall("node"):
            walk(child, clip)

    for top in root.findall("node"):
        walk(top, None)
    return problems, count


def main(folder):
    density = read_density(folder)
    files = sorted(glob.glob(os.path.join(folder, "*.xml")))
    print("## 界面自动检查")
    print()
    if not files:
        print("没有找到导出的界面结构，检查没有做。")
        return 0
    total = 0
    bad = 0
    lines = []
    for path in files:
        try:
            problems, count = check_file(path, density)
        except ET.ParseError as e:
            lines.append(f"- {os.path.basename(path)}：结构文件读不出来（{e}）")
            bad += 1
            continue
        total += count
        if count == 0:
            lines.append(f"- {os.path.basename(path)}：没有找到本应用的可点击控件，这一页没有检查到")
            bad += 1
        for p in problems:
            lines.append(f"- {os.path.basename(path)}：{p}")
        bad += len(problems)
    print(f"检查了 {len(files)} 个页面状态、{total} 个可点击控件，每 dp {density:.3f} 像素。")
    print()
    if bad == 0:
        print(f"可点击区域都不小于 {MIN_DP} dp，都有朗读用的文字。")
    else:
        print(f"发现 {bad} 处需要看一下：")
        print()
        print("\n".join(lines))
    print()
    print("截断、重叠和被系统栏遮挡要靠逐张看截图判断，这一步查不出来。")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "."))
