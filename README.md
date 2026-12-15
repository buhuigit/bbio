# Meridian

[English](README.en.md) · [使用指南](docs/USER_GUIDE.md) · [数据与隐私](docs/DATA_AND_PRIVACY.md) · [MIT](LICENSE)

Meridian 是一款原生 macOS 多标签文本编辑器。你可以先写草稿，稍后再起文件名。按 **⌘⇧F** 能搜到所有打开标签里的内容，包括刚输入、还没保存的文字。打开已有文件时，自动保存只更新本机草稿，按 **⌘S** 才写回原文件。

**开发预览版** · 目标系统为 macOS 14 及以上。使用支持 Swift 6 的完整 Xcode 打开 `Meridian.xcodeproj`，选择 `Meridian` 和本机 Mac，按 ⌘R 运行。首次构建需要下载依赖。请先用非重要文件试用。

## 试用随手记原型

用浏览器直接打开 [macos-editor-prototype.html](macos-editor-prototype.html)。不用填标题，回车换行，按 ⌘ Enter 或 Ctrl Enter 记下一条。双击正文可以继续改，按 ⌘ K 搜索。点输入框右上角可以展开编辑，按 Esc 返回。

这个单文件原型独立于 macOS 应用。随记和草稿保存在当前浏览器的本地存储里，与原生草稿库互不相通。更换浏览器、移动文件或清除浏览器数据后，原有内容可能不可见。设置里可导出全部文本，也可以将未改动的示例移到回收站。

## 当前可用范围

正式 AppKit 窗口支持多标签草稿、独立撤销、行号与折行、浅/深/系统主题、关闭重开、重启恢复、文件打开/另存/显式写回与外部冲突保护。自动保存更新本机工作库，只有 ⌘S 才写回原文件；界面分开显示这两种状态。⌘F 查找当前文稿，⌘⇧F 搜索全部打开标签（含未落盘和冷标签），支持大小写开关、定位与当前文稿替换/全部替换。五种类型支持受限分析、诊断/大纲与只读预览，JSON 可无损格式化并一次撤销。

S5 已接入 ⌘, 设置与草稿整理：最近关闭分页、可恢复回收列表、确认后清空当前页、空间说明与显式整理，必要字号/缩进/默认折行/类型开关/备份预算。历史备份可能仍保留已删除内容。完整原生性能与辅助功能验收仍在进行，见 [S5 记录](docs/research/s5-progress.md)。8 小时测试由用户后续自行执行，未记为通过，不阻塞其他开发与交付准备。

首版每段最多 4,096 UTF-16 码元，单文稿最多 20 MiB UTF-16，打开文稿总量最多 100 MiB。超限操作拒绝并保留原文。撤销最多 200 组，关闭标签后不保留历史。编码支持严格 UTF-8、UTF-16LE/BE 和明确选择 ISO-8859-1，保留 BOM 和实际换行。

工作库位于 `~/Library/Application Support/Meridian`，使用系统 SQLite、WAL/FULL、连续编辑日志、恢复校验与独立备份。测试和人工验收使用独立目录，不触碰标准草稿库。S2 人工系统退出矩阵、最低系统和双架构实机运行仍待验收，见 [S2 接入记录](docs/research/s2-alpha-results.md)。

## 构建和测试

优先使用 [GitHub Actions](https://github.com/buhuigit/bbio/actions) 构建。源码或随包资料变化推送到 main 后，运行核心及原生适配层测试，并上传 Universal 开发包、校验值和测试报告；研究记录等其他纯文档变化不触发构建，也可手动运行。开发包同时包含使用说明、数据说明、许可证原文和构建信息，压缩体积检查上限为 40 MiB。

构建产物是未签名、未公证的开发 Alpha，尚未验证 macOS 14 和双架构实际运行。

本机只在需要时执行：

```sh
bash scripts/test.sh core    # 文档、Unicode、调度、存储、备份核心测试
bash scripts/reliability.sh 100 # S1 隔离强杀/恢复/压缩/备份，默认 seed=20260930
bash scripts/test.sh native  # 轻量 AppKit 字符捕获与独立撤销测试
bash scripts/test.sh native-s4 # S0 正确性与 S2/S3/S4 窗口/会话/文件/搜索/类型回归，不包含性能全量
bash scripts/test.sh native-s0 # 完整原生机制与 20 次性能样本，只在测试机按需运行
bash scripts/probes.sh 20     # 隔离 SQLite 强杀/事务、搜索性能与 Unicode 探针
bash scripts/test.sh ui      # GUI 输入/退出/恢复验收，按需运行，不默认放入 GitHub
bash scripts/build.sh       # 本机备用构建入口，默认优先 GitHub
bash scripts/benchmark.sh   # 20 次 Release 核心采样，也可 GitHub 手动选择 benchmarks
bash scripts/native-metrics.sh # 按需 Release 恢复/标签/60 秒保存 ACK/100 次预览释放
bash scripts/resources.sh   # 独立 Release 应用空标签 60 秒 CPU 与 physical footprint
bash scripts/soak.sh 28800  # 可选的 8 小时持续使用测试
```

需要支持 Swift 6 的完整 Xcode；项目明确使用 Swift 6 语言模式及严格并发检查。构建和测试产物写入项目 `.build/`，不使用个人绝对路径。原生和核心测试注入隔离库；普通启动使用正式工作库。人工测试可通过 MERIDIAN_WORKSPACE 指定独立位置。

## 资料入口

- [详细设计](docs/DESIGN.md)
- [实施清单](docs/IMPLEMENTATION_TODO.md)
- [开发接手说明](docs/DEVELOPMENT_BRIEF.md)
- [研究记录](docs/research/README.md)
- [S3 检索与替换记录](docs/research/s3-search-results.md)
- [S4 类型模块记录](docs/research/s4-types-results.md)
- [S2 纯文本 Alpha 接入](docs/research/s2-alpha-results.md)
- [S1 核心与故障验收](docs/research/s1-core-results.md)
- [S0 架构验证结论](docs/research/architecture-validation.md)
- [原生编辑与性能记录](docs/research/native-editor-results.md)
- [人工输入验收](docs/research/manual-input-checklist.md)
- [S0 初始工程记录](docs/research/s0-bootstrap-results.md)
- [随手记交互原型](macos-editor-prototype.html)
- [长期协作约定](AGENTS.md)

## 反馈与许可

欢迎[报告问题](https://github.com/buhuigit/bbio/issues)。请注明 macOS 版本、复现步骤、预期和实际结果。请用虚构文本复现，避免上传私人草稿、工作库或未经检查的诊断文件。

Meridian 采用 [MIT 许可证](LICENSE)。[第三方依赖](docs/licenses/README.md)保留各自的许可证。
