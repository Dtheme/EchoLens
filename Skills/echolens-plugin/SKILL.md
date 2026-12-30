---
name: echolens-plugin
description: "为 EchoLens 的 ⌥ Space 面板创建、修改、测试和打包本地外部插件。适用于用户想让 EchoLens 支持自定义 /指令、为插件增加设置或升级 .elpk 的请求。Use for EchoLens plugin development and packaging, including Swift, Go and Rust. Do not trigger for general translation, unrelated plugins or simply using an installed command."
metadata:
  version: "0.2.0-5"
---

# EchoLens 插件开发

适配 EchoLens 0.2.0 Build 5，协议 v1，ELPK v1。整个文件夹可独立使用。用用户的语言回复。

## 把想法变成一条指令

1. 从用户给的例子确定指令、参数、输出顺序、回车后想复制的内容和需要长期保存的偏好。例子已足够就直接做。只有影响结果的歧义才需要追问，如金额的舍入规则。
2. 先看[协议与边界](references/v1.md)。适合做成本地转换、查询和多行备选结果。预览会在打字时重复执行，不写文件、不读剪贴板、不打开网页、不启动其他程序、不传出输入。回车由宿主复制选中的文本，浏览器只有两种固定动作。遇到需要后台监听、通用系统操作或自定义窗口的请求，说明限制并给出可行的交互。
3. 优先用 Swift 标准库和 Foundation。用户指定 Go 或 Rust 时使用对应模板。保留已有项目的语言、目录、设置键和稳定 ID。若已有项目使用自定义构建脚本，沿用原流程并按 v1 协议验收。对现有项目先检查清单、源代码、依赖和构建钩子，不执行来路不明的包。
4. 在用户工作区创建独立项目，不改动 EchoLens 源码或已安装插件。把下方的 `SKILL` 设为**本文件所在文件夹**的绝对路径。在 macOS 使用 Python 3.9+ 和相应工具链。

```sh
tool="$SKILL/scripts/plugin.py"
python3 "$tool" new ./Duration --language swift --keyword duration --id local.echolens.duration --name "Duration"
```

`new` 只写入新目录。默认项目演示统计 Unicode 码点和字节。把演示逻辑、清单和测试一起换成用户的功能。不要只改名称。Swift 入口为 `main.swift`，Go 为 `main.go`，Rust 为 `src/main.rs`。Go、Rust 离线编译，Rust 首次需要缓存 `serde_json`，可在检查依赖后通过项目的 `cargo fetch` 准备。保留生成的 Cargo.lock 和二进制名 `echolens-plugin`。

## 实现和验证

- 编辑 `plugin.json`、源代码和 `cases.json`。每条命令都提供可成功运行的示例和至少一个有精确期望值的测试。检查常规输入、错误提示、相关设置、Unicode 和长度边界。设置用字符串。输出超限时给可读提示，保留完整数据。
- 例如 `/duration 3661` 要把第一项换成 `01:01:01`，可选第二项为中文时长。调整命令名、示例和设置，解析非负整数秒，拒绝越界输入。对应测试可以写成下面这样。

```json
[
  {"command":"duration","query":"3661","language":"zh-Hans","texts":["01:01:01","1小时1分1秒"]},
  {"command":"duration","query":"0","settings":{"showWords":"false"},"texts":["00:00:00"]},
  {"command":"duration","query":"-1","language":"zh-Hans","message":"请输入非负整数秒"}
]
```

```sh
python3 "$tool" check ./Duration
python3 "$tool" build ./Duration
```

- `check` 静态检查清单和测试输入。复核源代码与构建配置后再用 `build`，它会编译、对新产物作本机 ad hoc 签名、验签、运行示例和测试，通过后才写入 `dist/*.elpk`。已有同名文件会保留。开发重试可用 `--out ./try-2.elpk`，对已导入版本的改动要提高版本号。
- 在 macOS 之外或缺少工具链时，交付源码、已运行的检查、缺少的依赖及下一步命令，明确哪些验证还未做。不要把静态检查算作构建或导入成功。

## 交付给用户

给出源码目录、可用的包、测试结果和一个能直接输入的例子。用户双击本机生成的包，在 EchoLens 确认导入并启用，按 ⌥ Space 手动键入指令，用 ↑ ↓ 选结果，按回车复制。插件详情可改设置和本机图标。更新沿用原 ID，提高插件版本，保留兼容的设置键和值。

外部插件在沙盒外运行。开发、导入和预览不需要完全磁盘访问权限。不要借用或要求用户扩大宿主权限。只为本次已审阅的源码做本机签名。不要重签下载的程序、清除隔离标记、替用户启用插件或发布包。面向其他 Mac 公开分发需单独处理 Developer ID 签名、公证与真实下载验证。
