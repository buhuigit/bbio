# S0 原生编辑与性能验证

日期：2026-09-30。本机 Xcode 26.6 / Swift 6.3.3 / SDK 26.5 / macOS 26.5.1，当前运行架构 x86_64。每项负载 20 次 Release 测量，14pt 系统等宽字体，主线程文本操作与可见区域布局同步计时。其结果不是键盘到下一帧的端到端延迟，不能替代 S6 signpost 与真实输入法验收。

## 编辑与一致性

`bash scripts/test.sh native-s0-check`：9 项正确性 XCTest 通过；20 次 Release 性能单项此前已通过并保存原始样本。字符插入、私有剪贴板粘贴、删除、撤销/重做、程序 markedText 提交/取消、属性着色、码元级日志回放均通过。直接调用 markedText 只证明 NSTextInputClient 协议路径，不证明真实拼音/五笔候选体验。

实际 ProbeWindowController 的 100 次切换保留各文稿选区、滚动、文本存储与 UndoManager；组合输入中拒绝切换。另有 TextKit 1 原始两文稿 100 次独立撤销基准，保留作对照。搜索返回的原始 NSRange 能定位 NSTextView；更改 revision 或查询 generation 后旧命中不能定位。

慢 SQLite 提交人为延迟 150ms：20ms 后继续编辑、仍显示验证写入中，两个连续 ACK 完成后恢复正文一致。磁盘连接只在后台队列建立和使用。超限粘贴、删除换行形成超限段落、非法范围均在变更前拒绝，原正文与 revision 不变。

## 选定 TextKit 2 的负载

| 样本 | 正文 UTF-16 字节 | 装载/粘贴 + 可见布局 p95 ms | 一次编辑 + 可见布局 p95 ms |
|---|---:|---:|---:|
| load_10MiB | 10485756 | 69.97 | 12.51 |
| paste_1MiB | 1048572 | 41.87 | 3.63 |
| single_line_1MiB | 1048576 | 29.94 | 3342.76 |
| single_line_8192_units | 16384 | 0.99 | 36.73 |
| single_line_16384_units | 32768 | 1.42 | 76.23 |
| single_line_chinese_4096_units | 8192 | 7.54 | 8.31 |
| single_line_mixed_1024_units | 2040 | 5.98 | 6.87 |
| single_line_mixed_2048_units | 4080 | 9.82 | 10.84 |
| single_line_mixed_4096_units | 8180 | 19.40 | 21.43 |

原始 20 次样本见 [最终结果](s0-native-editor-results.json)。多行正文使用“中a\n”重复，故包含高密度短段；超长单行使用 ASCII；边界样本包含中文、组合重音、ZWJ emoji 与普通 emoji。多行使用有限宽度视口。无折行对照使用有限的文稿宽度，不能把无穷水平自动扩展作为已验证的正式布局策略。测量程序主动绕过上限以保留原始 1 MiB 单行失败对照，生产交互会拒绝该输入。

1 MiB 单行在 TextKit 2 中约 3 秒，明确失败；按用户同意，首版调整为每段硬上限 4,096 UTF-16 码元，正常档段长≤1,024，较长段和 5–20 MiB 文稿为精简档。CR/LF/U+2029 分段，U+2028 软换行仍计入同段。段长按码元计数，emoji/组合字符可占多个码元。超限不截断，不静默丢弃。

## TextKit 1 对照与修复

早期 Swift NSString 原语与无穷水平扩展造成分钟级持续布局，已停止，不记通过。原生 Foundation 字符串原语移至 Objective-C，Swift 只捕获 revision/UTF-16 编辑事件；保持“先变更 backing、捕获日志、再 edited 通知”的顺序。原生原语后的 [多行对照](s0-native-textkit1-native-primitives-partial.json) 完成 20 次 1 MiB 粘贴，10 MiB 多行装载仍超过 11 秒，编辑超过 100ms，停止余下无效重复。

TextKit 1 的 [单行对照](s0-native-textkit1-single-line.json) 20 次全部完成，1 MiB 单行编辑 p95 约 620ms，仍未满足精简档 50ms 目标。TextKit 2 的受限多行与 Unicode 边界更符合首版范围，不混用两套布局 API。

## 独立启动修复

人工首轮无法测试：应用启动即退出。崩溃诊断为 dyld 找不到 MeridianCore/Markdown/ProbeSupport 运行库；XCTest 的 DYLD_FRAMEWORK_PATH 掩盖了缺陷。核心与探针产品改为明确静态链接，应用不再引用未随包提供的第三方动态 framework。新增 `scripts/standalone-launch.sh`，清除 XCTest/DYLD 覆盖，在隔离目录启动自有子进程，连续 5 秒检查存活，本机额外检查该 PID 的可见窗口。[独立启动结果](s0-standalone-launch.json) 已通过。GitHub 构建后也执行独立启动存活检查。

## 人工与平台出口

真实拼音、五笔、拖动撤销、系统光标/选区/标签切换及 VoiceOver 在启动修复后由用户确认“都正常了”，记为本机人工通过；外部富文本转纯文本的自动接口路径另有测试，未把其冒充录像。首轮启动失败保留。步骤与记录见 [人工清单](manual-input-checklist.md)。macOS 14 与第二架构实际运行、端到端帧延迟、physical footprint、预览子进程预算仍为待发布/后续阶段验证。S0 后续平台和端到端性能验证不得因本机探针通过而提前勾选。
