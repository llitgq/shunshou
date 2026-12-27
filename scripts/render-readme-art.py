#!/usr/bin/env python3
# render-readme-art.py — README 配图生成器(本地工具,不入公开仓库)
# 产出 assets/{why,overview,everysearch,hotkeys}.svg + /tmp QA png
# 用法: python3 scripts/render-readme-art.py [--qa]
#
# 设计原则:UI 复刻而非插画装饰(按 PanelView/EverySearchWindow 源码规格);
# 品牌色沿用图标(石板蓝渐变 + #33C759 绿点);文本多级透明度与 app 一致。
# QA:cairosvg 渲染 PNG 时把字体栈换成 Noto(沙盒无 PingFang),浏览器端用系统栈。

import base64, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
A = os.path.join(ROOT, "assets")
QA = os.environ.get("QA_DIR", "/tmp/readme-art-qa")

FONT = "-apple-system, BlinkMacSystemFont, 'PingFang SC', 'Hiragino Sans GB', 'Microsoft YaHei', 'Noto Sans SC', sans-serif"
MONO = "'SF Mono', 'JetBrains Mono', Menlo, Consolas, 'Noto Sans Mono CJK SC', monospace"
QA_FONT = "'Noto Sans CJK SC'"
QA_MONO = "'Noto Sans Mono CJK SC'"

logo_b64 = base64.b64encode(open("/tmp/logo132.png", "rb").read()).decode()
LOGO = f"data:image/png;base64,{logo_b64}"

TXT = "#F0F1F5"      # 主文字
GREEN = "#33C759"    # 品牌绿(状态点/收敛线)
GOLD = "#E8B93E"     # 会员/价格标
RED = "#E4695F"      # 痛点红(内存/冲突)
CARD = "#242836"     # 卡面
PLATE = "#1E2230"    # 深盘
INK = "#C9D0DE"      # 图标笔画


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def T(x, y, s, size=12, fill=TXT, op=0.9, w=400, anchor="start", mono=False, ls=0):
    f = MONO if mono else FONT
    fw = f' font-weight="{w}"' if w != 400 else ""
    fa = f' text-anchor="{anchor}"' if anchor != "start" else ""
    fl = f' letter-spacing="{ls}"' if ls else ""
    return (f'<text x="{x}" y="{y}" font-family="{f}" font-size="{size}" '
            f'fill="{fill}" fill-opacity="{op}"{fw}{fa}{fl}>{esc(s)}</text>')


def R(x, y, w, h, rx=0, fill="none", fo=1, stroke="none", so=1, sw=1):
    s = f'<rect x="{x}" y="{y}" width="{w}" height="{h}"'
    if rx:
        s += f' rx="{rx}"'
    s += f' fill="{fill}" fill-opacity="{fo}"'
    if stroke != "none":
        s += f' stroke="{stroke}" stroke-opacity="{so}" stroke-width="{sw}"'
    return s + "/>"


def keycap(x, y, w, h, label, sub=None, fs=13, hot=False):
    """macOS 风键帽:底缘暗边 + 顶部高光"""
    c = []
    c.append(R(x, y + 2.5, w, h, rx=min(w, h) * 0.22, fill="#141722", fo=0.9))
    c.append(R(x, y, w, h, rx=min(w, h) * 0.22, fill="#262B3B",
               stroke="#FFFFFF", so=0.14, sw=1))
    c.append(f'<line x1="{x+4}" y1="{y+1.5}" x2="{x+w-4}" y2="{y+1.5}" '
             f'stroke="#FFFFFF" stroke-opacity="0.07" stroke-width="1"/>')
    cx = x + w / 2
    if sub:
        c.append(T(cx, y + h / 2 - 3, sub, size=fs - 5, op=0.5, anchor="middle", mono=True))
        c.append(T(cx, y + h / 2 + fs * 0.62, label, size=fs, op=0.95, w=600, anchor="middle", mono=True))
    else:
        c.append(T(cx, y + h / 2 + fs * 0.36, label, size=fs, op=0.95, w=600, anchor="middle", mono=True))
    return "".join(c)


def estimating_w(s, size, mono=False):
    """粗略字宽:全角=1em,半角≈0.55em(mono 0.6)"""
    k = 0.6 if mono else 0.55
    em = 0
    for ch in s:
        o = ord(ch)
        em += 1.0 if o > 0x2E7F else k
    return em * size


# ─────────────────────────── 图标字形(16×16 线稿,1.6 圆头) ───────────────────
def glyph(name, x, y, s=1.0):
    p = f'transform="translate({x},{y}) scale({s})" fill="none" stroke="{INK}" stroke-opacity="0.82" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"'
    g = {
        "edge":      f'<g {p}><path d="M10 3.5 H4.5 C3.7 3.5 3 4.2 3 5 V11 C3 11.8 3.7 12.5 4.5 12.5 H10"/><path d="M12 5.5 l2.5 2.5 L12 10.5"/></g>',
        "shot":      f'<g {p}><path d="M2.5 6 V4 C2.5 3.4 2.9 3 3.5 3 H6 M10 3 H12.5 C13.1 3 13.5 3.4 13.5 4 V6 M13.5 10 V12 C13.5 12.6 13.1 13 12.5 13 H10 M6 13 H3.5 C2.9 13 2.5 12.6 2.5 12 V10"/><circle cx="8" cy="8" r="1.4"/></g>',
        "ocr":       f'<g {p}><rect x="2.5" y="3" width="11" height="10" rx="1.6"/><text x="8" y="11" font-family="{FONT}" font-size="7.5" fill="{INK}" fill-opacity="0.9" text-anchor="middle" font-weight="600">文</text></g>',
        "xlate":     f'<g {p}><path d="M3 5.5 H12.5 M10.5 3.5 L12.7 5.5 L10.5 7.5"/><path d="M13 10.5 H3.5 M5.5 8.5 L3.3 10.5 L5.5 12.5"/></g>',
        "select":    f'<g {p}><path d="M8 2.5 V13.5 M6 4.2 L8 2.5 L10 4.2 M6 11.8 L8 13.5 L10 11.8"/><path d="M2.8 8 H5.2 M10.8 8 H13.2"/></g>',
        "mic":       f'<g {p}><rect x="6.3" y="2.5" width="3.4" height="6" rx="1.7"/><path d="M4.5 8.2 C4.5 10.4 6 12 8 12 C10 12 11.5 10.4 11.5 8.2 M8 12 V14 M5.6 14 H10.4"/></g>',
        "clip":      f'<g {p}><rect x="3.5" y="3.2" width="9" height="10.3" rx="1.5"/><rect x="6" y="1.8" width="4" height="2.6" rx="1.2"/><path d="M6.2 7.5 H9.8 M6.2 10 H9.8"/></g>',
        "image":     f'<g {p}><rect x="2.5" y="3.5" width="11" height="9" rx="1.5"/><circle cx="10.8" cy="6" r="1"/><path d="M4.2 11.2 L6.8 8.6 L8.6 10.2 L10.6 8.4 L12.3 10"/></g>',
        "treemap":   f'<g {p}><rect x="2.5" y="2.5" width="6.5" height="6.5"/><rect x="10" y="2.5" width="3.5" height="6.5"/><rect x="2.5" y="9.5" width="3.5" height="4"/><rect x="6.5" y="9.5" width="7" height="4"/></g>',
        "search":    f'<g {p}><circle cx="7" cy="7" r="4.3"/><path d="M10.3 10.3 L13.6 13.6"/></g>',
        "bolt":      f'<g {p}><path d="M9.2 2 L4.6 9 H7.8 L6.8 14 L11.4 7 H8.3 Z"/></g>',
        "pdf":       f'<g {p}><path d="M4 1.8 H9.3 L12.3 4.8 V14.2 H4 Z"/><path d="M9.3 1.8 V4.8 H12.3"/><path d="M6 8 H10.3 M6 10.3 H10.3"/></g>',
        "dir":       f'<g {p}><path d="M2 4.2 H6 L7.4 5.6 H14 V13.2 H2 Z"/></g>',
    }
    return g[name]


# ═══════════════════════════ 图 1:痛点 why.svg ═══════════════════════════
def svg_why():
    W, H = 980, 560
    c = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="{FONT}">']
    c.append(f'''<defs><linearGradient id="rcard" x1="0" y1="0" x2="1" y2="1">
<stop offset="0" stop-color="#232838"/><stop offset="1" stop-color="#2A2138"/></linearGradient>
<linearGradient id="conf" gradientUnits="userSpaceOnUse" x1="430" y1="0" x2="672" y2="0">
<stop offset="0" stop-color="{RED}" stop-opacity="0.1"/>
<stop offset="0.4" stop-color="{RED}" stop-opacity="0.55"/>
<stop offset="0.58" stop-color="{GREEN}" stop-opacity="0.5"/>
<stop offset="1" stop-color="{GREEN}" stop-opacity="0.6"/></linearGradient></defs>''')

    # 标题
    c.append(T(36, 44, "为什么做顺手", 17, w=650))
    c.append(T(145, 44, "——作者自己就是这么过来的", 11.5, op=0.5))

    # ── 左盘:以前的桌面 ──
    c.append(R(36, 72, 560, 416, rx=16, fill=PLATE, fo=0.98, stroke="#FFFFFF", so=0.08, sw=1))
    c.append(T(60, 104, "以前的桌面", 11.5, op=0.45, ls=1))
    c.append(T(60, 128, "每样都好用,合起来却很累", 15, w=600))

    chips = [
        ("截图标注工具", "会员 ¥98/年", "⌘⇧4 是它的", "常驻 260 MB", -5),
        ("OCR 提字工具", "订阅 ¥25/月", "⌃⌥O", "常驻 180 MB", 3),
        ("翻译工具", "会员", "⌘⇧Y", "常驻 210 MB", -2),
        ("语音输入工具", "订阅", "Fn Fn", "常驻 460 MB", 4),
        ("窗口管理工具", "买断 $9.99", "先按它再拖", "常驻 90 MB", -3),
        ("剪贴板历史", "订阅", "⇧⌘V 撞车", "常驻 120 MB", 2),
        ("文件搜索工具", "买断", "没有热键,点图标", "常驻 300 MB", -4),
    ]
    CW, CH = 158, 76
    pos = [(60, 152), (232, 158), (404, 150), (78, 246), (258, 252), (430, 244), (150, 346)]
    hot_pts = []
    for (name, tag, key, mem, rot), (cx, cy) in zip(chips, pos):
        g = [f'<g transform="rotate({rot} {cx + CW/2} {cy + CH/2})">']
        g.append(R(cx, cy, CW, CH, rx=10, fill="#262B3B", stroke="#FFFFFF", so=0.09, sw=1))
        tw = estimating_w(tag, 9) + 12
        g.append(R(cx + CW - tw - 10, cy + 10, tw, 17, rx=8.5, stroke=GOLD, so=0.5, sw=1))
        g.append(T(cx + CW - tw / 2 - 10, cy + 22, tag, 9, fill=GOLD, anchor="middle"))
        g.append(T(cx + 12, cy + 24, name, 12, w=600))
        g.append(T(cx + 12, cy + 46, key, 10, op=0.5, mono=True))
        g.append(T(cx + 12, cy + 63, mem, 10, fill=RED, op=0.8))
        g.append("</g>")
        c.append("".join(g))
        hot_pts.append((cx + CW, cy + 30 + rot * 0.6))

    # 乱麻线:盘内缠绕(红)→ 出盘后拉直收敛(绿),汇进右卡键帽行
    ry_list = [386, 392, 398, 404, 410, 416, 422]     # 七条线在键帽行的入口高度
    knots = [258, 322, 236, 344, 270, 300, 282]       # 乱麻区各线的缠绕高度
    for i, (hx, hy) in enumerate(hot_pts):
        ry = ry_list[i % len(ry_list)]
        kx = 508 + (i % 3) * 30                       # 乱麻区横向散布
        ky = knots[i % len(knots)]
        d = 46 if i % 2 == 0 else -52                 # 出芯片后先向上/下甩,制造交叉
        c.append(f'<path d="M{hx} {hy} '
                 f'C {hx + 34} {hy + d}, {kx - 44} {ky}, {kx} {ky} '
                 f'C {kx + 46} {ky}, 596 {ry - 26}, 626 {ry - 8} '
                 f'C 646 {ry + 2}, 654 {ry}, 684 {ry}" '
                 f'fill="none" stroke="url(#conf)" stroke-width="1.6" stroke-opacity="0.85"/>')

    # 左盘底部小结
    c.append(T(60, 460, "7 个后台常驻", 11.5, fill=RED, op=0.85))
    c.append(T(148, 460, "·", 11.5, op=0.4))
    c.append(T(162, 460, "一年四笔订阅/买断", 11.5, fill=GOLD, op=0.9))
    c.append(T(286, 460, "·", 11.5, op=0.4))
    c.append(T(300, 460, "七套快捷键各记各的", 11.5, fill=RED, op=0.85))
    c.append(T(60, 478, "价格为常见工具的示意区间,内存为常见量级", 9.5, op=0.35))

    # ── 右卡:顺手 ──
    c.append(R(660, 72, 284, 416, rx=16, fill="url(#rcard)", stroke="#FFFFFF", so=0.12, sw=1))
    c.append(f'<image x="762" y="104" width="80" height="80" href="{LOGO}"/>')
    c.append(T(802, 226, "顺手 Shunshou", 16.5, w=650, anchor="middle"))
    c.append(T(802, 248, "macOS 菜单栏工具箱", 10.5, op=0.5, anchor="middle"))
    for i, ln in enumerate(["11 个工具,一个图标", "一套 ⌥ 热键,顺手就按", "本地离线,数据不出本机", "免费 · 开源"]):
        c.append(T(802, 292 + i * 26, ln, 12.5, op=0.8 if i == 0 else 0.6, anchor="middle"))
    # 键帽行(与乱麻线收敛的 y 对齐)
    caps = [("A", "⌥"), ("S", "⌥"), ("T", "⌥"), ("V", "⌥"), ("F", "⌥"), ("⇧V", "⌘")]
    x = 686
    for lab, mod in caps:
        w = 58 if lab == "⇧V" else 34
        c.append(keycap(x, 382, w, 34, lab, sub=mod, fs=14))
        x += w + 10.5
    # 底部绿徽章
    c.append(R(748, 442, 108, 22, rx=11, fill=GREEN, fo=0.12))
    c.append(f'<circle cx="762" cy="453" r="3.5" fill="{GREEN}"/>')
    c.append(T(796, 457, "运行中", 10.5, fill=GREEN, anchor="middle"))

    # 底部一句话
    c.append(T(490, 534, "工具自由没有错,只是每一件都要单独付钱、单独吃内存、单独记快捷键——顺手把它们收进了一个菜单栏。",
               12.5, op=0.62, anchor="middle"))
    c.append("</svg>")
    return "".join(c)


# ═══════════════════════════ 图 2:功能总览 overview.svg ═══════════════════════════
def svg_overview():
    W, H = 1000, 864
    rows = [
        ("edge",    "贴边收纳",     None),
        ("shot",    "截图标注",     "⌥A"),
        ("ocr",     "OCR 提字",     "⌥S"),
        ("xlate",   "截屏翻译",     "⌥T"),
        ("select",  "划词翻译",     "可设"),
        ("mic",     "语音输入",     "⌥V"),
        ("clip",    "剪贴板历史",   "⌘⇧V"),
        ("image",   "图片工具",     None),
        ("treemap", "查找大文件",   None),
        ("search",  "即时文件搜索", "⌥F"),
        ("bolt",    "快捷启动",     "×2"),
    ]
    S = 1.5
    c = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="{FONT}">']
    c.append(f'<defs><filter id="sh" x="-12%" y="-8%" width="130%" height="120%"><feDropShadow dx="0" dy="10" stdDeviation="18" flood-color="#000000" flood-opacity="0.35"/></filter></defs>')
    c.append(f'<g transform="translate(60,28) scale({S})" filter="url(#sh)">')

    # 面板本体(300×560)
    c.append(R(0, 0, 300, 560, rx=14, fill=CARD, fo=0.97, stroke="#FFFFFF", so=0.13, sw=0.8))
    c.append(f'<image x="127" y="20" width="46" height="46" href="{LOGO}"/>')
    c.append(T(150, 86, "顺手而生", 15, w=650, anchor="middle", ls=1))
    c.append(T(150, 104, "汇能于一 · 简去冗杂", 10.5, op=0.5, anchor="middle"))
    c.append('<line x1="0" y1="120" x2="300" y2="120" stroke="#FFFFFF" stroke-opacity="0.12"/>')

    for i, (ic, name, hk) in enumerate(rows):
        y = 128 + i * 34
        sel = name == "即时文件搜索"
        if sel:
            c.append(R(6, y, 288, 32, rx=6, fill="#FFFFFF", fo=0.09))
        c.append(glyph(ic, 18, y + 8, 1.0))
        c.append(T(46, y + 20, name, 12.5, w=500, op=0.92))
        if hk:
            w = estimating_w(hk, 9.5, mono=True) + 14
            c.append(R(288 - w, y + 8, w, 17, rx=5, fill="#FFFFFF", fo=0.07, stroke="#FFFFFF", so=0.12, sw=0.8))
            c.append(T(288 - w / 2, y + 20, hk, 9.5, op=0.8, anchor="middle", mono=True))
    c.append('<line x1="0" y1="550" x2="300" y2="550" stroke="#FFFFFF" stroke-opacity="0.12"/>')
    c.append(T(150, 534, "顺手好用?请作者喝杯咖啡 ☕", 10.5, op=0.5, anchor="middle"))
    c.append(R(104, 4, 92, 24, rx=12, fill=GREEN, fo=0))
    c.append("</g>")

    # 面板底部的运行中徽章(画在 transform 外以精确对齐)
    px, py = 60, 28
    bw, bh = 92, 24
    bx, by = px + (300 * S - bw) / 2, py + 560 * S - bh - 8
    c.append(R(bx, by, bw, bh, rx=12, fill=GREEN, fo=0.13))
    c.append(f'<circle cx="{bx + 14}" cy="{by + bh/2}" r="3.5" fill="{GREEN}"/>')
    c.append(T(bx + bw / 2 + 8, by + bh / 2 + 4, "运行中", 10.5, fill=GREEN, anchor="middle"))

    # ── 右侧注解(引线) ──
    def callout(ty, sy, l1, l2, l3=None):
        out = []
        out.append(f'<circle cx="514" cy="{sy}" r="2.5" fill="{INK}" fill-opacity="0.5"/>')
        out.append(f'<path d="M514 {sy} C 545 {sy}, 555 {ty - 14}, 584 {ty - 14}" fill="none" stroke="{INK}" stroke-opacity="0.3" stroke-width="1"/>')
        out.append(T(596, ty - 18, l1, 13.5, w=650))
        out.append(T(596, ty + 2, l2, 11.5, op=0.55))
        if l3:
            out.append(T(596, ty + 20, l3, 11.5, op=0.55))
        return "".join(out)

    c.append(callout(150, 28 + (26 + 46) * S, "点开即用,不用不打扰",
                     "菜单栏常驻,纯面板无 Dock 图标,十一个工具随手点"))
    c.append(callout(360, 28 + (128 + 5 * 34 + 16) * S, "语音、OCR 全程本机",
                     "识别不出机器,说完了、框完了就完事"))
    c.append(callout(660, 28 + (128 + 9 * 34 + 16) * S, "⌥F 即时文件搜索",
                     "对标 Windows Everything · 72 万文件毫秒级命中",
                     "索引常驻 · 新建/改名/删除秒级生效 · 重启免重扫"))
    c.append(T(960, 838, "面板为 0.8.1 实际 UI 的程序化复刻", 10.5, op=0.35, anchor="end"))
    c.append("</svg>")
    return "".join(c)


# ═══════════════════════════ 图 3:EverySearch everysearch.svg ═══════════════════════════
def svg_everysearch():
    W, H = 1000, 712
    S = 1.15
    c = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="{FONT}">']
    c.append(f'<defs><filter id="sh2" x="-8%" y="-8%" width="120%" height="126%"><feDropShadow dx="0" dy="8" stdDeviation="14" flood-color="#000000" flood-opacity="0.4"/></filter></defs>')

    win_x, win_y = 109, 30
    c.append(f'<g transform="translate({win_x},{win_y}) scale({S})" filter="url(#sh2)">')
    # 窗体 680×480
    c.append(R(0, 0, 680, 480, rx=12, fill=CARD, fo=0.97, stroke="#FFFFFF", so=0.16, sw=0.9))
    # 搜索栏
    c.append(glyph("search", 16, 12, 1.15))
    c.append(T(46, 28, "财报 ext:pdf size:>1mb", 13.5, op=0.95, mono=True))
    c.append(T(666, 27, "⌥F", 11, op=0.4, anchor="end", mono=True))
    c.append('<line x1="0" y1="43" x2="680" y2="43" stroke="#FFFFFF" stroke-opacity="0.2"/>')

    results = [
        ("pdf", "2026年度经营财报.pdf", "~/Documents/公司/2026", "8.4 MB", "3 天前", True),
        ("pdf", "Q4 财报(草稿).key", "~/Documents/公司/2026/Q4", "41.2 MB", "昨天", False),
        ("pdf", "2025年度经营财报.pdf", "~/Documents/公司/2025", "8.1 MB", "1 年前", False),
        ("pdf", "财报-模板.pages", "~/Documents/模板", "0.4 MB", "3 周前", False),
        ("dir", "财报归档/", "~/Documents/公司", "文件夹", "2 个月前", False),
        ("pdf", "去年财报(未审定).xlsx", "~/Downloads", "0.2 MB", "1 年前", False),
    ]
    for i, (ic, name, path, size, rel, sel) in enumerate(results):
        y = 52 + i * 47
        if sel:
            c.append(R(6, y - 4, 668, 44, rx=7, fill="#FFFFFF", fo=0.12))
        dir_tint = ic == "dir"
        c.append(glyph(ic, 18, y + 6, 1.0))
        c.append(T(46, y + 14, name, 12.5, w=500, op=0.9,
                   fill="#9FB4DC" if dir_tint else TXT))
        c.append(T(46, y + 31, path, 10.5, op=0.35))
        c.append(T(664, y + 14, size, 10.5, op=0.4, anchor="end"))
        c.append(T(664, y + 31, rel, 10.5, op=0.3, anchor="end"))

    # 状态行
    c.append('<line x1="0" y1="437" x2="680" y2="437" stroke="#FFFFFF" stroke-opacity="0.2"/>')
    c.append(T(14, 462, "216 条 · 2 ms", 11, op=0.4))
    c.append(T(120, 462, "索引 721,394 · 实时增量", 11, op=0.3))
    c.append(T(470, 462, "按修改时间 ▾", 11, op=0.45, anchor="start"))
    c.append(T(572, 462, "用户文件夹 ▾", 11, op=0.45, anchor="start"))
    c.append(f'<path d="M652 454 a5 5 0 1 0 0.01 0" fill="none" stroke="{TXT}" stroke-opacity="0.4" stroke-width="1.4"/><path d="M650 456 l3.4 3.4 M656.5 449.5 a4.6 4.6 0 0 1 0 6.5" fill="none" stroke="{TXT}" stroke-opacity="0.4" stroke-width="1.4"/>')
    c.append("</g>")

    # 语法芯片行
    chips = [("空格 = AND", False), ("ext:png;jpg", True), ("size:>100mb", True),
             ("dm:today", True), ("*通配*", True), ("!排除", True), ("a|b", True), ("/路径过滤", True)]
    widths = [estimating_w(s, 11, mono=True) + 22 for s, _ in chips]
    total = sum(widths) + (len(chips) - 1) * 10
    x = (W - total) / 2
    y = win_y + int(480 * S) + 26
    for (s, mono), w in zip(chips, widths):
        c.append(R(x, y, w, 27, rx=13.5, fill=CARD, fo=0.95, stroke="#FFFFFF", so=0.12, sw=1))
        c.append(T(x + w / 2, y + 17.5, s, 11, op=0.75, anchor="middle", mono=mono))
        x += w + 10
    c.append(T(W / 2, y + 62, "索引常驻内存,新建 / 改名 / 删除秒级生效;重启免重扫,秒恢复", 11.5, op=0.5, anchor="middle"))
    c.append(T(W / 2, y + 82, "窗口为实际 UI 复刻示意", 10, op=0.32, anchor="middle"))
    c.append("</svg>")
    return "".join(c)


# ═══════════════════════════ 图 4:热键条 hotkeys.svg ═══════════════════════════
def svg_hotkeys():
    W, H = 980, 208
    c = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="{FONT}">']
    c.append(T(40, 42, "顺手热键", 15, w=650))
    c.append(T(122, 42, "左手一排 ⌥,拇指顺手就按", 11.5, op=0.5))
    caps = [("A", "⌥", "截图标注", 64), ("S", "⌥", "OCR 提字", 64),
            ("T", "⌥", "截屏翻译", 64), ("V", "⌥", "语音输入", 64),
            ("F", "⌥", "即时搜索", 64), ("⇧V", "⌘", "剪贴板历史", 80)]
    gap = 30
    total = sum(w for *_, w in caps) + gap * (len(caps) - 1)
    x = (W - total) / 2
    for lab, mod, name, w in caps:
        c.append(keycap(x, 62, w, 62, lab, sub=mod, fs=22))
        c.append(T(x + w / 2, 152, name, 11.5, op=0.65, anchor="middle"))
        x += w + gap
    c.append(T(W / 2, 190, "贴边收纳 / 图片工具 / 查找大文件:点菜单栏图标即用,无需热键", 11, op=0.4, anchor="middle"))
    c.append("</svg>")
    return "".join(c)


def render(name, svg, qa):
    path = os.path.join(A, f"{name}.svg")
    with open(path, "w") as f:
        f.write(svg)
    if qa:
        os.makedirs(QA, exist_ok=True)
        qsvg = svg.replace(FONT, QA_FONT).replace(MONO, QA_MONO)
        qpath = "/tmp/qa_tmp.svg"
        with open(qpath, "w") as f:
            f.write(qsvg)
        out = os.path.join(QA, f"{name}.png")
        import cairosvg
        cairosvg.svg2png(url=qpath, write_to=out, scale=1.6)
        print("QA →", out)


if __name__ == "__main__":
    qa = "--qa" in sys.argv
    for name, fn in [("why", svg_why), ("overview", svg_overview),
                     ("everysearch", svg_everysearch), ("hotkeys", svg_hotkeys)]:
        render(name, fn(), qa)
    print("done")
