# S0 工程基础与编辑小样

日期：2026-09-30。阶段：S0 初始节点，尚未通过完整 S0 出口。

## 实现范围

- Xcode 应用 target、原生单元测试 target、UI 冒烟测试 target、共享 scheme 和本地 MeridianCore Package。
- Swift 6 语言模式、严格并发检查、拟定 macOS 14 最低版本，集中配置应用名与 bundle ID。
- 显式 TextKit 1、CapturingTextStorage、两个独立 DocumentSession 与 UndoManager；切换保留选区和滚动位置，组合输入中拒绝切换以保护当前组词。
- 字符编辑生成连续 revision 和 UTF-16 范围；属性变化及恢复装载不生成用户编辑日志。
- 核心 UTF-16LE 序列化保留实际码元，包括不成对代理项；搜索显示使用 String，不据此声称非法 UTF-16 的搜索语义已验证。
- 字面搜索范围使用原文 NSString，带 documentID 和 revision；并未实现全标签调度、后台恢复或 generation。
- GitHub 承担核心/原生适配测试和 Universal 开发包构建；GUI、输入法和性能测试按需在测试机运行。

## 验证记录

- 本机 Xcode 26.6 / Swift 6.3.3 / macOS 26.5.1 / 当前进程 x86_64。
- `bash scripts/test.sh core`：7 项 XCTest 通过，0 失败；含固定 seed=20260930 的 10,000 次码元级随机编辑、CRLF/CR/LF、非法范围、原始码元编码往返、中文/emoji/跨行和 Unicode 大小写搜索范围检查。
- `xcodebuild -list -project Meridian.xcodeproj`：成功解析本地 Package、应用/单元/UI 三个 target 和共享 scheme；此检查不等于应用构建。
- 工程文件与构建脚本静态检查通过。
- GitHub 原生测试和 Universal 构建结果：等待首轮运行，完成后补记录。

## 后续必须验证

1. 真实拼音/五笔组合输入、候选选择与取消、拖动文本、富文本粘贴和系统撤销行为。
2. 100 次真实标签切换的选区/滚动/输入法体验；自动插入测试不能替代人工输入。
3. 1 MiB 粘贴、10 MiB 文本、1 MiB 超长行及输入延迟。
4. 系统 SQLite 原生事务/强杀探针、慢提交和主线程隔离。
5. 100 文档/10 MiB 搜索、20 MiB 无命中取消延迟、Unicode 语义记录。
6. swift-markdown 依赖冻结及受控预览验证。
7. 正式草稿库路径注入与进程锁、可靠保存、文件绑定、系统退出和损坏恢复。

应用仍为内存小样，不能用于需要保留的文稿。S0 未通过前不进入正式三栏界面或多类型开发。
