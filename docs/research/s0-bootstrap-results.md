# S0 工程基础与编辑小样

日期：2026-09-30。以下保留 S0 初始节点的历史证据，不代表当前实现。后续 TextKit 2、存储、搜索和受控预览结论见 [架构验证](architecture-validation.md)；输入法与交互已在启动修复后收到用户通过反馈，详见当前验收记录。

## 实现范围

- Xcode 应用 target、原生单元测试 target、UI 冒烟测试 target、共享 scheme 和本地 MeridianCore Package。
- Swift 6 语言模式、严格并发检查、拟定 macOS 14 最低版本，集中配置应用名与 bundle ID。
- 显式 TextKit 1、CapturingTextStorage、两个独立 DocumentSession 与 UndoManager；切换保留选区和滚动位置，组合输入中拒绝切换以保护当前组词。
- 字符编辑生成连续 revision 和 UTF-16 范围；属性变化及恢复装载不生成用户编辑日志。
- 核心 UTF-16LE 序列化保留实际码元，包括不成对代理项；搜索显示使用 String，不据此声称非法 UTF-16 的搜索语义已验证。
- 字面搜索范围使用原文 NSString，带 documentID 和 revision；并未实现全标签调度、后台恢复或 generation。
- GitHub 承担核心/原生适配测试和 Universal 开发包构建；GUI、输入法和性能测试按需在测试机运行。

## 验证记录

- 本机 Xcode 26.6 / macOS SDK 26.5 / Swift 6.3.3 / macOS 26.5.1 / 当前进程 x86_64。
- `bash scripts/test.sh core`：7 项 XCTest 通过，0 失败；含固定 seed=20260930 的 10,000 次码元级随机编辑、CRLF/CR/LF、非法范围、原始码元编码往返、中文/emoji/跨行和 Unicode 大小写搜索范围检查。
- `xcodebuild -list -project Meridian.xcodeproj`：成功解析本地 Package、应用/单元/UI 三个 target 和共享 scheme；此检查不等于应用构建。
- 工程文件与构建脚本静态检查通过。
- GitHub 固定 Xcode 16.4 / SDK 15.5 / Swift 6.1.2 / macOS 15.7.9 / arm64 runner，明确使用 Swift 6 语言模式。
- [成功运行 36673208823](https://github.com/buhuigit/bbio/actions/runs/36673208823)，源码 `75ea14d`：7 项核心测试与 2 项原生 XCTest 通过，0 失败；字符捕获/属性不记录/恢复不记录验证通过，两文档交替编辑、撤销、重做 100 次互不串档。
- 同次运行完成 Release 构建，日志确认应用可执行文件合并 arm64 与 x86_64；开发包及 SHA-256 已上传。双架构构建不等于 Intel/macOS 14 已实际运行验证。
- UI 冒烟 target 已编译，但没有执行 GUI 自动化；真实中文输入法和完整操作渠道不能从上述测试推断通过。
- 首两轮构建分别发现 NSTextStorage 必需初始化入口遗漏、UI 冒烟测试缺少 MainActor 标注，已修复并通过上述运行。Swift 6 检查保持开启。
- [本节点最终成功运行 36673653702](https://github.com/buhuigit/bbio/actions/runs/36673653702)，源码 `9e7bc8b`：核心测试、原生测试、Universal 构建、双架构校验和产物上传全部成功。开发包附带 SHA-256 与构建环境记录，原生 xcresult 报告独立上传。
- 构建优先在 GitHub 运行；本机本阶段仅执行轻量核心测试、工程入口检查与脚本静态检查，没有本机完整应用构建。

## 后续必须验证

1. 真实拼音/五笔组合输入、候选选择与取消、拖动文本、富文本粘贴和系统撤销行为。
2. 100 次真实标签切换的选区/滚动/输入法体验；自动插入测试不能替代人工输入。
3. 1 MiB 粘贴、10 MiB 文本、1 MiB 超长行及输入延迟。
4. 系统 SQLite 原生事务/强杀探针、慢提交和主线程隔离。
5. 100 文档/10 MiB 搜索、20 MiB 无命中取消延迟、Unicode 语义记录。
6. swift-markdown 依赖冻结及受控预览验证。
7. 正式草稿库路径注入与进程锁、可靠保存、文件绑定、系统退出和损坏恢复。

应用仍为内存小样，不能用于需要保留的文稿。S0 未通过前不进入正式三栏界面或多类型开发。
