# Meridian macOS 文本编辑器：详细设计

版本：0.1，2026-09-29。状态：可进入技术验证与实现的设计基线，尚无原生应用。

2026-09-30 实现进展：已建立 S0 原生内存小样、核心测试与 GitHub 构建；最新证据见 [S0 记录](research/s0-bootstrap-results.md)。本文环境和“尚无原生应用”的描述保留为设计基线形成时的历史状态，各项产品能力仍按实施清单逐项验收。

本文的“必须”是交付约束，“目标”是待测指标，“初始值”允许根据实测调整。用户已接受极端异常下最后少量未持久化文本丢失；正常退出、正常关机不能依赖这种例外。

配套：[实施清单](IMPLEMENTATION_TODO.md)、[研究与实验记录](research/README.md)。原型：[macos-editor-prototype.html](../macos-editor-prototype.html)。

## 1. 产品定义与交付边界

产品定位：macOS 上可放心随手输入的多标签文本工作区。内容默认进入本地草稿库，不需要先命名文件；搜索能找到全部打开标签的最新文字；少量文本类型提供恰当的显示与工具。

优先级固定为：内容可靠性 > 输入与搜索正确性 > 响应速度与资源占用 > 格式能力 > 视觉细节。

### 1.1 首个完整版本（v1）

| 领域 | 必须交付 | 明确边界 |
| --- | --- | --- |
| 工作区 | 单窗口、多标签、新建/打开/另存、拖入文件、重命名草稿、标签排序、恢复会话 | 多窗口和跨设备同步不在 v1 |
| 热保存 | 无名草稿、已打开文件的编辑副本、定时提交、异常恢复、最近关闭、保存失败提示 | 原文件默认由 ⌘S 显式写回 |
| 搜索 | 当前标签/全部打开标签、字面子串、大小写开关、结果分组、定位 | v1 不承诺正则、跨标签替换、目录递归检索 |
| 编辑 | 中文输入、撤销/重做、剪贴板、行号、换行开关、缩进、编码/换行信息 | 无多光标、LSP、终端、调试器 |
| 类型 | 普通文本、Markdown、JSON、CSV、SQL | 具体格式能力见第 8 节；不连接数据库执行 SQL |
| 外观 | 原型的浅/深/系统主题、可折叠侧栏和检查器、键盘操作 | 编辑区首版保持统一字号；Markdown 的排版效果在预览中实现 |
| 分发 | 本机可运行 .app；公开分发前完成签名、公证与验证 | 商店上架、自动更新、第三方代码插件后续处理 |

“最近关闭”默认不参与全标签搜索，有独立列表和重开入口；不是把已经关闭的内容假装成打开标签。关闭标签仅改变可见状态，不删除内容。删除草稿是独立操作。

### 1.2 默认行为

- 首次打开：一个空白普通文本草稿，焦点直接进入编辑区；不显示阻挡输入的空状态罩层。
- 新建：⌘N。草稿名为“未命名 1”等稳定名称，可重命名；首行仅作列表摘要，不自动改标题。
- 打开：⌘O、Finder 打开方式和拖入文件走同一导入入口；相同文件标识优先聚焦已有标签。
- ⌘S：有路径时写回；无路径时打开保存面板。取消面板仍保留草稿。
- ⌘W：将标签及最新内容可靠保存后收起到最近关闭；最后一个标签关闭显示可直接新建的空工作区。
- ⌘Q：刷新待写内容并保存会话，再退出。关闭窗口不等于删除标签；重开窗口恢复会话。
- ⌘⇧T：重开最近关闭标签。菜单支持全部最近关闭记录。
- 状态使用“已保存在本机”“保存中”“保存失败”；原文件另外显示“尚未写回文件”。两个状态不可共用一个小圆点表达。
- 所有内容默认离线；没有账号、埋点、内容上传或后台网络轮询。

## 2. 当前证据与技术决策

### 2.1 已知事实

目录目前只有 HTML 原型，没有原生工程。原型使用 `contenteditable`、内存 `state.docs` 和当前文档 `runSearch()`，没有持久保存。可复用设计令牌、布局、文案和操作意图，不能直接作为可靠编辑内核。

本次环境检查：macOS 26.5.1，当前进程架构 x86_64；`xcodebuild -version` 报告没有可用开发工具。该架构不用于推断机器是否经转译运行。原生编译、输入法、滚动、内存和签名均未验证，不能标成“已支持”。

### 2.2 明确选型

| 层 | 选择 | 选择原因与退出条件 |
| --- | --- | --- |
| 应用 | Swift + AppKit，macOS 14 为拟定最低版本 | macOS 单平台，直接控制窗口、文本、文件生命周期；最低版本必须有运行测试 |
| UI | NSWindowController、NSSplitViewController、原生列表/表格和工具栏 | 无前端运行时；主题由语义颜色和少量自定义令牌构成 |
| 编辑 | NSTextView，首版显式使用 TextKit 2 | S0 对照后采用视口布局与 rendering attributes；不访问旧 layoutManager 触发兼容切换 |
| 文本模型 | 自定义 NSTextStorage 子类捕获字符变更；每文档独立会话模型 | UI 和日志具有同一版本序列，防止“正文改了但未记日志” |
| 存储 | 系统 SQLite C API，薄 Swift 封装；WAL、单写连接 | 不引入 ORM；版本化 schema、迁移和错误处理自己明确实现 |
| 搜索 | Foundation NSString 范围搜索，后台串行/低并发扫描 | 支持一字中文和符号，无索引滞后；先满足打开标签规模 |
| Markdown | swift-markdown 解析 AST，应用生成受控 HTML；一个按需 WKWebView | 使用真实语法树，不用正则解析整篇 Markdown |
| JSON/CSV/SQL | 小型词法器/解析器 + 原生视图 | 保留原始字面文本，避免数字精度和引号破坏 |
| 构建 | Xcode 应用工程 + 本地 Swift Package（核心和测试） | 首版提交工程本身，减少构建生成器依赖；SPM 依赖锁定具体版本/提交 |

初始方案优先 TextKit 1；S0 原生对照显示密集多行负载明显落后于 TextKit 2，当前冻结为 TextKit 2。用户于 2026-09-30 同意收紧首版长行范围，测量与边界见 [架构验证](research/architecture-validation.md)。Apple 提供显式选择两套引擎的构造方式，且调用旧布局 API 可能触发兼容切换。[Apple WWDC22](https://developer.apple.com/videos/play/wwdc2022/10090/)

启动验证阶段必须测试 1 MiB 文本、超长行、中文输入和标签撤销。如果所选引擎不能达到输入正确性或性能门槛，先做同用例的 TextKit 2 小样比较并记录决策，不在正式功能中混搭引擎。持久化、搜索和格式接口不依赖 NSLayoutManager，以便替换。

## 3. 界面与原型映射

### 3.1 主窗口

- 初始约 1240 × 800 pt，最小 720 × 480 pt，记住尺寸。使用系统标题栏和真实交通灯，不绘制假的窗口控件。
- 顶部标签横向滚动；右侧下拉列出全部标签，避免 100 个标签挤成无法点击的文字。关闭按钮有辅助功能名称。
- 左侧默认 230 pt：打开标签、草稿/最近关闭入口、当前类型大纲；搜索时切换为结果列表。原型里的假文件树改为真实工作区条目，目录树后置。
- 中央：行号、纯文本源码编辑器；Markdown/CSV 可切换“源码 / 预览 / 并排”。并排只存在一个可编辑正文模型。
- 右侧默认 250 pt：文档类型、字数/行数、编码、换行、文件位置、恢复状态。统计延迟更新，不能每次按键重扫全文。
- 底部：位置、类型、编码/换行、本机保存状态、原文件写回状态。保存失败必须有文字和可执行的“重试 / 导出副本”。
- 窗口宽度不足 1000 pt 时优先收起检查器；不足 820 pt 时收起侧栏；用户手动设置优先，绝不遮盖输入区。
- 主题默认跟随系统。语义颜色取系统值；保留原型的蓝色强调、细分隔线和留白。减少动态效果时取消面板动画。

### 3.2 搜索与快捷键

| 操作 | 快捷键/行为 |
| --- | --- |
| 当前文档搜索 | ⌘F，紧凑查找栏 |
| 全部打开标签搜索 | ⌘⇧F，左侧结果按标签顺序分组 |
| 上/下一个匹配 | ⌘⇧G / ⌘G；搜索框 Enter/Shift-Enter 同义 |
| 当前文档替换 | 搜索栏展开；全部替换属于一次撤销 |
| 另存为 | ⌘⇧S；新路径成功写入后才更新绑定 |
| 撤销/重做 | ⌘Z / ⌘⇧Z，严格限定当前文档 |
| 切换标签 | ⌘⇧[ / ⌘⇧]，菜单提供替代入口 |

不将格式化绑定到 ⌘S；保存不能偷偷改变用户文本。格式化由菜单/按钮明确触发。

## 4. 模块、数据流和线程边界

```text
AppShell / WorkspaceController（主线程）
  ├─ DocumentSession + CapturingTextStorage（每文档正文、revision、undo）
  ├─ EditorHost（当前标签的 NSTextView、布局和临时样式）
  ├─ SearchPanel / Inspector / PreviewHost
  └─ 命令入口：新建、打开、替换、格式化、关闭、退出
           │ 字符编辑事件 / 不可变文本快照
           ▼
  PersistenceCoordinator → 串行 SQLite 写队列 → workspace.sqlite
  SearchService          → 后台扫描 → 带文档版本号的结果
  LanguageService        → 后台解析 → 带文档版本号的 token/diagnostic/outline
  FileAccessService      → 文件读取/协调写入 → 原文件
```

### 4.1 核心模型

- `DocumentID`：UUID，文件移动、标签重命名不改变它。
- `revision: Int64`：正文每个实际字符变更递增；属性变化不递增。撤销也产生新 revision，不回退序号。
- `persistedRevision`：写事务成功后确认的版本；不能由排队成功或计时器触发来推进。
- `fileWrittenRevision`：最后一次显式写到外部文件的版本。与 persistedRevision 独立。
- `EditOperation`：`documentID, revision, rangeUTF16, replacementUTF16LE`，范围针对前一版本正文。多个替换按实际应用顺序记录。
- `TextSnapshot`：不可变文本及版本，提供 UTF-16 范围转换、逻辑行索引；不包含 NSView。
- `DocumentSession`：正文、选择区、滚动锚点、UndoManager、类型、文件绑定、输入法状态。
- `WorkspaceState`：标签顺序、活动 ID、面板可见性和窗口大小；不存全文，不用 UserDefaults 保存正文。

### 4.2 线程与内存约束

UI、NSTextView、其 NSTextStorage 和布局对象只在主线程访问。SQLite 同一连接只能由拥有它的队列访问。后台任务得到不可变数据，不访问正在变化的 UI 文本。

持久化排队只复制本次替换片段，不为每个字符创建全文 String。搜索/解析在防抖触发时请求一次快照；同一文档相同版本可以共享快照。每类任务仅保留最新待运行请求，取消旧任务并释放旧快照。

恢复启动时只读标签元信息，优先重建活动文档。其他文档按切换或搜索需求恢复。已编辑并打开的文档保留纯文本与独立撤销记录，但只有当前标签挂接布局与 NSTextView；切换时重新绑定存储和文档 UndoManager。是否存在串档/残留选择区必须由原生验证证明。

不许为了宣称低内存悄悄清空打开标签的撤销历史。v1 不做无提示的正文逐出；大批打开文档超过总量预算时暂停批量导入并让用户分批处理。最近关闭只保留数据库记录，不常驻全文。撤销以操作组计数限制并在设置说明，初始 200 组；单个大替换另计内存并提示，不拆成半次撤销。

原生 UndoManager 的操作组数不等于字节上限，连续多次大替换可能占用大量内存，基础资源预算不适用于这种极端撤销负载。内存压力出现时先释放预览、解析快照和可重建缓存，再暂停新的大修改，提供显式“清除此文档撤销历史”入口；不能宣称存在尚未实现的精确撤销字节预算。

## 5. 热保存：具体协议

### 5.1 用户可依赖的保证

| 情形 | 要求 |
| --- | --- |
| 正常退出/正常系统关机 | 提交全部待写正文及会话后同意退出；失败时不谎报成功 |
| 应用崩溃、强制结束 | 恢复最近一次成功提交的完整版本，不能出现半段粘贴或重复回放 |
| 突然断电/内核崩溃 | 尽力恢复持久事务；最后未完成提交内容可能丢失；不承诺硬件故障零丢失 |
| 原文件被删除或移动 | 工作区编辑副本仍可打开与另存；不自动丢弃草稿 |
| 磁盘满/只读/数据库错误 | 保留内存内容，持续明确提示，允许导出至其他位置；禁止显示“已保存在本机” |
| 关闭标签 | 先提交正文和 closed 状态，再从 UI 收起；失败则保留标签 |

“最多丢 1 秒”只作为健康磁盘上调度的目标，不能当无条件保证；I/O 阻塞、系统挂起可能扩大窗口。用户正在组词的候选状态不是可跨进程恢复的输入法会话。

### 5.2 记录变更

实现一个包裹 NSMutableAttributedString 的 `CapturingTextStorage`，实现 NSTextStorage 的字符串、属性读取、字符替换和属性设置原语。所有字符替换经此处获得修改前 NSRange、插入片段和连续 revision。只读样式不进入日志。

输入、粘贴、拖动文字、撤销、重做、格式化、查找替换都走相同路径。初次装载和恢复有显式 `isRestoring` 标志，不产生新用户编辑日志。不依赖只拦截键盘事件，也不从 `textDidChange` 的整篇新字符串反推差异。

输入法组合期间：尊重 `hasMarkedText`，禁止替换整篇 attributedString、移动选择区、强行格式化和自动补写标点；仍记录实际字符变更。异常恢复时若最后保存的是组词中间文字，就将其作为普通文本恢复并给一次说明，不冒充恢复候选窗口。[Apple marked-text 接口](https://developer.apple.com/documentation/appkit/nstextinputclient/hasmarkedtext%28%29)

内部正文保存实际 UTF-16 码元序列，保留 CRLF、末尾换行、组合字符。范围不能混用 Swift Character 个数、UTF-8 字节偏移与 NSRange。外部编码转换只在导入导出进行。解析器若返回 UTF-8 偏移，必须通过该 revision 的行/偏移映射转换后再应用。

### 5.3 写入调度

初始参数：停止输入 250 ms 提交；从该批第一笔未提交编辑起最长 1000 ms 必须尝试提交；待写片段达到 256 KiB 立即提交。持续输入不能重置最长等待计时。

1. 主线程更新正文，顺序放入待写事件，立即显示“保存中”。
2. 写队列取出一批不可变事件，开启 `BEGIN IMMEDIATE`；同一事务写入编辑记录并更新各文档 durable_revision。
3. `COMMIT` 成功后发送每文档最大 revision ACK。
4. 主线程令 persistedRevision 单调推进。如果 ACK 小于当前 revision，继续显示保存中。
5. 事务失败执行回滚，整批留在队列前部；有限退避后重试，后来的事件不能越过失败事件提交。
6. 同一 `(doc_id, revision)` 重试必须字节一致；若 COMMIT 结果不明确，重开连接查询已持久版本、核对记录后去重，不能盲目重放或 `INSERT OR IGNORE` 掩盖冲突。

待写队列超过 32 MiB 或最老事件等待超过 3 秒时，显示持续积压提示；超过 64 MiB 时暂停接受新的修改命令、保留已有内容并允许复制/导出。每次大粘贴先估计最终文档和队列大小，过限时在应用前拒绝；不能改了一半才截断。阈值是保护措施，不是丢弃事件的理由。

### 5.4 SQLite 配置与数据表

数据库由 FileManager 的 Application Support 目录定位，子目录 Meridian；缓存置于 Caches，缓存可以删除，正文绝不放 Caches。使用进程级工作区锁，防止两个独立应用进程同时编辑同一工作区；后启动进程激活已有实例或明确拒绝打开。

工作区目录仅当前账户可访问（目标 0700），数据库、日志和备份目标权限 0600，创建后检查实际权限。v1 不加应用层加密；内容可能存在于工作库和历史备份，不能宣传为加密保险箱。诊断日志只记录文档匿名 ID、版本、数量、耗时和错误码，不记录正文、搜索词、剪贴板或完整文件路径。

初始连接配置：

```sql
PRAGMA foreign_keys = ON;
PRAGMA journal_mode = WAL;
PRAGMA synchronous = FULL;
PRAGMA fullfsync = ON;
PRAGMA busy_timeout = 1000;
PRAGMA wal_autocheckpoint = 0;
```

以上需要在每个相关连接按各 pragma 的作用域设置、读取回验。WAL 的提交同步和 checkpoint 不是同一件事；macOS 的 fullfsync 另有开关。后台批量提交用于摊薄同步成本。[SQLite WAL](https://www.sqlite.org/wal.html)、[SQLite pragma](https://www.sqlite.org/pragma.html#pragma_fullfsync)

v1 核心 schema（正式实现增加 CHECK/索引和迁移脚本）：

```sql
CREATE TABLE documents (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  language_id TEXT NOT NULL,
  created_at REAL NOT NULL,
  updated_at REAL NOT NULL,
  closed_at REAL,
  deleted_at REAL,
  snapshot_revision INTEGER NOT NULL DEFAULT 0,
  durable_revision INTEGER NOT NULL DEFAULT 0,
  snapshot_utf16 BLOB NOT NULL,
  snapshot_sha256 BLOB NOT NULL,
  durable_sha256 BLOB NOT NULL,
  file_url TEXT,
  file_identity BLOB,
  bookmark BLOB,
  file_encoding TEXT NOT NULL,
  bom_policy TEXT NOT NULL,
  newline_policy TEXT NOT NULL,
  base_file_sha256 BLOB,
  file_written_revision INTEGER,
  recovery_flags INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE edits (
  doc_id TEXT NOT NULL REFERENCES documents(id),
  revision INTEGER NOT NULL,
  location_utf16 INTEGER NOT NULL,
  removed_length_utf16 INTEGER NOT NULL,
  inserted_utf16 BLOB NOT NULL,
  record_sha256 BLOB NOT NULL,
  created_at REAL NOT NULL,
  PRIMARY KEY(doc_id, revision)
);
CREATE TABLE commit_receipts (
  batch_id TEXT PRIMARY KEY,
  digest BLOB NOT NULL
);
CREATE TABLE tabs (
  doc_id TEXT PRIMARY KEY REFERENCES documents(id),
  position INTEGER NOT NULL,
  selection_start INTEGER NOT NULL,
  selection_length INTEGER NOT NULL,
  scroll_anchor_utf16 INTEGER NOT NULL,
  scroll_offset REAL NOT NULL,
  wrap_enabled INTEGER NOT NULL,
  preview_mode TEXT NOT NULL
);
CREATE TABLE workspace_state (
  id INTEGER PRIMARY KEY CHECK(id=1),
  active_doc_id TEXT,
  window_state_json TEXT NOT NULL,
  last_clean_shutdown INTEGER NOT NULL
);
```

`documents` 是文档身份和已提交版本的来源；snapshot_utf16 是某个版本的正文，不是每次按键覆盖的当前全文。首版以 UTF-16LE BLOB 保存，校验 BLOB 偶数字节长度，禁止非法范围回放。选择区/滚动锚点可独立合批，恢复时裁剪到正文范围，不阻挡正文提交。

S1开发schema版本为2，v1旧结构用于迁移测试，尚无已发布的用户数据库。`durable_sha256`校验恢复后的完整正文，`record_sha256`校验每条操作身份/范围/码元；批次收据在同一事务写入，支持COMMIT返回结果不明确后的准确重连核对。收据只保留摘要，当前未自动回收，长期增长纳入S5观测。S0的临时probe库不伪装成这个正式schema。

schema 版本使用 `PRAGMA user_version`；所有参数绑定，用户文本不得拼接进 SQL。新建文档时在一个事务创建初始快照与标签。活跃标签变化可延迟不超过 1 秒保存；关闭/退出时强制提交。元信息事务不能把 durable_revision 更新成尚未写入的值。

### 5.5 快照、checkpoint、备份三者分开

**应用快照压缩编辑日志**：初始触发条件为单文档日志达到 1000 条或 2 MiB，且最近 2 秒没有新编辑；连续输入超过 30 秒也安排低优先级压缩，避免日志永远不整理。

从已提交快照 S 回放到已提交版本 R，生成新快照和 SHA-256。在一个写事务中更新 snapshot_revision=R 和 snapshot_utf16，并删除该文档 revision≤R 的日志。R 之后的记录保留。不从未提交的 UI 文本生成数据库快照。一次只处理一个文档，随时给编辑提交让路。

**SQLite checkpoint**：WAL 超过 16 MiB 或空闲 5 秒且存在待 checkpoint 内容时，安排 PASSIVE checkpoint。用完即释放读事务；不得保持搜索读事务等待用户点击。空闲/正常退出可尝试 TRUNCATE，失败不影响已经成功提交的内容。WAL 持续超过 64 MiB 时检查长读事务并告警，不能删 WAL 文件“修复”。这些大小不是 SQLite 自动保证的上限。

**独立备份**：有变更且距上次成功备份超过 30 分钟，在空闲时用 SQLite backup API 增量生成临时备份；完整校验后原子发布，保留最近 3 份。迁移前另保留一份备份。不要仅复制正在使用的 `.sqlite` 主文件。[SQLite backup API](https://www.sqlite.org/backup.html)

备份空间预算初始 512 MiB，可调整；不能为了满足预算删除唯一有效备份。超预算则暂停新增备份并提示。备份只能保护逻辑误操作/部分数据库问题，不能保护同盘硬件损坏。删除草稿在旧备份中可能仍存在，界面需说明；不宣称安全擦除。

最近关闭默认一直保留，列表分页，不随缓存清理自动删除。用户主动删除先进入回收列表，可恢复；只有显式清空才移除当前库中的正文和日志，历史备份按保留策略淘汰。应用显示工作库与备份占用，主动引导用户整理；不能以磁盘预算为由偷偷清除草稿。

### 5.6 恢复、损坏与退出

启动：获取工作区锁 → 打开数据库 → 检查 schema → 读取上次 clean 状态 → 在事务中将本次会话标为未正常退出 → 读取标签 → 校验并恢复活动文档 → 显示窗口 → 后台逐个检查剩余待用文档。必须在接受编辑之前写入未正常退出标记，否则第二次崩溃可能被错误识别为正常关闭。

恢复文档：检查快照 hash → 从 snapshot_revision+1 连续回放至 durable_revision → 每条验证范围和 BLOB 长度 → 检查最终版本一致。遇到断序/非法范围，保留数据库，返回最后可重建副本并标注恢复失败位置；不能跳过坏操作后继续回放。

上次非正常退出时安排 `quick_check`；全面 `integrity_check` 放到诊断/故障流程，不每次启动遍历大库。数据库打不开或迁移失败时进入恢复模式，禁止建一个同名空库覆盖；保留原库与 sidecar，选最新校验通过的备份恢复到新位置，提示备份时间和可能缺失范围。

退出：结束/收束当前输入法会话 → 暂停新修改 → 保存所有 pending edits 与会话 → 收到 ACK → 标记 clean shutdown → 同意退出。通过 `applicationShouldTerminate`/`terminateLater` 配合回复机制异步完成；使用能在退出 run loop 下完成的回调方式，专门测试，不能依赖 default-mode Timer。[Apple terminateLater](https://developer.apple.com/documentation/appkit/nsapplication/terminatereply/terminatelater)

正常目标 2 秒内完成；5 秒未完成进入可见失败处理：重试、导出副本、明确确认后退出。不得无限冻结主线程。睡眠通知只能触发尽快刷新，系统可能不给足时间，不能把它当唯一保存触发点。

## 6. 编辑正确性、撤销和文件访问

### 6.1 编辑行为

- `isRichText=false`，粘贴富文本只取正文；禁用智能引号/破折号替换，避免修改 JSON/SQL 字面量。
- 每文档 UndoManager；标签切换不复用另一个文档的撤销组。撤销记录只保留当前进程，不承诺重启后 ⌘Z。
- 日志是恢复机制，不是用户撤销栈；不能删日志来实现撤销。
- 格式化、替换通过标准编辑命令执行并成为单次可撤销操作；包含 baseRevision，文档已变化则拒绝应用过时结果。
- 行号根据逻辑换行计数，自动折行不增加行号。视口只绘制可见行号，不强制对全文布局求矩形。
- 文本内部保留原始 CRLF/LF。新增换行采用文档检测的主要形式；混合换行标为“混合”，只有显式“转换换行符”才全篇改写。
- 按字素簇显示用户所见列号，编辑与搜索定位仍用 UTF-16；超长行统计可异步，不能为了状态栏卡住输入。

### 6.2 导入与编码

先检测 BOM，支持 UTF-8、UTF-8 BOM、UTF-16LE/BE；无 BOM 优先严格 UTF-8 解码。失败时要求用户选择编码；GB18030 支持通过系统转换 API 在验证阶段确认后加入，不假装所有未知文件都是 UTF-8。

不能静默用替换字符解码后覆盖原文件。二进制判定使用解码结果和控制字符启发式，UTF-16 的零字节不能直接被当成二进制。保留文件原始字节 SHA-256、编码、BOM、换行信息。未编辑的打开→保存必须做到原字节不变；必要时无修改保存直接不重写。

导入前检查文件大小，解码后检查正文大小。单文件正常编辑档≤5 MiB UTF-16 且每段≤1,024 码元，5–20 MiB 或段长 1,025–4,096 码元为精简编辑档；超过 20 MiB v1 明确拒绝完整导入，提供在其他应用打开，后续再做真正的流式大文件模式。首版每段硬上限为 4,096 个 UTF-16 码元；CR/LF/U+2029 分段，软换行 U+2028 仍计入同段，防止单个 TextKit 段落的无界布局。该限制适用于导入、新建、组合输入、粘贴和删除换行后的正文，超限应在变更前拒绝并保留原正文，提供其他应用打开/分段处理建议；不能截断导入或粘贴。批量导入的预计总正文上限初始 100 MiB，达到后暂停并报告未导入项。

### 6.3 写回与冲突

原文件写入不是 SQLite 事务的一部分，不宣称跨文件原子事务。

1. 取用户按下保存时的正文版本 R，先保证 R 在工作区中持久化。
2. 在后台做严格编码，检测不可表示字符；失败要求改编码/另存，不能丢字符。
3. 使用 NSFileCoordinator 协调写入，检查当前文件标识和内容 hash 是否仍与 base 一致；不能只比较时间戳。
4. 在目标同目录写临时文件，检查写入、同步和关闭错误；通过 Foundation 替换 API 发布，并验证权限/元信息策略。
5. 成功后记录新 hash 和 fileWrittenRevision=R。如果期间正文已到 R+1，仍显示尚未写回。
6. 若文件写成功而数据库更新前崩溃，下次以文件 hash 与保存内容核对；可以保守提示状态待确认，不能把新内容自动覆盖回旧内容。

NSFilePresenter 用于观察合作式修改/移动，应用重新激活和每次保存前仍重新检查。它不是所有外部程序的全局文件锁；第三方程序不遵循协调协议时，hash 检查与替换之间仍有竞争窗口，界面保留冲突副本与恢复路径。[Apple NSFileCoordinator](https://developer.apple.com/documentation/foundation/nsfilecoordinator)、[变更通知](https://developer.apple.com/documentation/foundation/nsfilepresenter/presenteditemdidchange%28%29)

冲突出现时保留当前草稿，显示“磁盘文件已变化”；提供查看磁盘副本、另存、明确覆盖。外部重载也先保留当前版本，绝不无提示丢弃。符号链接解析目标后绑定真实文件身份，保存不意外替换链接自身；硬链接多路径在 v1 明确提示原子替换可能断开链接关系，优先要求另存。权限、扩展属性、Finder 标签按系统替换行为实测；不能因为 API 名叫 replace 就默认都正确。

首版走非 App Store 的本地/Developer ID 分发，不默认启用 App Sandbox。文件绑定接口预留 bookmark；若后续上架，另行加入 security-scoped bookmarks、权限失效重授权和容器迁移测试，不把这些能力写成当前已实现。

## 7. 全标签页检索：正确性优先的实现

### 7.1 搜索语义

默认字面子串，不解释 `%`、`_`、`*`、`[` 为语法；大小写不敏感，可切换敏感。中文单字、两个字、标点和 emoji 都应可查询。空查询清空结果。不做音调/拼音/简繁等价扩展。

底层使用 NSString 范围搜索并保留返回的原文 NSRange，不能将字符串 lowercased 后的位置直接套回原文。Unicode 大小写和规范等价行为写成测试样例（例如 İ、ß、é/e+组合重音），按 Foundation 实测行为形成产品说明；不承诺未经验证的跨语言等价规则。

FTS5 trigram 的 MATCH 对少于三个 Unicode 字符的查询不能返回所需结果；中文短词和文本内符号检索需要额外处理，因此 v1 不建 FTS 索引。实测“保存”无 MATCH 结果，“保存草”有结果。[SQLite FTS5](https://www.sqlite.org/fts5.html#the_trigram_tokenizer)

### 7.2 调度与结果一致性

- 查询输入防抖 150 ms；新查询增加 generation，取消旧任务。
- 搜索捕获当时的打开标签清单和各文档 revision。温文档取内存快照，冷文档从数据库已提交快照+日志重建，绝不拿原文件代替未保存草稿。
- 优先当前文档，再按标签顺序后台扫描；初始一个扫描 worker，最多两个，避免挤占写盘。
- v1 先在完整 NSString 上反复调用范围搜索，在每 64 个匹配和文档边界检查取消；无命中时一次调用最多扫描该文档余下范围，不能声称中途可强制取消。单文档 20 MiB 上限使这段工作有界，但取消延迟仍须实测。若 S0 不达标再做分块：与全文扫描对照验证 Unicode 组合边界及大小写映射，不能简单按查询长度重叠就认定正确。
- 结果包含 `documentID, revision, rangeUTF16, line, snippet, queryGeneration`。按文档分批发布；过期 generation 一律丢弃。
- 文档边搜边改时，该文档旧结果标记更新中并重新排队。切换、关闭、新建也触发清单更新。
- 点击结果先验证文档 revision；不一致则重新定位该文档的同一查询并更新结果，不按旧偏移盲跳。
- 编辑器高亮只处理当前视口命中；结果列表使用可复用行，不一次创建几万视图。

首批显示最多 2000 个结果、每文档 200 个，达到上限显示“至少 N 个，结果已截断”，可按文档加载更多。不为了精确总数继续在后台扫描数百万个匹配。摘要上下文约前后 40 个可见字符，转义换行，不记录进日志。

### 7.3 替换

v1 只对当前文档提供替换。全部替换先基于一个 revision 找到不重叠范围，按位置倒序组合最小受影响区间，经过最终正文/段长检查后作为一次原子修改应用，置于同一 UndoManager 操作组，变化进入持久化日志。这样避免逐处修改时因中间态长度限制留下部分替换。大规模替换应用前预估大小并展示数量；中文输入组合中禁用。全标签替换涉及跨文档事务、撤销和部分失败，放到后续版本，不藏在首版范围内。

## 8. 文本类型与模块契约

### 8.1 插件式的真实含义

v1 是静态链接、可开关、按需运行的内置语言模块，界面称“文本类型”，不宣称支持任意第三方二进制插件。模块注册只保存元信息，进入相应文档后才创建解析任务。

建议接口（设计签名，不声称已经编译）：

```swift
protocol LanguageModule {
    var descriptor: LanguageDescriptor { get }
    func analyze(_ snapshot: TextSnapshot, request: AnalysisRequest) throws -> AnalysisResult
    func format(_ snapshot: TextSnapshot, options: FormatOptions) throws -> EditPlan?
}
// AnalysisResult: revision, tokens, diagnostics, outline, optional previewModel
// EditPlan: baseRevision, ordered replacements, title for one undo group
// LanguageDescriptor: id, extensions, capabilities, size/depth limits
```

解析器只返回数据，不能访问数据库、修改正文、创建窗口或联网。`capabilities` 控制 UI 是否出现格式化/预览按钮。取消标记、大小/深度限制是输入参数；结果必须带 revision。插件异常只撤下该功能并回到普通文本，不阻断编辑和保存。

进程内模块无法隔离 native 崩溃，也不能靠 Swift Task.cancel 强杀死循环。将来加载不可信第三方实现必须重新设计 XPC/独立进程协议、限时、权限和版本兼容；现在不预支这个承诺。第三方颜色主题/静态语法声明可以作为较小的后续扩展。

### 8.2 各类型具体范围

| 类型 | v1 功能 | 实现与重要边界 |
| --- | --- | --- |
| 普通文本 | 换行、行号、搜索、缩进、字符信息 | 默认回退类型；无法解析也可保存 |
| Markdown | 源码着色、标题大纲、只读预览、并排 | swift-markdown AST；不做所见即所得编辑，不承诺源码/预览精确双向滚动 |
| JSON | 高亮、语法错误位置、保留字面量的格式化/压缩、树形只读预览 | 自建 token 扫描+递归下降/显式栈解析；保留数字 token、key 顺序和重复 key |
| CSV | 源码编辑、只读表格预览、分隔符选择、行列统计、错误位置 | 逐字符状态机；不要 split(',') 或逐行 split('\n') |
| SQL | 关键字/字符串/注释高亮、语句大纲、手动方言选择 | v1 ANSI 基础+明确列出的常见词法扩展；不声称完整语法校验或跨方言格式化 |

**Markdown**：解析防抖 300 ms；只在预览/大纲开启时做完整 AST 工作。swift-markdown 基于 cmark-gfm，但它的持久树结构不等于应用天然拥有增量解析，不作此假设。[swift-markdown 源码说明](https://github.com/swiftlang/swift-markdown)

预览 HTML 由白名单 AST visitor 生成；原始 HTML 节点显示为转义文本，脚本与任意内嵌 HTML 不执行。CSP 默认拒绝外部资源，WebView 禁止内容 JavaScript，外链仅在用户点击时交给系统浏览器；图片默认占位，网络图片下载和本地相对路径图片授权后置。最多一个 WKWebView，关闭预览释放引用；系统子进程何时回收不能保证，资源测试包含子进程。

**JSON**：不能通过反序列化成 Double/Dictionary 再序列化来格式化。token 保留 `9007199254740993`、`1e400`、`-0`、转义拼写和重复 key；格式化只重排 token 间空白，duplicate key 给警告但不删除。输入无效则只诊断，拒绝格式化。嵌套深度初始 256，超过报告“超过解析限制”，不是“JSON 一定非法”；根节点可以是标量。[RFC 8259](https://www.rfc-editor.org/rfc/rfc8259.html)

JSON 树节点保存 source range，不把整树每个值再复制一份；大数组按需展开，单批 200 项。源码折叠暂列 v1.1，树折叠不等同源码折叠，避免为了折叠隐藏字符破坏 TextKit 编辑范围。

**CSV**：状态为字段开始/未引用字段/引用字段/引号后，支持双引号转义 `""`、引用内逗号/换行、空字段、末尾空字段、CRLF/LF。逗号默认，Tab/分号可手动选择；“首行作标题”由用户切换，不自动吞掉第一行。行列数不一致给警告，不补齐原文。[RFC 4180](https://www.rfc-editor.org/rfc/rfc4180)

使用 NSTableView 重用行视图，预览上限初始 10,000 行 × 100 列，超出明确标记截断；保留字段范围，按需解码可见值。表格 v1 只读，避免一上来承担原文引号/换行与单元格双向编辑。公式内容显示为字符串，不执行。

**SQL**：词法识别单引号字符串、双引号标识符、`--` 注释和 `/* */` 注释；显式方言选项再启用 MySQL 反引号/PostgreSQL dollar quote 等规则。不认识时退回普通着色。分号只有在字符串/注释外才分语句。SQL 格式化放 v1.1，通过成熟 formatter 的依赖/方言/体积验证后加入；当前不提供可能改坏语义的简易“漂亮打印”。

### 8.3 增量高亮

普通文本无解析。JSON/SQL/Markdown 源码的词法高亮保存每行进入/离开状态；修改后从受影响行或最近检查点开始扫描，直到状态与原缓存收敛。不是只高亮被修改的一行，因为多行字符串、注释、围栏会影响后文。

初始检查点每 128 行，后台单次处理切片不超过约 8 ms；跨全文变化可分批，正在输入优先。样式通过 NSTextLayoutManager rendering attributes 的临时颜色/下划线应用，避免污染字符日志和撤销栈；不依赖临时颜色 API 改字号。诊断与搜索高亮有独立优先级，不能互相清空。全篇 AST 只用于需要语义树的功能，按类型和大小限流。

## 9. 资源预算与可执行测试场景

所有值都是首版验收目标，当前未取得原生实测数据。冻结基准机后记录硬件、OS、Release 构建、是否转译、文件集和采样方法；不得拿 Debug 或不同文件集互相比较。

### 9.1 数据规模策略

| 档位 | 条件（正文 UTF-16 字节） | 行为 |
| --- | --- | --- |
| 正常 | ≤5 MiB 且最长段≤1,024 码元 | 按类型开放能力；预览还有自己的限制 |
| 精简 | 5–20 MiB 或最长段 1,025–4,096 码元 | 文本编辑、热保存、搜索保留；禁用完整语义预览/自动格式化，默认保持有限宽度视口，换行开关须另测稳定的文稿宽度策略，词法着色有工作量上限 |
| 超限 | >20 MiB | v1 不完整加载，明确说明限制；不伪装流式支持 |

Markdown 自动预览≤1 MiB；JSON 树/格式化≤2 MiB；CSV 表格≤5 MiB且行列数限额。默认阈值需在验证中调整，界面明确提示是哪项能力因规模关闭。纯文本内容仍可编辑保存。

### 9.2 性能目标

基准场景：100 个标签、总正文约 10 MiB，活动文档≤1 MiB，无预览；真实样本含中文、英文、emoji、JSON、CSV、SQL。另测 10 MiB 单文档精简档和一行 1 MiB 文本（S0 已测，长行不达标并超出首版上限，明确拒绝而非承诺可编辑）；允许边界用中文、组合重音与 ZWJ emoji 单段样本验证。

| 指标 | 目标 | 测量方式 |
| --- | --- | --- |
| 热启动至可输入 | p95 <1 秒 | 20 次 Release 启动；signpost 分开数据库、恢复、首帧 |
| 100 标签恢复 | 活动文档可输入 p95 <1.5 秒 | 不等待所有后台文档恢复完毕 |
| 正常档输入延迟 | p95 <16 ms，p99 <50 ms | 文本变更到下一可见帧，连续输入 60 秒 |
| 保存确认延迟 | 健康磁盘 p95 <1.2 秒 | 事件入队到对应 revision ACK；覆盖持续输入 |
| 全标签搜索 | 首批 p95 <200 ms，10 MiB 全量 p95 <800 ms | 不包含 150 ms 输入防抖；冷/温缓存分别记录 |
| 空闲 CPU | 稳态 60 秒平均 <1% 的单核 | 完成保存/解析后采样，无周期性轮询 |
| 基础内存 | 单空标签物理占用目标≤100 MiB | Release 主进程 physical footprint |
| 100 标签内存 | 上述 10 MiB 场景目标≤180 MiB | 主进程及辅助进程合计，禁用预览 |
| Markdown 预览 | 单独记录增量，初始预算≤150 MiB | 包含 WebKit 子进程；超标则默认关闭，不掩盖成本 |
| 包体 | 初始目标≤40 MiB 压缩分发包 | Universal 构建单独报告，无捆绑 Chromium |

大文件精简档输入目标放宽至 p95 <50 ms。无法达到时先下调公开上限并说明，再评估 piece table/rope 或替换文本内核；不在没有基准数据时自行开发整套编辑引擎。

性能优化顺序：移除主线程 I/O → 避免每键复制全文 → 撤下后台标签布局 → 限制解析/预览 → 优化扫描。持久化提交频率不能仅为降低 CPU 而偷偷放宽到数秒。

## 10. 验证与发布标准

### 10.1 必须自动化的正确性测试

- 随机 Unicode 编辑序列：插入/删除/替换/撤销，回放日志与基准正文逐码元一致。
- 真实存储子进程在事务前、事务中、提交 ACK 后、压缩前后被 SIGKILL；恢复内容与提交边界一致。
- 持续输入不停止 60 秒，ACK 不能一直等到停手；活动标签不断切换仍不串稿。
- 新建、关闭、重开、退出交错；关闭记录与正文事务一致，不出现关闭成功但文字缺失。
- 磁盘满/只读/SQLITE_BUSY/错误注入；不出现假“已保存”，恢复可重试，待写数据不丢弃。
- 旧 schema→新 schema 迁移，失败保留旧库；新版本库被旧应用打开时拒绝写入。
- 搜索包括单字中文、符号、跨行、emoji、组合字符、冷标签、输入未落盘、过期点击、结果截断。
- JSON 数值和重复 key 格式化前后 token 原样；CSV RFC 边界；SQL 分号和引号边界。
- 文件原地变更、删除、移动、权限失效、符号/硬链接、编码错误、外部修改冲突。

### 10.2 必须原生人工/系统测试

中文拼音/五笔至少两类实际可用输入法、候选选择/取消、长按重复键、表情输入、组合期间切换标签、格式化禁用行为；不能用程序发送英文按键代替中文输入法验证。

正常 ⌘Q、窗口关闭重开、系统注销/关机、睡眠唤醒、活动监视器强制退出分别测试。SIGKILL 不能证明断电安全；断电语义通过事务设计、文件系统文档及有条件的虚拟机断电实验评估，不对用户机器做破坏性断电。

VoiceOver、全键盘操作、增加对比度、减少动态效果、浅深主题、Retina/非 Retina、缩窄窗口。资源测试覆盖预览打开/关闭、反复切换 100 次、8 小时工作会话，检查内存与 WAL 是否持续无界增长。

### 10.3 分发

本地阶段允许开发构建运行；对外分发前使用 Developer ID 签名、Hardened Runtime、公证并 stapling，分别在可用的 Intel/Apple Silicon 真机或可信测试环境验证。只有当前机器通过时不宣称双架构已经兼容。应用名称 Meridian 为暂名，上架/公开发布前另查命名冲突。

数据库迁移前备份，升级后首次启动验证。回滚应用如不支持新版 schema，则进入只读导出/提示安装新版本，绝不自动降级并破坏数据库。v1 手动下载更新，不引入自动更新后台服务。

## 11. 当前不确定项与决策门槛

| 未验证项 | 为什么现在不能下结论 | 开工验证/失败处理 |
| --- | --- | --- |
| NSTextView 切换文档的独立撤销与 marked text | 尚无原生运行环境测试 | S0 小样；失败先修模型/引擎，不铺 UI |
| TextKit 1 超长行与精简档性能 | 仅 API 文档不能证明实际延迟 | 指定语料基准；不达标下调限制或比较 TextKit 2 |
| 系统 SQLite 原生同步开销 | 本次 Python SQLite 和系统版本不同 | 链接系统库重跑，保留 FULL，不在 UI 线程提交 |
| 文件替换的权限/扩展属性/外部竞争 | 文件系统与提供商行为有差异 | 本地 APFS 优先；云盘/网络卷不在可靠性首版保证范围 |
| Swift Markdown 具体锁定版本 | 尚无可编译工具链做兼容性选择 | S0 锁版本并编译；不跟 main 浮动 |
| macOS 14 与双架构兼容 | 本机只提供一个 OS/运行环境 | 发布门槛中补矩阵；否则明确缩小支持范围 |
| 内存与 WebKit 代价 | 仅有设计预算 | S0 和 S6 实测，超标默认关闭预览并说明 |

本方案不把上述事项都推迟到最后：S0 的进入条件和否决条件见实施清单。存储探针已证明的内容有限，原始结果和可复现步骤见研究记录。
