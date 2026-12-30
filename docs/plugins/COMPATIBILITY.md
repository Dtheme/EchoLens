# 插件兼容与分发

[开发指南](DEVELOPMENT.md) · [接口文档](API.md) · [可运行示例](README.md)

## 支持的语言

EchoLens 0.2.0 使用 Swift 编写内置插件，外部插件以已签名的本机程序接入。每个程序可以注册多条指令，经过标准输入和标准输出交换一问一答的 JSON。这样可以分别演进应用界面、插件实现和通信协议。计算器、文件搜索与应用搜索继续内置，普通快译无需唤起子进程。

| 作者使用的技术 | 本版支持 | 说明 |
| --- | --- | --- |
| Swift | 已验证 | macOS 日期、时区、文本处理优先。随系统使用 Foundation，适合需要平台 API 的作者 |
| Go | 已验证 | 适合用标准库解析网址、编码查询参数。[浏览器示例](../../Examples/Plugins/GoBrowser) 只生成链接，由宿主校验并在用户确认后交给系统默认浏览器 |
| Rust | 已验证 | 适合 JSON 和 URL 等结构化输入。公开示例保留 Cargo.lock，测试大整数、非法输入和重复参数 |
| C、C++ 等可输出 Mach-O 的语言 | 接口层兼容，未单独实测 | 只要遵守相同包结构、签名与协议即可接入，无需增加语言分支。依赖的运行库须在目标机器可用 |
| Python、JavaScript、TypeScript、Shell | 不直接运行源文件 | 不查找用户 PATH，不下载解释器。插件包必须包含可直接运行的已签名程序 |

演示程序支持本机架构构建和 arm64、x86_64 通用构建。用户收到兼容的自包含程序后无需安装相应语言的开发工具。EchoLens 不直接加载第三方动态库。

## 与 Alfred、Raycast 的兼容性

EchoLens v1 使用自有协议，无法直接导入 Alfred 工作流或 Raycast 扩展。迁移时，请按[请求与响应格式](API.md#3-调用条件与请求)改写入口，保留原有的计算或文本处理逻辑。

## 权限和分发

**只用于可信本机程序。** 安装时检查文件类型、大小、签名并记住摘要。启用需明确确认。执行前重新检查摘要。签名有效不代表内容安全，尤其是开发期的 ad hoc 签名。检查可参考 [SecStaticCodeCheckValidity](https://developer.apple.com/documentation/security/secstaticcodecheckvalidity(_:_:_:))。

当前 [Release 授权文件](../../Resources/EchoLens.entitlements) 未开启应用沙盒。外部程序与宿主分进程运行，可能按其自身权限读写文件、联网或启动其他进程。2 秒超时、长度上限和环境变量过滤只能控制宿主调用。文件夹勾选仅影响内置检索。[Apple Process 文档](https://developer.apple.com/documentation/foundation/process) 解释了子进程与沙盒继承的关系。

- 本地开发使用构建脚本生成的 ad hoc 签名包。宿主的签名和公证不会自动覆盖用户导入的程序。
- [0.2.0 发布页](https://github.com/Dtheme/EchoLens/releases/tag/v0.2.0)提供的三个插件程序分别使用 Developer ID 签名，均已通过 Apple 公证。请从可信来源下载，保留下载时的系统隔离标记。自行发布时参阅[构建与分发步骤](DEVELOPMENT.md)和 [Apple 的公证流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。
