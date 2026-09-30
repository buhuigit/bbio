# Meridian / bbio

面向 macOS 的多标签文本编辑器，优先保证本机草稿可靠保存与全标签检索。当前完成 **S0 架构验证与 S1 文档/存储核心**，阶段构建由 GitHub Actions 核对。

## 当前可用范围

最小原生小样具有两个独立文稿、TextKit 2 编辑视图、编辑日志捕获、独立撤销、字面查找和可关闭的 Markdown 预览。正文只写入隔离实验库；应用重启恢复、退出冲刷及正式保存尚未实现，**不要输入重要文稿**。首版试验范围为单段最多 4,096 个 UTF-16 码元、正文最多 20 MiB；超限粘贴或删除换行等操作会拒绝并保留原正文。

核心 Package 已实现可独立测试的正式数据库、版本迁移与工作区锁、UTF-16 坐标、批量保存与重试、恢复校验、日志压缩、checkpoint 和独立备份。原生小样尚未接入这套 S1 核心，接入和日常使用流程属于 S2。另保留 S0 的性能与搜索探针；全标签搜索服务仍属 S3。

## 构建和测试

优先使用 [GitHub Actions](https://github.com/buhuigit/bbio/actions) 构建。源码变化推送到 main 后，运行核心及原生适配层测试，并上传 Universal `.app` 压缩包、校验值和测试报告；纯文档变化不触发构建，也可手动运行。

构建产物是未签名、未公证的开发小样，尚未验证 macOS 14 和双架构实际运行。

本机只在需要时执行：

```sh
bash scripts/test.sh core    # 文档、Unicode、调度、存储、备份核心测试
bash scripts/reliability.sh 100 # S1 隔离强杀/恢复/压缩/备份，默认 seed=20260930
bash scripts/test.sh native  # 轻量 AppKit 字符捕获与独立撤销测试
bash scripts/test.sh native-s0 # 完整原生机制与 20 次性能样本，只在测试机按需运行
bash scripts/probes.sh 20     # 隔离 SQLite 强杀/事务、搜索性能与 Unicode 探针
bash scripts/test.sh ui      # GUI 启动冒烟，按需运行，不默认放入 GitHub
bash scripts/build.sh       # 本机备用构建入口，默认优先 GitHub
```

需要支持 Swift 6 的完整 Xcode；项目明确使用 Swift 6 语言模式及严格并发检查。构建和测试产物写入项目 `.build/`，不使用个人绝对路径。S0 小样完全不读取或写入用户草稿库。

## 资料入口

- [详细设计](docs/DESIGN.md)
- [实施清单](docs/IMPLEMENTATION_TODO.md)
- [开发接手说明](docs/DEVELOPMENT_BRIEF.md)
- [研究记录](docs/research/README.md)
- [S1 核心与故障验收](docs/research/s1-core-results.md)
- [S0 架构验证结论](docs/research/architecture-validation.md)
- [原生编辑与性能记录](docs/research/native-editor-results.md)
- [人工输入验收](docs/research/manual-input-checklist.md)
- [S0 初始工程记录](docs/research/s0-bootstrap-results.md)
- [交互原型](macos-editor-prototype.html)
- [长期协作约定](AGENTS.md)
