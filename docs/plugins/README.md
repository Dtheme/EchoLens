# EchoLens 插件

适用版本为 macOS 26 上的 0.2.0 Build 5。三款外部示例当前为 `1.1.3`，通信协议仍为 `1`。版本号分别描述宿主、插件自身和通信协议。

## 按任务查阅

| 任务 | 从这里开始 |
| --- | --- |
| 导入、批量选择、信任、保留设置升级与错误恢复 | [导入与更新指南](IMPORT.md) |
| 构建 `.elpk` 和排查文件关联 | [打包脚本](../../Scripts/package_plugin.swift) · [包格式](API.md#elpk-v1-单文件格式) · [文件类型声明](../../Resources/Info.plist) · [导入测试](../../Tests/EchoLensTests/PluginPackageTests.swift) |
| 借助AI的力量，做你自己喜欢的插件 | [可独立使用的 Skill](../../Skills/echolens-plugin/SKILL.md) · [使用示例](../../README.zh-CN.md#快译与插件) · [验证脚本](../../Scripts/check_plugin_skill.py) |
| 写第一个插件、选语言、构建和调试 | [插件开发指南](DEVELOPMENT.md) |
| 查看全部字段、示例消息、版本约束与失败行为 | [插件接口文档](API.md) |
| 理解语言兼容、Alfred 与 Raycast 的边界 | [插件兼容与分发](COMPATIBILITY.md) |
| 改面板的触发条件或候选选择 | [QuickActionsModel](../../Sources/EchoLens/UI/QuickActions/QuickActionsModel.swift) 与 [QuickActionSearch](../../Sources/EchoLens/QuickActions/QuickActionSearch.swift) |
| 改安装、校验或子进程 | [ExternalPlugin](../../Sources/EchoLens/QuickActions/Plugins/External/ExternalPlugin.swift)、[PluginProcess](../../Sources/EchoLens/QuickActions/Plugins/External/PluginProcess.swift) |
| 改内置能力、设置页或停用逻辑 | [注册表](../../Sources/EchoLens/QuickActions/QuickActionPlugins.swift)、[插件设置](../../Sources/EchoLens/UI/Settings/PluginSettingsTab.swift)、[插件专属页](../../Sources/EchoLens/UI/Settings/PluginDetailView.swift) 与 [设置定义](../../Sources/EchoLens/QuickActions/PluginSettings.swift) |
| 调整插件目录、图标或用法 | [目录和搜索](../../Sources/EchoLens/UI/Settings/Plugins/PluginLibrary.swift)、[图标和底纹](../../Sources/EchoLens/UI/Settings/Plugins/PluginArtwork.swift)、[本地图标](../../Sources/EchoLens/QuickActions/PluginLogo.swift)、[快捷键](../../Sources/EchoLens/UI/Settings/Plugins/PluginUsage.swift) 与 [导航回归用例](../../Tests/EchoLensTests/PluginLibraryTests.swift) |
| 回归和截图 | [外部插件测试](../../Tests/EchoLensTests/ExternalPluginTests.swift)、[内置插件测试](../../Tests/EchoLensTests/QuickActionPluginsTests.swift) 与 [设置测试](../../Tests/EchoLensTests/PluginSettingsTests.swift) |

## 如何试用

[时间戳与日期](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/SwiftTime-1.1.3.elpk) · [浏览器搜索](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/GoBrowser-1.1.3.elpk) · [开发者工具](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/RustTools-1.1.3.elpk) · [下载 Skill](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/echolens-plugin.zip)

下载可信来源的 `.elpk` 文件，双击即可在 EchoLens 中确认导入，无需解压。旧版 ZIP 先解压，源代码则按[开发指南](DEVELOPMENT.md)构建。成功导入后，应用使用独立的[安装副本](IMPORT.md#导入后存在哪里)，可以移除下载文件。在插件详情页点击图标可选择本机的图片，再次点击可更换或恢复默认。

工程提供的三个插件分别使用 `com.echolens.plugin.time`、`com.echolens.plugin.browser` 和 `com.echolens.plugin.tools`。早期版本中已导入的同一插件会沿用原安装编号、启用状态和设置。自建插件请使用自己的反向域名标识。

也可以把插件包或插件文件夹拖到「设置 → 插件」，或点「导入或更新…」选择一个或多个文件、目录或解压后的合集。核对名称、版本与指令，点「!」查看路径、摘要与风险，再确认导入。新插件默认停用。单个新插件会自动打开专属页，批量导入后点击卡片进入。可先调整设置、查看快捷键和复制示例，确认信任后再启用。⌘F 可以按名称或指令搜索。输入 `/base` 等只有一项匹配的关键词，按回车查看详情，⌘[ 回到原来的筛选结果。

按 ⌥ Space 后手动键入 `/`，再输入指令与参数，或粘贴从插件页复制的完整示例。也可先模糊搜索指令名，按回车补全，再补上参数。结果出现后用 ↑ ↓ 选择，按回车复制文本。浏览器指令按回车在默认浏览器中打开目标网址。普通快译里粘贴的内容仍按原文处理。

| 插件 | 可直接输入 | 行为 |
| --- | --- | --- |
| [Swift · 时间戳与日期](../../Examples/Plugins/SwiftTime) | `/ts 1700000000000` 或 `/ts 2023-11-15 06:13:20 +08:00` | 秒、毫秒与日期互转，显示本地时间、UTC 和 ISO 8601。`/ts now` 查看当前时刻 |
| 同上 | `/date 2026-12-31 +5bd` 或 `/date 2024-02-28 .. 2024-03-04` | 加减日期或计算天数和周一至周五的天数，不扣除法定节假日 |
| [Go · 浏览器搜索](../../Examples/Plugins/GoBrowser) | `/open example.com` 或直接键入「打开链接 example.com」 | 预览网址。确认后用默认浏览器打开 HTTP 或 HTTPS 链接，默认补全 HTTPS |
| 同上 | `/google C++ & Swift` 或直接键入「谷歌搜索C++ & Swift」 | 预览检索词，确认后在默认浏览器打开 Google。可指定界面语言和精确搜索 |
| [Rust · 开发者工具](../../Examples/Plugins/RustTools) | `/json /users/0/name {"users":[{"name":"Echo"}]}` | 按 JSON Pointer 取值。省略路径时返回格式化和紧凑版本，以及前八个字段或元素（可关闭） |
| 同上 | `/url https://example.com/?q=hello&utm_source=mail#top` | 在本机去除常用跟踪参数，解析主机与重复参数，保留其他参数顺序、编码和锚点 |
| 同上 | `/case HTTPServer2 Client` | 返回蛇形、短横线、两种驼峰和全大写下划线格式 |
| 同上 | `/base -0xFF` | 有符号 64 位整数的十六、二、八、十进制互转 |

## 示例的输入约定

- `/ts` 对整数按数字位数识别。1 至 10 位按秒处理，11 至 15 位按毫秒处理。可用 `s` 或 `ms` 消除歧义。小数秒最多三位，整数秒向下取整。日期默认使用本机时区，也可在设置页选择常用时区，可追加 `UTC`、`+08:00` 或 `America/New_York`。遇到重复的当地时间要指定偏移量。不存在的当地时间不自动顺延。日期按公历延伸至 0001 至 9999 年。数值偏移最多为正负 14 小时，分钟为 00 至 59。
- `/date` 支持 `today`、`tomorrow`、`yesterday`、今天、明天、昨天，以及 `d`、`w`、`mo`、`y`、`bd` 或天、周、月、年、工作日。`..` 左右的日期差带方向，工作日计数取较早日期到较晚日期的左闭右开区间。
- 浏览器插件支持两种中文口令。可以从空白快译框直接键入，或在搜索框输入、粘贴。普通快译中粘贴的文本、自动读取的剪贴板、输入法组字都不会直接启动浏览器插件。禁用后不再匹配这两个口令。
- `/json` 参数和每条输出各限 8,000 个 Unicode 码点。格式化会超限时仅提供能完整显示的其他结果，不截断 JSON。路径中的 `~` 和 `/` 分别写成 `~0` 和 `~1`。输出会将不可见的格式控制符写为 JSON 转义，解码后保留原值。对象会重新序列化，键顺序和空白可能变化，重复键只保留最后一个值。`/url` 仅处理没有账号密码的 HTTP 或 HTTPS 地址。清理结果适用于普通分享链接，带签名的地址应保留原样。

## 更新已安装的插件

双击新版 `.elpk`。也可以在「设置 → 插件 → 导入或更新…」中多选新版插件包或文件夹。核对版本变化和勾选项。原副本保留到新副本校验通过。卡片上会显示新版本号。无需先移除，移除会一并删除设置。

- 同一标识的更高版本在原位置更新。可用的开关和选项会保留，新增或已失效的设置会使用新版默认值。
- 停用的插件仍停用。更新启用中的插件时，先核对名称、版本和标识。确认信任后继续启用，取消则保留旧版。
- 完全相同的包会跳过，已损坏或丢失的副本可以用原包修复。低版本、同版本内容不同或占用了其他插件指令的包不会替换当前版本。多选时各项独立处理。
- 更新 EchoLens 本身不会改动独立安装的插件。

三个示例的预览均在本机完成。只有确认浏览器操作后，默认浏览器才会访问目标网站或将检索词发送给 Google。示例不随应用自动安装。其他外部插件是本机程序，启用前应核实其来源。
