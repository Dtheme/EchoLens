# EchoLens 工程规则

## 开发分支

- 开始开发前先检查当前分支和工作区。已有对应的开发分支时沿用它，否则从 `main` 创建并切换到新分支。不要直接在 `main` 上开发或提交。
- 所有开发分支统一命名为 `dev/{版本号}_{构建号}_{功能名}`。版本号使用目标版本的三段数字，构建号只写数字。功能名用简短的小写英文，多个单词用连字符连接。
- 例如，EchoLens 0.1.0 第 4 个构建的统一动作入口使用 `dev/0.1.0_4_quick-actions`。
- 分支名不带 `codex/` 前缀，构建号不加 `build` 字样。已有未提交改动应保留，切换分支时不得覆盖或丢弃。

## 公开范围

- 合并或发布前检查待推送的提交、文件和归档。保留源码、自动化测试、构建工具、使用说明和插件开发文档。产品构想、调研、版本规划、测试计划和实测记录保存在公开工程之外，公开文档不得引用这些资料。

## 插件开发

- 涉及 ⌥ Space 插件时先看[插件索引](docs/plugins/README.md)。新增插件、选择语言、构建和实测见[开发指南](docs/plugins/DEVELOPMENT.md)，清单、请求、响应、限制和错误处理见[接口文档](docs/plugins/API.md)。
- 三套可运行示例在 [Examples/Plugins](Examples/Plugins)。内置注册表在 [QuickActionPlugins.swift](Sources/EchoLens/QuickActions/QuickActionPlugins.swift)，外部协议实现在 [Plugins/External](Sources/EchoLens/QuickActions/Plugins/External)，设置声明在 [PluginSettings.swift](Sources/EchoLens/QuickActions/PluginSettings.swift)。回归用例见 [ExternalPluginTests.swift](Tests/EchoLensTests/ExternalPluginTests.swift) 和 [PluginSettingsTests.swift](Tests/EchoLensTests/PluginSettingsTests.swift)。
- 修改选择、导入、信任或覆盖升级时查看[导入与更新指南](docs/plugins/IMPORT.md)和[升级测试](Tests/EchoLensTests/PluginUpgradeTests.swift)。调整 `.elpk` 时同步检查[文件类型声明](Resources/Info.plist)、[打包脚本](Scripts/package_plugin.swift)、[读取实现](Sources/EchoLens/QuickActions/Plugins/External/PluginPackage.swift)和[文件导入用例](Tests/EchoLensTests/PluginPackageTests.swift)。新增界面只保留必要信息、状态和操作，详细说明按需放入「!」气泡。
- 修改外部协议时同步更新接口文档、受影响的示例和契约测试。测试只运行本次构建、来源明确的程序，使用独立偏好、临时目录和测试剪贴板。

## 插件 Skill 随版本维护

- 为用户创建、修改或打包独立插件时，先读 [echolens-plugin](Skills/echolens-plugin/SKILL.md)。完整文件夹可离开 EchoLens 仓库使用。不要让用户依赖本仓库的绝对路径、私有文档或已安装插件。
- 每次宿主版本或构建迭代都复核 Skill 的兼容版本。发布前同步 `SKILL.md` 中的 `metadata.version`、适用构建与[协议速查](Skills/echolens-plugin/references/v1.md)。宿主构建号、协议版本、包格式版本与各个插件版本独立维护，不随宿主发布自动提高协议号。
- 改动命令、清单、设置、限制、运行、签名、打包、导入升级或本机图标时，同一轮核对并更新受影响的 Skill 说明、Agent 入口、脚本、Swift/Go/Rust 模板、插件文档和中英文 README。README 中的插件说明默认折叠。
- 收尾时用真实需求复查从生成到导入的流程。运行 `python3 Scripts/check_plugin_skill.py`，验证独立副本、三个模板、失败场景、打包一致性和宿主导入。检查文档链接、示例与实际结果，确认无私有资料、临时文件或编译缓存混入 Skill。记录已测范围和受限项。
