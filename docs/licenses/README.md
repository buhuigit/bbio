# S0 第三方依赖

固定版本见 Package.swift 与两份 Package.resolved。SwiftPM 与 Xcode 可能省略不参与应用构建的 DocC 工具依赖；运行时产品只链接 Markdown 与 cmark-gfm。

| 包 | 版本 | 固定提交 |
|---|---|---|
| swift-cmark | 0.6.0 | `b022b08312decdc46585e0b3440d97f6f22ef703` |
| swift-docc-plugin | 1.4.3 | `85e4bb4e1cd62cec64a4b8e769dcefdf0c5b9d64` |
| swift-docc-symbolkit | 1.0.0 | `b45d1f2ed151d057b54504d653e0da5552844e34` |
| swift-markdown | 0.6.0 | `ea79e83c8744d2b50b0dc2d5bbd1e857e1253bf9` |

swift-markdown、swift-docc-plugin、swift-docc-symbolkit 使用 Apache 2.0（含 Swift 运行库例外，以随附全文为准）；swift-cmark 的 COPYING 含各组成部分的 BSD/MIT 等许可证及贡献者声明。这里保存原始许可全文；发布时须连同应用提供对应声明。系统 SQLite 由 macOS 提供，不引入第三方 SQLite 二进制。

DocC 两个包用于约束解析工具链，未调用文档生成插件，也未链接进应用。
