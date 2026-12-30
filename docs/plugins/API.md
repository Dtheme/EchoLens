# EchoLens 插件接口 v1

适用版本为 0.2.0 Build 5。协议实现见 [清单校验与安装](../../Sources/EchoLens/QuickActions/Plugins/External/ExternalPlugin.swift) 和 [进程通信](../../Sources/EchoLens/QuickActions/Plugins/External/PluginProcess.swift)。构建、调试和测试见[开发指南](DEVELOPMENT.md)。

## 1. 外部插件包

每个插件可以交付一个 `.elpk` 文件，开发时也可导入原文件夹。两种入口共用清单、签名、安装及升级规则。

### ELPK v1 单文件格式

[宿主声明](../../Resources/Info.plist)的文件类型为 `com.echolens.plugin-package`，扩展名为 `elpk`。修改关联时一并检查 [Apple 文件类型声明](https://developer.apple.com/documentation/uniformtypeidentifiers/defining-file-and-data-types-for-your-app)和 [AppKit 打开文件事件](https://developer.apple.com/documentation/appkit/nsapplicationdelegate/application(_:open:))。一个文件只封装一个插件。所有整数均为大端无符号 32 位整数，长度按字节计。格式版本、清单的 `protocolVersion` 和插件的 `version` 独立演进。

| 偏移 | 字节数 | 内容 |
| --- | ---: | --- |
| 0 | 4 | ASCII `ELPK`，十六进制 `45 4c 50 4b` |
| 4 | 4 | 格式版本，当前为 1 |
| 8 | 4 | 清单长度 M，1 至 16,384 |
| 12 | 4 | 程序长度 N，1 至 33,554,432 |
| 16 | M | `plugin.json` 原始 UTF-8 字节 |
| 16 + M | N | 已签名的 `plugin` 原始字节 |
| 16 + M + N | 32 | 上述头、清单、程序拼接后的 SHA-256 原始摘要 |

总长必须等于 `48 + M + N`。不压缩，不携带路径、额外文件或尾随数据。重命名 ZIP 无法生成此格式。构建示例见[打包器](../../Scripts/package_plugin.swift)。

[读取实现](../../Sources/EchoLens/QuickActions/Plugins/External/PluginPackage.swift)只接收本地普通文件，拒绝符号链接。后台先检查文件头与总长，再按最多 256 KiB 一块读取程序，校验包摘要。临时目录仅对当前用户开放，保留源文件的 `com.apple.quarantine` 标记到程序。预检和确认分别读取原件，用后移除临时目录。包摘要用于检测内容损坏。导入页展示的是程序摘要，宿主还要检查程序签名和清单。上述检查都不能替代用户对来源的判断。

### 开发用文件夹

宿主从插件文件夹顶层读取两个固定名称。

```text
SwiftTime/
├── plugin.json
└── plugin
```

- `plugin.json` 是 UTF-8 JSON 普通文件，大小为 1 至 16,384 字节。
- `plugin` 是具有执行权限的 64 位 macOS Mach-O 或通用二进制，大小为 1 至 33,554,432 字节。导入时校验代码签名。开发构建可用本机 ad hoc 签名。
- 目录和两个文件都不接受符号链接。安装时只复制 `plugin`，清单元数据保存在偏好中。其他同级文件、动态库、解释器、脚本和资源不随包安装。不要依赖工作目录或程序文件名。
- 支持单架构或通用包。单架构需与运行环境兼容。签名校验通过不能证明作者身份、代码安全或 CPU 架构可执行。

一次单独选择或拖入一个合集目录时，宿主只检查第一层，忽略隐藏项。合集应包含 1 至 64 个真实的插件文件夹，每个都有 `plugin.json`。如果顶层已有 `plugin.json`，就按单个插件处理。混有其他可见文件、层级更深或超过此数量时，直接多选要导入的插件文件夹。ZIP 需要先解压。详见[导入流程](IMPORT.md)。

## 2. plugin.json

以下为时间插件的精简清单。完整示例见 [Swift](../../Examples/Plugins/SwiftTime/plugin.json)、[Go](../../Examples/Plugins/GoBrowser/plugin.json)、[Rust](../../Examples/Plugins/RustTools/plugin.json)。

```json
{
  "protocolVersion": 1,
  "id": "com.echolens.plugin.time",
  "name": "Timestamp & Date",
  "localizedNames": { "zh-Hans": "时间戳与日期" },
  "version": "1.1.3",
  "icon": "clock",
  "commands": [
    {
      "keyword": "ts",
      "name": "Unix timestamp",
      "localizedNames": { "zh-Hans": "时间戳转换" },
      "example": "1700000000000"
    }
  ]
}
```

| 字段 | 类型 | 约束 |
| --- | --- | --- |
| `protocolVersion` | 必填整数 | 固定为 `1`。不支持的版本拒绝导入 |
| `id` | 必填字符串 | 全局唯一、最多 100 个 UTF-8 字节。匹配 `^[a-z][a-z0-9-]*(\.[a-z0-9-]+)+$`。建议使用自有反向域名 |
| `version` | 必填字符串 | 插件版本。两段或三段十进制数字，以点分隔，最多 24 字节，如 `1.0`、`1.2.3`。按数字段比较，缺少末段时按 0 比较 |
| `name` | 必填字符串 | 单行显示名，最多 60 个字符 |
| `localizedNames` | 可选对象 | 语言标识到显示名的映射。键最多 20 字符，值最多 60 字符。优先匹配界面语言，再取两字母语言代码，最后回退到 `name` |
| `icon` | 可选字符串 | 最多 32 个字符。支持 `clock`、`globe`、`code`。省略或不认识时显示拼图图标。用户选择的[本地图标](IMPORT.md#自定义插件图标)独立保存，清单不接受图片数据或图片路径作为图标资源 |
| `settings` | 可选数组 | 设置分组，最多 8 组、共 24 项，详见下文 |
| `commands` | 必填数组 | 1 至 12 个指令对象。按清单顺序展示，共用一个启停开关 |
| `commands[].keyword` | 必填字符串 | 匹配 `^[a-z][a-z0-9-]{1,23}$`。不带 `/`，不区分输入时的英文字母大小写 |
| `commands[].name` | 必填字符串 | 指令显示名，限制同插件 `name`。默认名和当前界面语言的显示名均可参与搜索 |
| `commands[].localizedNames` | 可选对象 | 本地化指令显示名，规则同插件 `localizedNames` |
| `commands[].example` | 必填字符串 | 1 至 100 个字符的示例参数，不包含指令名。宿主组合成 `/keyword example`，供用户复制 |
| `commands[].browserAction` | 可选字符串 | 只允许 `open` 声明 `openURL`、`google` 声明 `googleSearch`。省略时结果为复制文本 |

单行字段不能全是空白，不能含换行、双向控制符或普通控制字符。字数按 Swift `String.count` 计。指令名不能与同包、其他已安装插件、五条内置指令或其别名冲突，已关闭的插件仍占用指令名。当前保留的英文指令及别名为 `shot`、`doc`、`history`、`check`、`settings`、`jt`、`jp`、`screenshot`、`pdf`、`srt`、`wd`、`subtitle`、`jl`、`ls`、`hq`、`jc`、`sz`、`preferences`。以 [QuickAction.Command](../../Sources/EchoLens/QuickActions/QuickActionSearch.swift) 为准。

### 插件设置

[PluginSettings.swift](../../Sources/EchoLens/QuickActions/PluginSettings.swift) 定义可声明的控件。宿主在独立页面按清单顺序渲染每一组。下面是可并入清单顶层的示例。

```json
{
  "settings": [
    {
      "name": "Display",
      "localizedNames": { "zh-Hans": "显示" },
      "fields": [
        {
          "key": "iso",
          "type": "toggle",
          "name": "Include ISO 8601",
          "localizedNames": { "zh-Hans": "显示 ISO 8601 格式" },
          "hint": "Add a UTC result such as 2023-11-14T22:13:20.000Z.",
          "localizedHints": { "zh-Hans": "额外显示 UTC 时间，例如 2023-11-14T22:13:20.000Z。" },
          "defaultValue": "true"
        },
        {
          "key": "unit",
          "type": "choice",
          "name": "Preferred unit",
          "localizedNames": { "zh-Hans": "优先显示的单位" },
          "defaultValue": "s",
          "options": [
            { "value": "s", "name": "Seconds", "localizedNames": { "zh-Hans": "秒" } },
            { "value": "ms", "name": "Milliseconds", "localizedNames": { "zh-Hans": "毫秒" } }
          ]
        }
      ]
    }
  ]
}
```

| 字段 | 约束 |
| --- | --- |
| `settings` | 可省略或给空数组。最多 8 组，所有组加起来最多 24 个字段。仍受 16,384 字节清单限制 |
| `name`、`localizedNames` | 分组、字段和选项都需要名称。本地化规则与清单名称相同 |
| `fields` | 每组至少一个字段。字段键在整个插件内唯一 |
| `fields[].hint` | 可选的单行说明，显示在设置项标题下。1 至 120 个字符，不能全为空白。只用于展示，不加入请求的 `settings` |
| `fields[].localizedHints` | 有 `hint` 时可提供。语言标识最多 20 个字符，每条说明与 `hint` 限制相同。按界面语言、两字母语言代码、默认说明的顺序取值 |
| `key` | 匹配 `^[a-z][a-zA-Z0-9_]{0,39}$`。稳定键与本地化标题分开 |
| `type`、`defaultValue` | 必填字符串。`toggle` 使用 `"true"` 或 `"false"`，不带选项。`choice` 的默认值必须与某一选项的 `value` 一致 |
| `options` | 仅 `choice` 使用，2 至 16 个对象。每个 `value` 是唯一、非空、最多 64 个 UTF-8 字节的单行字符串 |

不支持的类型、重复键或错误的默认值会使整个清单校验失败。只保存与默认值不同的偏好，按安装实例隔离。用户修改设置会让旧查询失效。重启时过滤未知键，失效选项回退到默认值。关闭不清除偏好，移除会删除该实例的设置。没有密码框或安全存储，勿索要密钥。

## 3. 调用条件与请求

常规调用时，用户进入搜索并输入完整的 `/keyword 参数`。手动键入 `/` 进入搜索时，输入栏左侧已提供前缀。通过搜索按钮或「搜索优先」进入时，应显式输入带斜杠的指令，或选中指令按回车补全。

- 浏览器指令也支持下文的中文口令。空输入、模糊查找、仅有指令名、参数为空、输入法正在组字、插件未启用时，都不启动外部进程。普通快译中的粘贴、拖放、撤销恢复及「作为原文」均按原文处理。
- 完整指令及非空参数停顿约 90 毫秒后启动预览。**输入期间可能调用多次**。插件应当只计算结果，不执行持久化操作。用户按回车由宿主复制选中行或打开确认过的浏览器目标，不会再次调用插件。
- 一次请求创建一个程序进程。无命令行参数，无 shell。宿主向标准输入写入一个完整的 UTF-8 JSON 对象，随后关闭写端。读取到 EOF 即可解析，不能依赖行尾换行符。
- 宿主只传协议版本、指令、参数、界面语言和当前插件的声明设置。程序环境显式设置 `LANG=en_US.UTF-8`，不会另行转交宿主的环境变量集合、翻译引擎密钥、剪贴板内容或文件夹授权清单。不要把环境变量过滤视为安全隔离。

```json
{
  "version": 1,
  "command": "ts",
  "query": "1700000000000",
  "language": "zh-Hans",
  "settings": { "iso": "true", "unit": "ms", "zone": "local" }
}
```

| 字段 | 类型 | 含义 |
| --- | --- | --- |
| `version` | 整数 | 固定为 1 |
| `command` | 字符串 | 命中的小写 `keyword`，无斜杠 |
| `query` | 字符串 | 去掉首尾空白的参数，保留内部空格。搜索框粘贴的换行会转成空格 |
| `language` | 字符串 | 宿主首选界面语言，例如 `zh-Hans` 或 `en`。示例插件对中文以外的语言使用英文 |
| `settings` | 可选字符串字典 | 仅传当前插件在清单中声明的字段，含未改动的默认值。没有声明设置时省略，保持旧请求兼容 |

`query` 最多 **8,000 个 Unicode 码点**。计算时不包含斜杠、指令名和两端的空白，JSON Pointer 属于参数。8,001 个码点时宿主保留原文并提示，不启动插件。中文“汉”和单个“😀”各算一个码点，组合字符可能占多个。Swift 用 `unicodeScalars.count`、Go 用 `utf8.RuneCountInString`、Rust 用 `chars().count()`。

整个序列化请求不超过 65,536 字节，包含 JSON 字段名、转义和 UTF-8 多字节字符。按字节分批读写，勿假设一次读取即可获得所有输入。

## 4. 响应

成功时向标准输出写一个 UTF-8 JSON 对象并以状态码 0 退出。允许尾部换行。宿主丢弃标准错误，标准输出不能夹带日志或第二个对象。

```json
{
  "version": 1,
  "items": [
    { "text": "2023-11-14 22:13:20", "subtitle": "UTC" },
    { "text": "2023-11-14T22:13:20.000Z", "subtitle": "ISO 8601" },
    { "text": "1700000000", "subtitle": "Unix 秒" }
  ]
}
```

| 字段 | 类型 | 约束 |
| --- | --- | --- |
| `version` | 必填整数 | 固定为 1 |
| `items` | 必填数组 | 0 至 12 行，保持返回顺序。第一行默认选中，允许内容相同 |
| `items[].text` | 必填字符串 | 复制内容或待校验的网页地址，单项不超过 8,000 个 Unicode 码点。允许 LF 换行，不允许纯空白、双向控制符和普通控制字符。缩进使用空格 |
| `items[].subtitle` | 可选字符串 | 1 至 80 个单行字符。宿主另附 `/keyword`，这部分不会复制 |
| `message` | 可选字符串 | 1 至 120 个单行字符。仅在 `items` 为空时允许，适合提示输入格式或无法计算的原因 |

多行内容直接放进 `text`，由 JSON 编码器转义。列表会折叠换行、缩短长标题。选中多行或超过 60 个字符的内容时显示可滚动的完整预览，回车复制原始 `text`。

```json
{
  "version": 1,
  "items": [
    { "text": "{\n  \"id\": 42\n}", "subtitle": "格式化" },
    { "text": "{\"id\":42}", "subtitle": "紧凑 JSON" }
  ]
}
```

遇到用户可以修正的问题时返回空列表和提示。

```json
{
  "version": 1,
  "items": [],
  "message": "该时间出现两次，请指定 UTC 偏移量。"
}
```

只返回空数组时，宿主显示该指令的示例。出现无效响应、进程崩溃、非零退出码、超时或超限时，宿主展示失败提示、保留输入，回车不会复制。未知 JSON 字段会被忽略。普通指令即使返回网址也只会复制。没有任意脚本、系统命令或读取文件的宿主动作接口。

### 浏览器动作

[GoBrowser 清单](../../Examples/Plugins/GoBrowser/plugin.json) 展示两条可选动作。命令名和动作必须匹配。宿主还允许在搜索框或从空白快译框直接键入中文口令。无参数时给出示例，组字期间不执行。普通快译的粘贴和自动导入不交给插件。完整选中旧文本并手动改写后才视为新的键入。

| 声明 | 对应输入 | 唯一允许的成功结果 |
| --- | --- | --- |
| `open` + `openURL` | `/open example.com`、`打开链接 example.com` | `items[0].text` 为原 HTTP(S) 网址，或在缺少协议且 `autoHTTPS` 不为 `"false"` 时添加 `https://` 的原网址。禁止用户名、密码、空端口、越界端口和错误的百分号编码 |
| `google` + `googleSearch` | `/google C++ & Swift`、`谷歌搜索C++ & Swift` | 仅 `https://www.google.com/search`，参数依次为可选的 `hl` 和必填的 `q`。仅当语言设置不为 `auto` 时传 `hl`。精确搜索时用一对英文双引号包围原词。空格编码为 `%20`，加号编码为 `%2B` |

成功时仅接受一条结果。无效输入仍用空数组和 `message`。示例请求与响应如下。

```json
{"version":1,"command":"google","query":"C++ & Swift","language":"zh-Hans","settings":{"language":"auto","exact":"false","autoHTTPS":"true"}}
```

```json
{"version":1,"items":[{"text":"https://www.google.com/search?q=C%2B%2B%20%26%20Swift"}]}
```

[宿主校验](../../Sources/EchoLens/QuickActions/Plugins/External/PluginBrowserLink.swift)将目标与本次输入、设置逐项比对。支持带域名的 HTTP(S) 地址、`localhost`、完整 IPv4 和方括号包围的 IPv6。端口范围为 1 至 65535。宿主在打开前独立检查，输入期间不打开网址。按回车或单击候选才会调用系统默认浏览器。浏览器打开网址后，网站可能收到请求。打开失败时保留查询。插件程序本身仍须可信。

## 5. 运行与信任边界

| 条件 | 宿主行为 |
| --- | --- |
| 打开插件包或选择文件夹 | 后台校验清单、程序签名和摘要。确认后复制，复核清单、程序摘要、签名、原安装记录和指令冲突。取消检查或重选不会修改安装目录 |
| 导入成功 | 新建随机 UUID，保存独立二进制副本、清单和 SHA-256 摘要。默认停用。导入不执行程序 |
| 开启 | 展示身份和沙盒风险，确认后保存选择。重启保留 |
| 每次请求 | 后台核对文件类型、大小、执行权限与摘要。按 256 KiB 分块读取，每块之间检查取消状态。文件被改动或丢失时拒绝运行 |
| 超过 2 秒或标准输出大于 65,536 字节 | 放弃结果，结束仍在运行的直接子进程。时间预算针对进程通信，文件校验和排队另计 |
| 编辑、停用、关闭、移除 | 取消当前查询，丢弃过期结果，重新启用也不会沿用原选中项。移除只删除宿主保存的副本、设置及记录 |
| 导入新版 | 以迁移后的 `id` 匹配原插件。版本须递增，例如 `1.10` 大于 `1.9.9`。仅可复用自己的指令，其他插件已占用的指令会阻止更新 |
| 更新确认 | 更新启用中的插件时，需明确确认信任所选新版，回车不会默认确认。取消保留旧版。已停用的插件在更新后仍停用。导入和升级都不会主动运行插件 |
| 再次导入 | 清单和文件摘要都相同时跳过完整副本，丢失或损坏的副本可用原包修复。内容不同但版本相同、降级和无效包均不替换旧版 |

升级时保留目录顺序。对旧版和新版中 `key` 与 `type` 相同的字段，若新定义接受旧值，保留当前值，包括原先的默认值。其他字段采用新默认值，已删除的字段不会继续发送。宿主在检查时列出无法迁移的自定义项，仅保存与新默认值不同的选项。开发者跨版本应保持设置键和选项值稳定。

插件标识只用于匹配，不能证明来源。每次更新使用新 UUID 保存独立的程序副本和兼容设置。确认后切换版本、停止旧查询并使旧候选失效。旧版确认框和设置操作不能修改新版。批量导入的成败按插件分别处理。

宿主将工程随附的早期时间、浏览器和开发者工具插件标识迁移到[当前标识](README.md#如何试用)，保留安装编号、启用状态和设置。已有插件占用目标标识时不覆盖。第三方插件应保持原有标识不变。

副本位于 `~/Library/Application Support/EchoLens/Plugins/<UUID>`。协议限制宿主主动发送的数据和接受的操作。**当前外部进程在沙盒外运行**，可能自行读写文件、访问网络或启动其他进程。超时控制只覆盖直接子进程。授权给内置文件搜索的目录范围不会约束外部程序。只启用自行构建或已审查来源的插件。

## 6. 内置 Swift 接口

[QuickActionPlugin 和 QuickSearchProvider](../../Sources/EchoLens/QuickActions/QuickActionPlugins.swift) 是应用内部接口，随宿主一起编译。插件通过 `settings` 描述专属页可编辑项。预览闭包接收原文、模式和设置字典，在主线程同步返回 `QuickPreview?`，`nil` 表示未命中。异步查询实现 `accepts`、`search`、`cancelQuery`、`stop`，从 `search(_:excluding:settings:publish:)` 获取当前选择，通过主线程回调发布 `QuickSearchBatch`。外部二进制只实现上面的 JSON 协议，不链接这些 Swift 类型。
