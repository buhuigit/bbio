# 设计依据与可复现实验

日期：2026-09-29。这里区分已读文档、已运行机制实验和未验证的应用行为。

2026-10-01 S2窗口、文件和退出接入见 [S2记录](s2-alpha-results.md)。2026-09-30 S1核心与故障测试见 [S1验收](s1-core-results.md)。S0最新结论见 [架构验证](architecture-validation.md) 与 [原生编辑报告](native-editor-results.md)，初始工程证据见 [S0 记录](s0-bootstrap-results.md)；以下保留首次调研时的环境和实验数据。

## 1. 本地检查

| 项目 | 结果 |
| --- | --- |
| 现有工程 | 仅 `macos-editor-prototype.html`；没有原生应用工程 |
| 原型 | 内存 `state.docs`、contenteditable、当前标签搜索；无正文持久化 |
| 系统 | macOS 26.5.1，当前进程 x86_64；不推断物理 CPU |
| 开发工具 | `xcodebuild -version` 失败，提示没有开发工具；本次未安装 |
| Python | 3.14.4 |
| Python SQLite | 3.53.3 |
| 系统 SQLite | 3.51.0，由动态库读版本，另与系统 CLI 对照 |

原项目不在现有 codebase-memory 索引中；此次按技能允许的源码读取方式检查唯一 HTML，不用缺失索引推断功能不存在。

## 2. 实验运行方法

在项目根目录运行：

```sh
python3 docs/research/storage_probe.py
```

脚本只使用 Python 标准库，在临时目录创建测试数据库，结束后清理。子进程由脚本自己创建和终止，不操作用户应用或真实文稿。已保存的本次原始输出：[storage-probe-results.json](storage-probe-results.json)。

### 2.1 SIGKILL 恢复

子进程使用 WAL、FULL、fullfsync=ON，顺序提交 20 条含中文/emoji 的记录，发送 ACK；第 21 条处于未提交事务时由父进程强杀。重开后：

- 已确认的 20 条完整恢复。
- 第 21 条不存在。
- integrity_check 返回 ok。

这验证的是 SQLite 进程崩溃事务边界，不是本应用的编辑事件捕获、压缩、中文输入法或物理断电保证。正式实现仍要对系统 SQLite 和原生恢复流程重测。

### 2.2 UTF-16 编辑坐标

固定随机种子 20260929，执行 2000 次替换；源文本包含中文、emoji、ZWJ 序列、组合重音、CRLF。把码点边界转换到 UTF-16 偏移后回放，每次与基准正文比较，全部通过。

只证明该坐标回放算法可行；不证明 AppKit 候选输入事件、字素选择或所有非法 UTF-16 的处理已正确。

### 2.3 中文短词与 FTS5

建立 trigram 表，正文为“保存草稿内容 abc_def”。MATCH 查询：

| 查询 | 命中条数 |
| --- | --- |
| 保存 | 0 |
| 保存草 | 1 |
| abc | 1 |

因此首版全标签子串检索不直接采用 trigram MATCH。FTS 未来可以作为筛选加速，但中文短词、符号和最新内存内容仍须独立正确处理。

### 2.4 整篇保存与编辑日志的小型对照

相同配置：WAL、FULL、fullfsync=ON、关闭自动 checkpoint；初始 1 MiB ASCII BLOB；每次追加 128 字节，100 次事务。初始快照写好并 checkpoint 后开始计量。

| 策略 | 提交中位数 | p95 | checkpoint 前 WAL 文件大小 |
| --- | --- | --- | --- |
| 每次更新完整 BLOB | 25.401 ms | 27.636 ms | 107,264,232 字节，约 102.3 MiB |
| 每次插入编辑片段 | 19.451 ms | 21.827 ms | 440,872 字节，约 0.42 MiB |

结论限于此工作负载：记录增量显著减少 WAL 增长；强同步仍有成本，适合后台有上界的合批，而非在主线程每个按键同步写盘。

不能据此推算最终应用 CPU、内存、SSD 实际写入量或电池续航；本实验没有正式 schema 的全部元信息写入和压缩开销，只有单次运行，也没有覆盖冷热系统缓存。WAL 文件大小不是硬盘物理写入统计。参数返回成功也不构成硬件严格遵守同步的证明。

## 3. 一手资料与具体用途

| 来源 | 采用的事实/用途 | 未据此推断的内容 |
| --- | --- | --- |
| [Apple NSTextView](https://developer.apple.com/documentation/appkit/nstextview) | 原生文本编辑和存储/布局入口 | 不证明特定大文档下的性能 |
| [Apple WWDC22：TextKit](https://developer.apple.com/videos/play/wwdc2022/10090/) | 显式选择 TextKit 1/2；旧布局 API 与兼容切换 | 不把两套 API 随意混用 |
| [Apple NSLayoutManager](https://developer.apple.com/documentation/appkit/nslayoutmanager) | 布局、可选非连续布局和临时显示属性的实现方向 | 不把颜色临时属性当任意排版引擎 |
| [Apple marked text](https://developer.apple.com/documentation/appkit/nstextinputclient/hasmarkedtext%28%29) | 输入法组合状态应被识别与尊重 | 不承诺跨进程恢复候选窗口 |
| [Apple terminateLater](https://developer.apple.com/documentation/appkit/nsapplication/terminatereply/terminatelater) | 退出可以暂缓并由应用回复 | 不保证无限退出时间或 kill 回调 |
| [Apple NSFileCoordinator](https://developer.apple.com/documentation/foundation/nsfilecoordinator) | 文件协调接口 | 不视作所有外部程序都遵守的锁 |
| [SQLite WAL](https://www.sqlite.org/wal.html) | 提交与 checkpoint 的区别、同步与读事务影响 | WAL 不等于应用全部输入已经保存 |
| [SQLite PRAGMA](https://www.sqlite.org/pragma.html) | synchronous/fullfsync 的配置和作用 | 不把设置成功当物理断电实测 |
| [SQLite backup](https://www.sqlite.org/backup.html) | 在线备份机制 | 不直接复制活跃数据库主文件 |
| [SQLite FTS5](https://www.sqlite.org/fts5.html#the_trigram_tokenizer) | trigram 对短于三字符查询的边界 | 不把英文词语搜索等同中文子串搜索 |
| [swift-markdown](https://github.com/swiftlang/swift-markdown) | GFM 解析来源与 AST | 不宣称自动完成应用级增量解析 |
| [RFC 8259](https://www.rfc-editor.org/rfc/rfc8259.html) | JSON 语法与数值互操作边界 | 格式化不能先转 Double 再回写 |
| [RFC 4180](https://www.rfc-editor.org/rfc/rfc4180) | CSV 引号、字段和记录规则 | 不用简单分隔符切割器处理完整 CSV |

Apple 部分页面的自动读取只返回 JavaScript 提示，因此 API 细节交叉使用官方搜索结果和 WWDC 官方文字稿；尚未编译的 Swift 接口签名在设计中明确标为设计签名。

## 4. 仍需验证，不能提前打勾

1. 原生编辑事件完整性、输入法、撤销和 TextKit 的实际表现。
2. 系统 SQLite + 正式 schema + 原生文件系统调用的耗时和故障处理。
3. 100 标签搜索、冷恢复、Unicode 大小写语义和取消延迟。
4. 特定 swift-markdown 版本与所选 Swift 工具链兼容性。
5. 全应用资源占用、WebKit 子进程、长时间使用、备份空间增长。
6. macOS 最低版本、双架构、正常关机/睡眠、外部文件竞争及签名公证。

对应任务已经放入实施清单 S0、S5 和 S6，且带进入/退出门槛。缺少 Xcode 不阻碍当前方案交付，但阻碍声称原生验证已经通过。

- [S3 当前文稿与全标签检索](s3-search-results.md)：搜索调度、冷标签、替换和验收边界。
