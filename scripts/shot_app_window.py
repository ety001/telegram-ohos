#!/usr/bin/env python3
"""抓取 telegram-ohos 应用窗口的无损截图（HarmonyOS 2in1 / 手机 / 平板通用）。

为什么需要它：HarmonyOS 的 CLI 只提供「整屏」截图（uitest screenCap / snapshot_display /
devecocli ui screenshot），没有窗口级截图；整屏图里混着桌面、DevEco Studio 等无关内容，
既不能直接看效果，也无法按像素量尺寸。本脚本抓整屏后按应用 Night 主题调色板扫描出窗口
包围盒并裁掉四周，得到「纯应用内容」的 PNG（像素与 vp 的换算见 --json 输出的 density）。

用法：
    python3 scripts/shot_app_window.py /tmp/app.png
    python3 scripts/shot_app_window.py /tmp/app.png --scale 0.5   # 附带半尺寸缩略图
    python3 scripts/shot_app_window.py --json                     # 只输出 bbox / vp 尺寸
    python3 scripts/shot_app_window.py /tmp/app.png --full        # 保留整屏不裁

前置条件：
    - hdc 可用且已唯一连接一台设备（多设备时用 `hdc list targets` 后加 HDC_TARGET 环境变量指向）
    - 设备已解锁（锁屏时抓到的只是壁纸，见 SKILL.md 的坑）
    - 应用窗口在最前（被其他窗口遮挡时扫描不到，用 `aa start` 抬起来）

依赖：python3 + Pillow。
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

REMOTE_SHOT = '/data/local/tmp/_deveco_shot.png'

# 应用 Night 主题底色（与 entry/src/main/ets/pages/ChatUi.ets 对齐），用于定位窗口包围盒
PALETTE = [
    (14, 22, 33),    # CHAT_BG      #0E1621
    (23, 33, 43),    # LIST_BG      #17212B
    (43, 82, 120),   # BUBBLE_OUT / 选中行 #2B5278
    (36, 47, 61),    # SEARCH_BG    #242F3D
    (32, 43, 54),    # LIST_ROW_HOVER #202B36
]
TOLERANCE = 4


def sh(args):
    target = os.environ.get('HDC_TARGET')
    cmd = ['hdc'] + (['-t', target] if target else []) + args
    return subprocess.run(cmd, capture_output=True, text=True)


def grab(full_path):
    """抓整屏到本地文件；优先 uitest screenCap（无损 PNG），失败退回 snapshot_display。"""
    r = sh(['shell', 'uitest screenCap -p %s' % REMOTE_SHOT])
    if r.returncode != 0 or 'saved' not in (r.stdout + r.stderr).lower():
        r = sh(['shell', 'snapshot_display -f %s -t png' % REMOTE_SHOT])
        if r.returncode != 0:
            sys.exit('抓屏失败：%s%s' % (r.stdout, r.stderr))
    r = sh(['file', 'recv', REMOTE_SHOT, full_path])
    if r.returncode != 0 or not os.path.exists(full_path):
        sys.exit('图片回传失败：%s%s' % (r.stdout, r.stderr))


def density():
    """读设备逻辑密度（vp -> 物理像素倍数），失败返回 None。"""
    r = sh(['shell', 'hidumper -s DisplayManagerService -a -a'])
    m = re.search(r'\bDensity\s*[:=]\s*([0-9.]+)', r.stdout) or \
        re.search(r'VirtualPixelRatio\s*[:=]\s*([0-9.]+)', r.stdout)
    return float(m.group(1)) if m else None


def _hit(c):
    for t in PALETTE:
        if (abs(c[0] - t[0]) <= TOLERANCE and abs(c[1] - t[1]) <= TOLERANCE
                and abs(c[2] - t[2]) <= TOLERANCE):
            return True
    return False


def find_window_box(im):
    """按调色板定位应用窗口：先粗网格取「调色板占多数」的格子，再取最大连通块，
    最后在该块内做像素级精修。这样能排除桌面上同色小图标的干扰。"""
    px = im.load()
    w, h = im.size
    cell = 24
    gw, gh = w // cell, h // cell
    grid = bytearray(gw * gh)
    for gy in range(gh):
        row_base = gy * cell
        for gx in range(gw):
            hit = tot = 0
            for y in range(row_base, row_base + cell, 4):
                for x in range(gx * cell, gx * cell + cell, 4):
                    tot += 1
                    if _hit(px[x, y]):
                        hit += 1
            if tot and hit * 5 >= tot * 3:  # >=60% 命中
                grid[gy * gw + gx] = 1

    seen = bytearray(gw * gh)
    best = None
    for start in range(gw * gh):
        if not grid[start] or seen[start]:
            continue
        stack = [start]
        seen[start] = 1
        count = 0
        bx0, by0, bx1, by1 = gw, gh, -1, -1
        while stack:
            i = stack.pop()
            count += 1
            gx, gy = i % gw, i // gw
            bx0 = min(bx0, gx); bx1 = max(bx1, gx)
            by0 = min(by0, gy); by1 = max(by1, gy)
            for j in (i - 1, i + 1, i - gw, i + gw):
                if 0 <= j < gw * gh and grid[j] and not seen[j]:
                    nx, ny = j % gw, j // gw
                    if abs(nx - gx) + abs(ny - gy) == 1:
                        seen[j] = 1
                        stack.append(j)
        if best is None or count > best[0]:
            best = (count, bx0, by0, bx1, by1)

    if best is None or best[0] < 20:  # 窗口至少占 20 个格子
        return None

    _, bx0, by0, bx1, by1 = best
    # 格子边界只是粗估；且窗口外围散落的同色像素会造成误判。
    # 逐条扫描线找「连续 RUN 像素贴合调色板」的边缘位置，再取众数，抗噪且精确到 1px。
    cx0, cy0 = (bx0 + 1) * cell, (by0 + 1) * cell
    cx1, cy1 = min(w, bx1 * cell), min(h, by1 * cell)
    run = 16
    margin = 3 * cell  # 粗网格可能整体内缩 1 格以上，边缘搜索要留足余量

    def mode(vals):
        if not vals:
            return None
        counts = {}
        for v in vals:
            counts[v] = counts.get(v, 0) + 1
        return max(counts.items(), key=lambda kv: kv[1])[0]

    lefts, rights, tops, bottoms = [], [], [], []
    for y in range(cy0, cy1, 7):
        for x in range(max(0, cx0 - margin), cx1):
            if all(_hit(px[x + i, y]) for i in range(run) if x + i < w):
                lefts.append(x)
                break
        for x in range(min(w - 1, cx1 + margin), cx0, -1):
            if all(_hit(px[x - i, y]) for i in range(run) if x - i >= 0):
                rights.append(x)
                break
    for x in range(cx0, cx1, 7):
        for y in range(max(0, cy0 - margin), cy1):
            if all(_hit(px[x, y + i]) for i in range(run) if y + i < h):
                tops.append(y)
                break
        for y in range(min(h - 1, cy1 + margin), cy0, -1):
            if all(_hit(px[x, y - i]) for i in range(run) if y - i >= 0):
                bottoms.append(y)
                break

    l, t, r, b = mode(lefts), mode(tops), mode(rights), mode(bottoms)
    if None in (l, t, r, b) or r <= l or b <= t:
        # 退化时退回粗网格包围盒
        l, t, r, b = bx0 * cell, by0 * cell, min(w, (bx1 + 1) * cell) - 1, min(h, (by1 + 1) * cell) - 1
    return (l, t, r + 1, b + 1)


def main():
    ap = argparse.ArgumentParser(description='抓取 telegram-ohos 应用窗口无损截图')
    ap.add_argument('out', nargs='?', help='输出 PNG 路径')
    ap.add_argument('--scale', type=float, default=0, help='额外输出缩略图（如 0.5）')
    ap.add_argument('--full', action='store_true', help='保留整屏，不裁剪窗口')
    ap.add_argument('--json', action='store_true', help='只输出包围盒与 vp 尺寸')
    args = ap.parse_args()

    try:
        from PIL import Image
    except ImportError:
        sys.exit('缺少 Pillow：pip install pillow（或 python3 -m pip install --user pillow）')

    tmpdir = tempfile.mkdtemp(prefix='shot-app-')
    full = os.path.join(tmpdir, 'full.png')
    grab(full)
    im = Image.open(full).convert('RGB')

    box = (0, 0, im.size[0], im.size[1]) if args.full else find_window_box(im)
    if box is None:
        sys.exit('未找到应用窗口：设备可能锁屏，或窗口被其他窗口遮挡'
                 '（先解锁，再 `aa start -b <bundle> -a EntryAbility` 抬起应用）')

    d = density()
    info = {
        'display_px': list(im.size),
        'box_px': list(box),
        'window_px': [box[2] - box[0], box[3] - box[1]],
        'density': d,
        'window_vp': [round((box[2] - box[0]) / d, 1), round((box[3] - box[1]) / d, 1)] if d else None,
    }

    if args.json:
        print(json.dumps(info, ensure_ascii=False))
    if not args.out:
        return

    crop = im.crop(box)
    crop.save(args.out)
    if args.scale and args.scale > 0:
        thumb = os.path.splitext(args.out)[0] + '_thumb.png'
        crop.resize((max(1, int(crop.size[0] * args.scale)), max(1, int(crop.size[1] * args.scale)))).save(thumb)
        print('thumb ->', thumb)
    print('window ->', args.out, crop.size, 'px', info['window_vp'], 'vp')


if __name__ == '__main__':
    main()
