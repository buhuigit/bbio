# S0 架构验证结论

日期：2026-09-30。技术探针、测量和本机人工验收已完成。用户确认启动修复后的输入法与交互“都正常了”。阶段源码由 GitHub 固定工具链继续核对干净构建；CI结果应按本次提交查看 [构建流程](https://github.com/buhuigit/bbio/actions/workflows/macos.yml)，不把源码推送本身写成构建成功。

| 决策 | 验证依据与范围 |
|---|---|
| 首版采用 TextKit 2 | NSTextView + NSTextContentStorage + NSTextLayoutManager；单活动视口，文稿独立 storage/UndoManager；不访问旧 layoutManager 触发兼容切换 |
| 收紧长段上限 | 用户同意调整首版范围；正常档段长≤1,024，硬上限 4,096 UTF-16 码元；CR/LF/U+2029 分段；超限拒绝整个操作，原文不变；导入时也须使用同一策略 |
| 文稿正文上限保留 20 MiB | 10 MiB 多行精简档已有原生数据；20 MiB 的编辑帧延迟与平台边界仍须发布前验证；不是无限大文件编辑器 |
| 拟定最低 macOS 14，Swift 6 | 本机 Xcode 26.6/SDK 26.5/Swift 6.3.3/OS26.5.1/x86_64；GitHub 基线固定 Xcode16.4/SDK15.5/Swift6.1.2/macOS15/arm64。macOS14 与第二架构实际运行未验收 |
| Foundation 文本原语留在 Objective-C | 保持 NSString 的本机原语，Swift 生成连续 revision 与 UTF-16 编辑日志；属性变化和恢复不记字符日志 |
| 系统 SQLite，WAL + FULL + fullfsync | runtime3.51.0，PRAGMA 回读 synchronous2/fullfsync1/foreign_keys1/auto_checkpoint0/busy_timeout1000；后台串行写入与明确 ACK；不得降为 NORMAL 换取性能 |
| 编辑日志优于整篇快照 | 1 MiB 初始正文、100 次追加128B，20 轮；各轮事务中位数的中位数约0.658ms vs6.546ms，WAL约0.44MB vs107.26MB |
| 原始 NSString 字面搜索 | 不在 lowercased 文本取坐标；命中带 docID/revision，调度带 generation；原文改变后失效；20MiB 上限整次 NSString 扫描不可抢占，取消 p95约154ms，S0 接受250ms以内协作取消预算，较慢设备仍须复测 |
| 搜索全量预算可行 | 100 文稿/10,485,000 UTF-16字节，20 次：首批p95约2.37ms、热全量232.30ms、冷重建268.88ms；冷重建不等同清空系统磁盘缓存；UI流式首批/150ms防抖仍是S3工作 |
| swift-markdown 0.6.0 固定依赖 | Core/Support 明确静态链接；两份 Package.resolved；许可证与传递工具依赖见 ../licenses/README.md |
| 受控 Markdown 预览 | 标题/列表/围栏/表格；原始 HTML转义，无远程图片；CSP关闭脚本/网络/框架，WK关闭JS、非持久存储、禁止页面导航；明确点击 HTTP(S) 才交系统浏览器；最多一个预览，超过1MiB暂停 |
| 自包含应用启动 | 修复 XCTest 掩盖的缺失运行库闪退；静态链接，并以去除DYLD/XCTest覆盖的独立进程验证5秒存活和本机可见窗口 |

原生编辑 p95 与全部原始样本见 [编辑报告](native-editor-results.md)。系统 SQLite 的子进程写入20个已ACK版本，第21个事务未COMMIT时SIGKILL，恢复revision20、integrity_check=ok、未提交版本不可见；这不是物理断电测试，也不构成正式保存保证。应用只写入唯一临时/注入的实验目录，不访问日常真实草稿库。退出冲刷、重试、锁、损坏恢复和生产数据库迁移仍为S1及后续工作。

核心12项测试通过；原生9项正确性测试通过（其中包括选定TextKit2的100次交替编辑/撤销/回放，以及100次选区/滚动切换）；20次性能单项另有记录。模拟markedText接口不替代真实拼音/五笔。人工首轮启动失败，修复后用户对真实拼音/五笔、拖动撤销、光标/选区/标签切换与VoiceOver整组检查确认“都正常了”，本机人工验收通过。未记录具体输入法版本或录像。

## 阶段交付与后续平台验证

1. 本机人工反馈记录在 [人工清单](manual-input-checklist.md)。真实操作与模拟协议测试分别记录。
2. 汇总本阶段一次提交并推送；核对新源码在GitHub固定工具链的核心/轻量原生测试、Universal包及独立启动检查。CI不重复所有本机性能和GUI测试。
3. macOS14与第二架构实际运行作为待发布验证，明确保留。端到端帧延迟、空闲CPU、physical footprint、预览子进程成本属于S6，不由同步函数计时推断。
