# Meridian / bbio

面向 macOS 的多标签文本编辑器，优先保证本机草稿可靠保存与全标签检索。当前处于 **S0 编辑内核验证阶段**。

## 当前可用范围

最小原生小样具有两个独立文稿、TextKit 1 编辑视图、字符变更捕获和各文档独立撤销。**尚未接入持久化，关闭应用会丢失小样中的文本，不要输入重要文稿。**

核心 Package 包含 UTF-16LE 编解码、带版本的编辑日志回放、逻辑行坐标和字面搜索探针。它们尚未构成完整存储或全标签搜索服务。

## 构建和测试

优先使用 [GitHub Actions](https://github.com/buhuigit/bbio/actions) 构建。源码变化推送到 main 后，运行核心及原生适配层测试，并上传 Universal `.app` 压缩包、校验值和测试报告；纯文档变化不触发构建，也可手动运行。

构建产物是未签名、未公证的开发小样，尚未验证 macOS 14 和双架构实际运行。

本机只在需要时执行：

```sh
bash scripts/test.sh core    # 轻量模型/Unicode/搜索测试
bash scripts/test.sh native  # AppKit 字符捕获与独立撤销测试
bash scripts/test.sh ui      # GUI 启动冒烟，按需运行，不默认放入 GitHub
bash scripts/build.sh       # 本机备用构建入口，默认优先 GitHub
```

需要支持 Swift 6 的完整 Xcode；项目明确使用 Swift 6 语言模式及严格并发检查。构建和测试产物写入项目 `.build/`，不使用个人绝对路径。S0 小样完全不读取或写入用户草稿库。

## 资料入口

- [详细设计](docs/DESIGN.md)
- [实施清单](docs/IMPLEMENTATION_TODO.md)
- [开发接手说明](docs/DEVELOPMENT_BRIEF.md)
- [研究记录](docs/research/README.md)
- [S0 当前验证记录](docs/research/s0-bootstrap-results.md)
- [交互原型](macos-editor-prototype.html)
- [长期协作约定](AGENTS.md)
