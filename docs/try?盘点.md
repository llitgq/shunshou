# try? 全仓盘点（阶段 2，2026-12-24）

> 76 处逐一标注。三类：**A=留**（吞得对：有降级/失败无所谓/调试设施）、
> **B=改**（需留痕或上抛，排入对应阶段）、**C=本阶段已改**。
> 原则：「绝不崩」不等于「静默」——失败可以吞，但必须留痕或走已设计的降级。

## Config.swift（7 处 → 全部 C）

| 行 | 场景 | 处置 |
|---|---|---|
| 108 | createDirectory | C/A：目录建失败后续写会失败留痕（写自愈兜住） |
| 111 | Data(contentsOf:) | C：读失败区分「不存在→迁移分支 / 损坏→留档」 |
| 112 | JSONDecoder | C：损坏留档 config.json.corrupt-<ts> + Log.e + 回默认 |
| 120 | moveItem 留档 | C：留档失败也 Log.e（最坏情况已知） |
| 155-156 | Hammerspoon 迁移读 | C/A：旧版迁移，失败=没装过 Hammerspoon，正常 |
| 170 | JSONEncoder | C：encode 失败 Log.e（数据本身坏，不置脏） |

## Voice/VocabStore.swift（4 处 → 3 A + 1 C）

| 行 | 场景 | 处置 |
|---|---|---|
| 34 | createDirectory | A：后续写有 VoiceLog 留痕（写侧本来就做得对） |
| 36-37 | 读+decode | **C：损坏留档 voice-vocab.json.corrupt-<ts>**（用户训练数据，同款静默重置面，本阶段顺手修） |
| 44 | JSONEncoder | A：已有 VoiceLog 留痕 |

## Voice/ModelDownloader.swift（9 处 → B，归阶段 3 #5「解压先移后删」条目一并改）

185 清旧目录 / 207-209 建工作目录+清残留 / 212 move 下载包 / 231-232 **删旧+移新（核心雷）** / 234 顺手清 / 241 兜底清
→ 231-232 必须 do-catch（失败置 .failed 不置 .ready）；185/207-209/212/234/241 顺带留痕。

## Capture/FreezeEditor.swift（4 处）+ Capture/ScrollShotManager.swift（10 处）

| 行 | 场景 | 处置 |
|---|---|---|
| FreezeEditor 104/108/114、ScrollShot 57/61 | 调试日志写 /tmp | A：调试设施 |
| ScrollShot 151/173/308/319/420 | Task.sleep | A |
| ScrollShot 194 | SC captureImage | A：guard 返回（失败提示归阶段 6 UI 反馈批） |
| ScrollShot 379、FreezeEditor 194 | 另存写盘 | **B（阶段 6）**：用户主动保存失败应有弹卡反馈 |
| ScrollShot 430 | 测试写盘 | A：`--scrolltest` 调试入口 |

## Capture/PinWindow.swift（1 处）

101 贴图另存写盘 → **B（阶段 6）**：同上，失败应有反馈。

## Capture/TextPicker.swift（2 处）+ PanelView.swift（1 处）+ Voice/VoiceEngine.swift（1 处）+ EverySearch/EverySearchManager.swift（1 处）

Task.sleep 全部 → A。

## EverySearch/（8 处）

| 行 | 场景 | 处置 |
|---|---|---|
| ESIndexPersistence 29 | createDirectory | A：写盘失败走 CRC 校验失败→重建链（设计内） |
| ESIndexPersistence 115 | 读索引 | A：读失败→nil→首唤重建（设计内降级） |
| ESFSWatcher 185/193/204/218/237/242 | 目录枚举/属性/软链检测 | A：逐条目容错（单条失败跳过该条，全量兜底有五路信号） |
| EverySearchManager 268 | sleep | A |
| EverySearchManager 283/335 | 清测试残留 | A |
| EverySearchManager 328 | attrs 读 | A |

## GitHubSweeper.swift（4 处）

129-130 读缓存 / 173 createDirectory / 316 原子写 → A：三态降级+负面缓存设计内（写失败不动旧文件是**做对的**）。

## TranslateService.swift（3 处）

317/389/469 JSONSerialization encode 本地构造 dict → A：常量结构，失败≈不可能，guard 有返回。

## Capture/ScreenshotManager.swift（2 处）

75/95 SCShareableContent / captureImage → A：guard 返回（权限引导已有 preflight；运行中权限回收的提示归阶段 6）。

## Voice/VoiceRecognizer.swift（1 处）

113 NSRegularExpression 常量正则 → A。

## ImageCompressService.swift（9 处）

81/164/258/284 attrs 读 / 107/151/167/201/324 tmp 清理 → A：清理失败无碍（成品不动原文件设计内）。

## CompressWindow.swift（2 处）

225/240 attrs 读 → A。

## 总结

- **A 留：55 处**（sleep/清理/属性/调试/设计内降级）
- **C 本阶段已改：8 处**（Config 7 + VocabStore 1）
- **B 排入后续：13 处**
  - 阶段 3 #5：ModelDownloader 9 处（核心 231-232）
  - 阶段 6：另存写盘反馈 3 处（PinWindow 101、FreezeEditor 194、ScrollShot 379）
  - 阶段 6：SC 运行中权限回收提示 1 处（ScreenshotManager 95 伴随路径）
