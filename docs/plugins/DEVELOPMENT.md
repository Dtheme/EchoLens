# EchoLens 插件开发指南

[插件索引](README.md) · [接口文档 v1](API.md) · [语言与分发方案](COMPATIBILITY.md)

## 借助AI的力量，做你自己喜欢的插件

将完整的 [echolens-plugin](../../Skills/echolens-plugin) 文件夹交给可以操作本机文件和编译器的编程助手，告诉它先读 [SKILL.md](../../Skills/echolens-plugin/SKILL.md)。用一个例子约定结果顺序、设置和输入错误时的行为。比如「我想输入 `/duration 3661`，先看到 `01:01:01`，再看到 `1小时1分1秒`。第二行可以关闭。用 Swift 编写，测试后交付源码和包」。

本机准备 Python 3.9+、Xcode 命令行工具和选定语言的编译器。以下命令从仓库根目录演示完整的初始项目，目录名称可换。初始示例统计文本的码点和字节数。

```sh
tool=Skills/echolens-plugin/scripts/plugin.py
python3 "$tool" new ./Measure --keyword measure --language swift
python3 "$tool" check ./Measure
# 确认源码、依赖和构建步骤可信后运行
python3 "$tool" build ./Measure
```

生成 `Measure/dist/local.echolens.measure-1.0.0.elpk`。双击导入并启用后，键入 `/measure A🌍` 会看到 2 和 5。替换功能时同时修改源文件、`plugin.json` 和 `cases.json`，已导入的插件沿用 ID 并递增版本。脚本默认不覆盖已有包，不自动启用插件。

自用可在 Mac 上从审阅过的源码构建，脚本自动完成本机 ad hoc 签名，无需购买开发者会员。第三方分发原生程序时，可复用同一团队的 Developer ID 证书。每次修改程序后，使用 Developer ID 签名、Hardened Runtime 和安全时间戳，通过 Apple 支持的容器提交公证。保留公证覆盖的程序字节，再使用下文的 `Scripts/package_plugin.swift` 封装。不要把自定义的 `.elpk` 文件当作 Apple 的公证提交格式。参见 [Apple 公证要求](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)与[自定义公证流程](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)。

维护 Skill 时在仓库根目录执行 `python3 Scripts/check_plugin_skill.py`。需要 Swift、Go、Cargo 和已缓存的 Rust 依赖。脚本比对 Xcode 工程与 Skill 的版本，在临时目录验证独立副本，核对三种语言的生成结果、打包字节、宿主导入及本地预览，并清理临时项目。加 `--zip build/quick-actions/echolens-plugin.zip` 可把通过验证的 Skill 导出到新文件。

## 1. 选择接入方式

需要自动识别普通快译文本、访问受保护目录或调用宿主窗口时，先评估内置 Swift 插件。独立的输入工具优先做成外部命令。外部程序只需读取标准输入、计算并把结果写到标准输出，无需链接 EchoLens 或增加 Xcode target。

| 技术 | 适合的任务 | 项目内可运行的参考 |
| --- | --- | --- |
| Swift + Foundation | 日历、区域格式、时区和 macOS 原生数据类型 | [时间戳与日期](../../Examples/Plugins/SwiftTime/main.swift) |
| Go 标准库 | 网址校验、查询参数编码、浏览器动作预览 | [浏览器搜索](../../Examples/Plugins/GoBrowser/main.go) 和 [Go 测试](../../Examples/Plugins/GoBrowser/main_test.go) |
| Rust + serde_json + url + ICU4X | 结构化文本解析、精度敏感的 JSON、URL 参数处理 | [主程序](../../Examples/Plugins/RustTools/src/main.rs)、[解析逻辑](../../Examples/Plugins/RustTools/src/inspect.rs) 和 [锁文件](../../Examples/Plugins/RustTools/Cargo.lock) |

在本地开发分支完成改动，遵守[工程规则](../../AGENTS.md)。每个包只包含一个程序，可以为同一用途注册多条指令。新增纯外部能力通常只需在 `Examples/Plugins/` 下新增源文件和清单。

## 2. 从空目录构建第一个插件

以下命令在仓库根目录执行，要求 macOS 26、Xcode 命令行工具和 Swift。它在 `build/` 下创建独立目录，不改动已安装的插件。示例指令 `/upper Echo Lens` 返回 `ECHO LENS`。

```sh
set -eu
mkdir -p build
demo="$(mktemp -d "$PWD/build/PluginGuide.XXXXXXXX")"
mkdir "$demo/Upper"
cat > "$demo/Upper/plugin.json" <<'JSON'
{
  "protocolVersion": 1,
  "id": "org.example.upper",
  "name": "Uppercase",
  "version": "1.0.0",
  "icon": "code",
  "commands": [
    { "keyword": "upper", "name": "Uppercase", "example": "Echo Lens" }
  ]
}
JSON

cat > "$demo/main.swift" <<'SWIFT'
import Foundation

struct Request: Decodable {
    let version: Int
    let command: String
    let query: String
    let language: String
}

let data = FileHandle.standardInput.readDataToEndOfFile()
guard let request = try? JSONDecoder().decode(Request.self, from: data),
      request.version == 1, request.command == "upper" else { exit(2) }
let result = request.query.uppercased()
let items = result.unicodeScalars.count <= 8000 ? [["text": result]] : []
let response: [String: Any] = ["version": 1, "items": items]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: response))
SWIFT

swiftc -O "$demo/main.swift" -o "$demo/Upper/plugin"
codesign --force --sign - --options runtime "$demo/Upper/plugin"
codesign --verify --strict "$demo/Upper/plugin"
printf '%s' '{"version":1,"command":"upper","query":"Echo Lens","language":"en"}' |
  "$demo/Upper/plugin"
printf '\n'
swift Scripts/package_plugin.swift "$demo/ELPK" "$demo/Upper"
```

确认返回的第一行结果中 `text` 等于 `ECHO LENS`。在访达双击上面输出的 `Upper.elpk`，检查指令，再点「导入插件」。核对来源后开启。唤起快译，手动输入 `/upper Echo Lens`。确认只在选择结果后写入剪贴板。移除插件不会删除下载的原件。

### 打包已有插件

签名后，在仓库根目录运行[打包脚本](../../Scripts/package_plugin.swift)。第一个参数为输出目录，其余参数为已构建的插件文件夹。每个目录生成一个同名的 `.elpk`。安装版 EchoLens 会在打开文件时检查[包格式](API.md#elpk-v1-单文件格式)、清单和签名，用户不需要脚本或开发环境。

```sh
swift Scripts/package_plugin.swift build/quick-actions/ELPK \
  build/quick-actions/Plugins/{SwiftTime,GoBrowser,RustTools}
```

向用户提供各自的 `.elpk` 下载链接即可。插件更新沿用清单 `id`，递增 `version` 并重新打包。修改程序后要先重新签名。构建脚本默认生成的 ad hoc 签名仅供本机验证。面向其他 Mac 分发前，另行完成签名、公证和真实下载后的运行验证。打包器不提供公证，也不会清除下载隔离标记。

## 3. 构建随工程提供的三款插件

准备 Swift、Go 1.21 或以上版本和稳定版 Rust/Cargo。首次构建 Rust 依赖时需要联网。三款插件可独立运行，最终用户无需安装编译器。构建方法见[脚本](../../Scripts/build_demo_plugins.sh)。

```sh
# 构建与本机 CPU 匹配的插件
Scripts/build_demo_plugins.sh

# 需要兼容两种 Mac 架构时使用以下两条命令
rustup target add aarch64-apple-darwin x86_64-apple-darwin
Scripts/build_demo_plugins.sh --universal
```

构建脚本自动生成 `build/quick-actions/ELPK/` 下的 `SwiftTime.elpk`、`GoBrowser.elpk` 和 `RustTools.elpk`。文件夹产物分别在 `build/quick-actions/Plugins/SwiftTime`、`GoBrowser`、`RustTools`。可同时选择三个子目录，也可直接把整个 `Plugins` 目录拖到插件页。确认前点「!」核对信息，详见[导入与更新指南](IMPORT.md)。源码目录缺少编译后的 `plugin` 文件，不能直接导入。插件和应用各自构建，常规 `swift test` 或 Xcode 编译不需要 Go 和 Rust。

构建脚本默认使用本机临时签名。正式分发可在运行 `--universal` 时设置 `ECHO_LENS_PLUGIN_SIGN_IDENTITY` 为 Developer ID Application 的名称或指纹。脚本会为三个程序签名并添加时间戳。将签名后的 `Plugins` 目录压缩为 ZIP，使用 `notarytool` 提交 Apple 公证，逐一核对公证日志中的架构和 CDHash。确认通过后分发同一次构建生成的 `.elpk`，不要重新签名或替换其中的程序。

### 修改示例

1. 先查看对应的 `plugin.json`。保留稳定的反向域名标识，更新插件版本，每条指令都写能跑通的 `example`。新指令不可占用现有关键词。
2. 修改程序入口。根据 `command` 路由，读取 `query`、`language` 与可选 `settings`。为测试传入固定时间或固定输入，避免依赖当前时刻。每次输入都可能产生新进程，避免初始化大型运行时。
3. 在插件目录添加独立测试。将跨语言的协议断言补到 [ExternalPluginTests](../../Tests/EchoLensTests/ExternalPluginTests.swift)。只有维护这三款项目示例时才需要同步修改构建脚本和对应集成用例。
4. 重新构建、验证签名并打包。EchoLens 在用户确认后才创建安装副本并记录程序摘要。替换源文件不会升级已安装副本。保持插件标识不变并递增 `version`。双击新版 `.elpk` 或在「导入或更新…」中直接选择新版，原插件启用时核对并确认信任。跨版本保持设置 `key`、类型和选项值稳定，详见[设置迁移与信任](API.md#5-运行与信任边界)。

### 给插件添加设置页

所有插件都有独立页面。点击卡片进入，右上方或右侧开关只管启停。外部插件无需写界面代码。用 `plugin.json` 的可选 `settings` 描述分组，每个字段使用稳定的键，标题可以本地化。宿主在导入时校验，打开页面时不运行插件。

[插件目录](../../Sources/EchoLens/UI/Settings/Plugins/PluginLibrary.swift)从清单读取名称、图标类型和指令。把最常用的指令排在前面，卡片会优先展示它们的名称。按 ⌘F 输入 `/关键词` 可以直接找到排在后面的指令。每条 `example` 只写参数，宿主会补上斜杠和关键词。检查[详情页](../../Sources/EchoLens/UI/Settings/PluginDetailView.swift)时，先保持插件停用，核对各组选项、[快捷键](../../Sources/EchoLens/UI/Settings/Plugins/PluginUsage.swift)、全部示例和版本旁的信息按钮。复制示例也不会执行插件。

1. 参考 [SwiftTime](../../Examples/Plugins/SwiftTime/plugin.json) 声明时区菜单和 ISO 8601 开关。用 `hint` 和 `localizedHints` 解释改变选项会带来什么效果，例如「秒和毫秒都会显示，所选单位排在前面。」简单选项可省略说明。要添加更多分类，追加分组即可。各组约束见[设置格式](API.md#插件设置)。
2. 从请求的 `settings` 读取字符串值。Swift 可用 `request.settings?["iso"] != "false"`，Go 可用 `q.Settings["autoHTTPS"] != "false"`，Rust 可用 `request["settings"]["fields"] != "false"`。保证旧宿主省略字段时仍有合理默认值。
3. 选项仅存放非敏感偏好。修改后即时保存，宿主会让旧的候选失效。返回、重开和关闭插件都保留选择。「恢复默认」仅重置本插件的选项，不改变启停或文件授权。移除后重装是全新的实例。

### 让链接在确认后打开

[GoBrowser](../../Examples/Plugins/GoBrowser/main.go) 只生成地址，不启动浏览器。命令声明 `browserAction` 后，宿主会按[浏览器动作规则](API.md#浏览器动作)校验唯一的目标。点击候选或按回车才调用系统默认浏览器。调试时用 `example.com` 或本机回环地址。禁止在预览时发起请求、写文件或触发系统动作。

## 4. 在终端运行插件

先直接调用程序。每次调用只发一个完整 JSON 请求。程序以 EOF 为输入结束标记。

```sh
plugins="$PWD/build/quick-actions/Plugins"
printf '%s' '{"version":1,"command":"ts","query":"1700000000000","language":"zh-Hans"}' |
  "$plugins/SwiftTime/plugin"
printf '\n'
printf '%s' '{"version":1,"command":"google","query":"C++ & Swift","language":"zh-Hans"}' |
  "$plugins/GoBrowser/plugin"
printf '\n'
printf '%s' '{"version":1,"command":"json","query":"/a/1 {\"a\":[10,42]}","language":"zh-Hans"}' |
  "$plugins/RustTools/plugin"
printf '\n'
```

三条输出应分别包含 `2023-11-14T22:13:20.000Z`、`https://www.google.com/search?q=C%2B%2B%20%26%20Swift`、`42`。如需运行示例的单元测试和集成测试，只使用自己已构建并检查的程序。

```sh
go test Examples/Plugins/GoBrowser/*.go
cargo test --locked --manifest-path Examples/Plugins/RustTools/Cargo.toml \
  --target-dir "$PWD/build/quick-actions/RustTools"
ECHOLENS_DEMO_PLUGINS="$PWD/build/quick-actions/Plugins" \
  swift test --no-parallel --filter 'ExternalPluginTests|PluginSettingsTests|PluginLibraryTests'
```

未设置 `ECHOLENS_DEMO_PLUGINS` 时，SwiftPM 跳过需要运行插件程序的用例。

## 5. 扩展内置插件

[计算器](../../Sources/EchoLens/QuickActions/Plugins/Calculator/CalculatorPlugin.swift) 使用同步预览，适合可快速完成的本地纯计算。[文件和应用搜索](../../Sources/EchoLens/QuickActions/Plugins/LocalSearch/LocalSearchPlugin.swift) 使用异步候选，按各自范围查询和取消。添加插件时把实现放到 `Sources/EchoLens/QuickActions/Plugins/` 下的独立目录，在[注册表](../../Sources/EchoLens/QuickActions/QuickActionPlugins.swift)中提供稳定标识、名称、摘要、符号与能力。避免把业务分支写入视图或输入框。

如需新增系统操作，先定义授权范围、明确确认时机和失败后的用户反馈。现有外部 v1 的默认动作是复制文本，浏览器动作限于两条显式声明的指令。发布前的签名、公证与来源审查另见[兼容方案](COMPATIBILITY.md)。
