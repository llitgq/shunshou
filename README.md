<div align="center">

<img src="assets/logo.png" width="128" alt="顺手 Shunshou" align="middle">&nbsp;&nbsp;<img src="assets/divider.svg" height="112" alt="" align="middle">&nbsp;&nbsp;<img src="assets/spock-wave.gif" width="132" alt="瓦肯礼 🖖" align="middle">

# 顺手 Shunshou

**macOS 菜单栏小工具箱**

汇能于一 · 简去冗杂 · 应手而生

[官网](https://llit.cn/shunshou/) · [下载安装包](https://github.com/llitgq/shunshou/releases/latest)

</div>

---

围绕「简便」的 Mac 小工具合集：菜单栏常驻，点开即用，不用不打扰。原生 Swift 编写，本地优先，全程离线的功能不联网。

## 下载安装

从 [Releases](https://github.com/llitgq/shunshou/releases/latest) 下载最新的 dmg 安装包（如 `Shunshou-0.8.1.dmg`），要求 **macOS 15 及以上**。

1. 打开 dmg，把「顺手」拖进 Applications 文件夹
2. 首次打开若提示「无法验证开发者」（未签名应用的标准拦截，只需一次）：系统设置 → 隐私与安全性 → 拉到最下面 → 点「仍要打开」
3. 装好后在 app 引导下开三个系统开关（都在「系统设置 → 隐私与安全性」里，各拨一次即可）：

| 开关 | 谁要用它 |
|---|---|
| 屏幕录制 | 截图标注 / OCR 提字 / 截屏翻译 |
| 辅助功能 | 语音输入 / 贴边收纳 / 热键注入 |
| 麦克风 | 语音输入（只在按热键说话时收音，识别全在本机，说完即弃） |

## 功能一览

| 功能 | 说明 |
|---|---|
| 📷 截图标注 | ⌥A 框选 → 矩形/椭圆/箭头/画笔/文字/马赛克标注，回车即复制、可另存；支持长截图、贴图钉桌面 |
| 🔍 OCR 提字 | ⌥S 框选提字，中英文识别，可编辑卡片 |
| 🌐 截屏翻译 | ⌥T 框选即译：系统翻译引擎 / 自定义翻译接口（可多渠道并列），逐段原文译文对照 |
| 🎙️ 语音输入 | ⌥V 全程本地离线识别，双模型可切（极速/精准），说完直接打进光标处，支持词表纠错 |
| 🪟 贴边收纳 | 窗口拖到屏幕边缘收成小把手，碰边滑出，拖出自动解除 |
| 📋 剪贴板历史 | ⌘⇧V 呼出，搜索过滤、重复内容自动置顶 |
| 🚀 快捷启动 | 热键直达指定 app，支持连按两下与多目标冲突选择 |
| 🗜️ 图片工具 | 本地压缩 png/jpg/webp/heic/gif + 五种格式互转，批量处理 |
| 📁 查找大文件 | treemap 方块图 + 树形列表 + Top 100 排行，空间去哪儿了一目了然 |
| 🔎 即时文件搜索 | ⌥F 呼出秒搜浮窗（对标 Windows [Everything](https://www.voidtools.com/) 的文件名即时搜索）：索引常驻、输入即搜（72 万文件毫秒级命中）；文件系统实时增量更新（新建/改名/删除秒级生效）、重启免重扫秒恢复；语法：空格 AND · `ext:png;jpg` · `size:>100mb` · `dm:today` / `dm:2026-01-01..2026-06-30` · `*通配*` · `!排除` · `a|b` · `/路径` 过滤；排序可切名称/大小/修改时间 |

## 设计理念

- 🔒 **数据不出本机** — 语音识别、文字识别、翻译缓存全在本地完成，不上传任何数据
- 🍂 **轻巧不打扰** — 菜单栏常驻，随点随开；不弹广告、不推通知
- 🫶 **免费且开源** — 全部功能免费，源代码开放

## 编译

- 要求：macOS 15+，Swift 5.9
- `swift build -c release`
- 语音功能依赖 sherpa-onnx 静态库（`Vendor/` 内置封装层与链接配置，拉取方式见 Vendor 说明）

## 打包

- `zsh scripts/build-app.sh --dmg` — 产出 `build/顺手.app` + `dist/顺手-<版本>.dmg`（拖拽安装式，含首次打开说明）
- 版本号在脚本头部维护（`VERSION` / `BUILD`），图标 extra 装饰默认带绿点

## 关于

- 作者：LLITGQ（[github.com/llitgq](https://github.com/llitgq)）
- 微信：SDCEWAN
