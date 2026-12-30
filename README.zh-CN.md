<div align="center">

# EchoLens

<p>在 Mac 上看实时双语字幕，翻译文字和截图，逐段对照阅读文档。</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/tag/v0.2.0"><img src="https://img.shields.io/badge/release-v0.2.0-18181B?style=flat-square&labelColor=27272A" alt="EchoLens 0.2.0 构建 5" /></a>
  <a href="Package.swift"><img src="https://img.shields.io/badge/macOS-26%2B-18181B?style=flat-square&labelColor=27272A" alt="macOS 26+" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-18181B?style=flat-square&labelColor=27272A" alt="MIT License" /></a>
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/EchoLens-0.2.0-5.dmg"><b>下载 Mac 版</b></a>
  ·
  <a href="#安装与构建">安装</a>
  ·
  <a href="#快译与插件">插件</a>
  ·
  <a href="#快捷键与手势">快捷键</a>
  ·
  <a href="README.md">English</a>
</p>

</div>

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/gallery-narrow-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/demo/gallery-narrow-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/gallery-wide-dark.webp" />
    <img src="docs/assets/screenshots/demo/gallery-wide-light.webp" width="880" alt="美咲和 James 用日语和英语讨论顾客弃购的原因，实时字幕双向翻译。快译将会后的日文消息译成中文。文档窗口以中英对照展示瑞·达利欧《原则》中关于制订计划的选段。" />
  </picture>
</p>

## 安装与构建

最低系统要求为 **macOS 26**。Release 版主程序与内嵌的 ONNX Runtime 均包含 Apple 芯片（`arm64`）和 Intel（`x86_64`）两种架构。Apple 芯片已实机验证。在兼容 Tahoe 的 Intel Mac 上，实时转写取决于 Apple 为该设备和语言提供的语音模型，Intel 实机端到端测试尚待完成。[兼容的 Mac 机型](https://support.apple.com/zh-cn/122867) · [Apple 语音识别说明](https://developer.apple.com/documentation/speech/speechtranscriber)

### 安装正式版

下载 [EchoLens v0.2.0（构建 5）](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/EchoLens-0.2.0-5.dmg)，打开 DMG，将 EchoLens 拖入「应用程序」。该版本已使用 Developer ID 签名并通过 Apple 公证。首次使用时，按需授予麦克风、系统音频录制或屏幕录制权限。

### 从源码构建

[下载 EchoLens 0.2.0（构建 5）源码](https://github.com/Dtheme/EchoLens/archive/refs/tags/v0.2.0.zip)。应用代码与正式安装包一致。

安装 Xcode 后，在终端运行以下命令，构建并打开 `main` 分支的最新版本。

```sh
git clone --branch main --depth 1 https://github.com/Dtheme/EchoLens.git
cd EchoLens
./Scripts/build_app.sh release
open build/EchoLens.app
```

开发调试时，可在仓库目录下改用 `./Scripts/run.sh debug`。它会构建调试版并重启 EchoLens。两种构建共用 `build/EchoLens.app`。

界面跟随 macOS 为 EchoLens 设置的语言，支持简体中文、英语、日语、韩语、法语、德语和西班牙语。切换界面语言不会改变语音识别和翻译设置。

## 功能设计

- **实时字幕**　按 **⌥⌘T** 开始或停止翻译。可同时转写麦克风和系统音频，也可以只听某个应用。使用扬声器时，EchoGuard 可减少麦克风重复收音。
- **双向翻译**　支持中、英、日、韩、法、德、西等语言组合，也可手动指定识别语言。本机模型能区分发言者，并尝试分离两人同时说话的片段。
- **悬浮显示**　按 **⌃⇧D** 切换字幕条、滚动弹幕或隐藏字幕。在「设置 → 外观 → 实时字幕」预览样式、调整配色和位置，或试用不同的弹幕速度与轨道数。默认情况下，点击字幕正文会直接操作下方应用。固定字幕条可锁定位置并保持字幕显示。
- **本地与云端**　装好语音和翻译语言包后，默认引擎可离线使用，无需密钥。可选云端音频同传或流式文本翻译，支持近期上下文和自定义术语表。密钥保存在系统钥匙串中。
- **[快译与截屏](#快译与截屏翻译)**　按 **⌥ 空格** 输入文字或粘贴图片提取文字。需要保留画面布局时，按 **⇧⌘A** 截屏，可分别复制译图和译文。
- **[文档与字幕](#文档与字幕翻译)**　按 **⌃⇧F** 打开 PDF、DOCX、DOC、RTF、Markdown 或 TXT 文件，扫描版 PDF 可自动识字。翻译 SRT、VTT、ASS 和 SSA 字幕时保留时间轴。

## 快译与截屏翻译

### Echo 快译

按 **⌥ 空格** 唤出快译。单击原文编辑，双击选词，按住 **⇧** 拖动选字。拖动任意位置即可移动窗口，下次打开时会恢复到上次的位置。

- 按 **↩** 立即翻译。译文就绪后，按 **↩** 复制并关闭窗口。
- 直接输入 `(128+72)*0.85`，下方显示 **170**。按 **↩** 复制数值。输入 `Total: 128 × 2` 时，译文和 **256** 分行显示。用 **↑ ↓** 选择结果，按 **⇧⌘C** 复制并保留窗口。
- 按 **⇧↩** 换行，**⌘V** 粘贴文字或图片，**Delete** 移除图片，**⌘Z** 撤销。编辑多行原文时，在开头按 **↑** 或末尾按 **↓** 选择结果。
- 在空白框或刚唤起时按 **/** 搜指令、应用或文件。按 **↩** 打开选中项，**⌘R** 在访达定位文件，**⌥↩** 加入待译，**Esc** 返回原文。可在「设置 → 通用 → 唤起时」改为「搜索优先」。
- 在「设置 → 插件」分别开关计算器、文件搜索和应用搜索。在「文件搜索 → 允许的文件夹」勾选桌面、文稿或下载项。文件按聚焦索引中的名称匹配，取消勾选后从结果中排除，系统授权记录保留。
- 快译单独记忆翻译引擎。空白窗口默认读取剪贴板，可在「设置 → 通用 → Echo 快译」关闭。自动导入的文字初次处于选中状态。标有 EchoLens 来源的复制结果会跳过自动导入，仍可按 **⌘V** 粘贴。搜索优先开窗跳过剪贴板。
- 纯算式在本机求值。使用云端引擎时，含正文的快译输入、剪贴板文字或图片识别结果在未匹配常用译法时会发送给所选服务。

### 快译与插件

0.2.0 新增插件系统。按 **⌥ Space** 就能算数、找文件、打开应用。还可以安装外部插件，或把自己常做的事写成一条指令。

<details>
<summary>使用插件、导入更新和更换图标</summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/plugins-zh-Hans-dark.png" />
  <img src="docs/assets/screenshots/plugins-zh-Hans-light.png" width="680" alt="插件设置页显示三个内置插件，以及安装后的时间戳与日期、浏览器搜索和开发者工具。" />
</picture>

在「设置 → 插件」按 **⌘F** 搜索名称或指令。点击卡片查看设置、快捷键和用法。只剩一个匹配项时按回车即可进入，按 **⌘[** 返回。内置计算器可调精度，文件搜索能筛选可翻译文档，应用搜索支持按名称开头匹配。

「文件搜索」可以分别勾选桌面、文稿和下载项。需要更广的系统权限时，点「完全磁盘访问权限」旁的「全选并打开设置…」，三个目录会一起选中。是否授权由你在 [macOS 系统设置](https://support.apple.com/zh-cn/guide/security/secddd1d86a6/web)中决定。之后仍可单独取消勾选。

下载 [时间戳与日期](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/SwiftTime-1.1.3.elpk)、[浏览器搜索](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/GoBrowser-1.1.3.elpk)、[开发者工具](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/RustTools-1.1.3.elpk)。这三款插件可单独安装，详见[指令示例](docs/plugins/README.md)。

启用后，试试 `/ts 1700000000000` 转换时间戳，或 `/json {"id":42}` 格式化 JSON。键入「打开链接 example.com」或「谷歌搜索 C++ 学习」，按回车在默认浏览器中打开。

- 双击可信来源的 `.elpk`，核对版本和指令后确认导入。也可将包或已解压的插件文件夹拖入插件页，或点「导入或更新…」多选。新插件默认停用，原生程序在沙盒外运行，请在核实来源后启用。
- EchoLens 将程序保存在 `~/Library/Application Support/EchoLens/Plugins/`，导入后可以移走原件。[直接导入新版](docs/plugins/IMPORT.md)会保留兼容设置。更新已启用的插件时需再次确认信任。
- 点击插件详情页的图标，从本机选一张图片。EchoLens 在本机保存缩略图，更新插件后仍保留。再次点击可更换或恢复默认图标。

</details>

<details>
<summary>借助AI的力量，做你自己喜欢的插件</summary>

把你想输入什么、期望看到什么、最常复制哪一项告诉 Agent。比如给做饭的人换算食谱份量，给剪辑师把秒数换成时间码，或者按自己的习惯整理会议笔记。插件的功能由你来定。

[下载 Skill](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/echolens-plugin.zip)并解压，把 [echolens-plugin 文件夹](Skills/echolens-plugin)完整交给能读写文件、运行命令的编程 Agent，先让它阅读 [SKILL.md](Skills/echolens-plugin/SKILL.md)。使用 Codex 时也可以按[安装说明](https://developers.openai.com/codex/skills/)放到 `~/.agents/skills/echolens-plugin/`，用 `$echolens-plugin` 调用。无需编译 EchoLens。

> 帮我做一个时长换算插件。输入 `/duration 3661`，第一行显示 `01:01:01`，第二行显示 `1小时1分1秒`。我想按回车复制选中的一行，设置里可以关闭第二行。只在本机计算。请用 Swift 实现，测试零秒、负数和超过一天的时长，交付源码和可导入的 `.elpk`。

Skill 提供 Swift、Go、Rust 模板和本机测试、打包工具。开发需要 Mac、Python 3.9+ 和对应编译器。检查生成的源码后再构建，双击生成的包，确认导入并启用。在 **⌥ Space** 中键入指令，用 **↑ ↓** 选结果，按回车复制。

预览会在输入时反复执行。v1 支持返回文本及两种浏览器操作。本机自用可用临时签名，公开分发原生程序还需处理签名和公证。详见[开发指南](docs/plugins/DEVELOPMENT.md)和[接口文档](docs/plugins/API.md)。

</details>

在「设置 → 外观 → Echo 快译」切换翻译、搜索和计算示例，实时预览配色、不透明度、圆角、边框和字号。选择「默认」可回到原来的样式，再选「自定」可找回上次的调整。也可以单独隐藏输入栏左侧的 Echo 图标。

### 截屏翻译

按 **⇧⌘A**，单击窗口或拖动框选区域。按住 **⌥** 暂停窗口吸附，框选时按住 **空格** 移动选区，按 **Esc** 取消。

文字识别和译图合成都在本机完成。**译文先显示，译图随后生成**，复制文字无需等待排版。

- **复制**　默认选中下方译文。按 **↑** 选中译图，按 **↓** 回到译文。按 **↩** 复制选中项并关闭，译图会以原尺寸 PNG 复制。**⌘C** 优先复制选中的文字，否则复制当前行并保留卡片。**⇧⌘C** 直接复制译文并保留卡片。
- **对照**　双击译图或按 **空格** 放大，按住 **⌥** 查看原图，按 **Esc** 返回。排版会尽量保留嵌套截图中的图标、字号和背景。识别不稳、空间不足或背景复杂的区域可能保留原文，卡片左下角会显示数量。
- **校订**　点击顶部原图或按 **⌘E** 修改识别文字，停顿后自动重译。点击下方译文可直接修订，按 **⌘↩** 应用并更新译图，按 **Esc** 取消。
- **录屏权限**　首次使用时，可将授权引导中的 EchoLens 拖入系统设置的「录屏与系统录音」列表。已有 EchoLens 时，打开旁边的开关即可。

## 文档与字幕翻译

按 **⌃⇧F** 打开文档窗口，拖入文件后按 **⌘↩** 开始翻译。单个文件会直接展开阅读，多文件可从左侧队列切换。翻译期间可以继续拖入文件，新增文件留到下一轮处理。中途停止后，保留文件和翻译设置即可继续补译。

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/document-compact-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/demo/document-compact-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/document-detail-dark.webp" />
    <img src="docs/assets/screenshots/demo/document-detail-light.webp" width="880" alt="瑞·达利欧《原则》英文选段与中文译文逐段对照。作者用没赶上火车的例子，说明直接原因和根本原因的区别。" />
  </picture>
</p>

- **对照阅读**　可选双栏、逐段、译文或原文。窄窗自动切为逐段对照。按住 **⌥** 悬停，单语视图可查看另一种语言，双语视图会突出当前段落。点击段号可固定对照。
- **查找**　点文件名跳转到章节、PDF 页码或字幕时间。按 **⌘F** 搜索原文和译文，点工具栏的访达图标可定位原文件。
- **校订**　点「核对译文」检查数字差异、缺译或字幕标记。双击译文，从点击处开始编辑。移开焦点或按 **⌘↩** 保存，按 **Esc** 取消。右键可还原机器译文。
- **导出**　按 **⌘S** 选择当前文件或全部可导出文件。文档可导出为 PDF、Word、Markdown 或纯文本。单语或双语导出顺序与阅读视图相互独立。PDF 会重新排版，未翻译的段落保留原文。

<details>
<summary>查看文档与字幕导入界面</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/document-import-dark.webp" />
    <img src="docs/assets/screenshots/document-import-light.webp" width="720" alt="EchoLens 文件导入窗口，支持拖入 PDF、DOC、DOCX、RTF、Markdown、TXT、SRT、VTT、ASS 和 SSA 文件" />
  </picture>
</p>

</details>

## 译文核对与常用译法

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/quick-saved-dark.png" />
    <img src="docs/assets/screenshots/demo/quick-saved-light.png" width="620" alt="快译使用本机保存的常用译法，将 Cart abandonment rate 译为「弃购率」。" />
  </picture>
</p>

**保存常用译法。** 在 Echo 快译中点译文旁的书签，或在截屏结果卡左下角菜单中选「保存为常用译法」，就能将原文和译文保存在这台 Mac。到「设置 → 通用 → 常用译法」可搜索、修改、删除或停用复用。最多保存 200 条，每条原文和译文各限 1,000 字。关闭窗口或清空草稿不会删除已保存的条目。

下次遇到相同原文和语言方向时，快译与截屏翻译直接显示本机译法，跳过翻译请求。匹配会去除首尾空白，保留大小写和标点差异。想看看引擎的新译文，可在快译按 **⌘↩**。使用云端引擎时，这个操作会把原文发给所选服务。

**核对关键数据。** 如果原文说弃购率下降了 18%，译文却写成了 80%，快译会在结果下方标出[数字差异](docs/assets/screenshots/demo/quick-review-light.png)。数字、金额、百分比、链接、邮箱和变量均在本机检查。系统只提示，不会替你修改译文。日期格式、单位换算等情况仍需人工判断。

- 快译会先从语言判断样本中排除网址、邮箱和代码片段，原文仍完整保留。纯数字、链接等缺少语言线索的内容可手动指定语言。
- 云端快译和截屏翻译可逐步显示结果，完成后可按回车复制。文档翻译遇到局部响应损坏时会保留可信片段，优先补译受影响的段落。
- Apple 本地文档翻译会复用同一文档内的重复原文。缓存仅用于当前任务，最多 4,096 条。同时解析最多 2 个文件，DOCX 总解压量上限为 256 MiB。

## 处理管线

<div align="center">
  <img src="docs/assets/architecture.zh-CN.svg" width="880" alt="EchoLens 处理管线" />
</div>

<p>
  麦克风与系统音频独立采集和计时。切换设备、目标应用重启或一路音频短暂中断时，另一路仍可继续识别和翻译。
</p>

## 会话日志与全文检索

默认不自动保存会话。需要会后回看时，在「设置 → 通用 → 会话记录」开启「自动保存会话」。按 **⌃⇧H** 打开翻译记录，可跨会话搜索字幕并查看命中位置的上下文。

开启保存后，EchoLens 将会话事件写入本机的 `.jsonl` 日志，以便异常退出后恢复。会话结束时归档为 `.json` 和 `.md` 文件，全文检索使用本机 SQLite FTS5 索引。

在菜单栏打开「翻译记录」，选中已保存的会话，再点字幕原文即可就地编辑。未改动时，点击附近空白可退出编辑。有未保存的草稿时，点击空白会保留草稿。点击「重译并保存」会在翻译成功后同时更新原文和译文。若只保存原文，仍对应旧原文的译文会标为「译文待重译」。

记录默认显示最新原文。原文有修订的条目会显示「修改记录」，点开即可查看差异。删除的文字带删除线，替换内容紧接在后面。

单条字幕支持加星和添加备注。右键字幕可选择「编辑译文」，也可在会话中修改发言者名称与标题。归档支持导出为 `.md`、`.txt`、`.srt` 或 `.vtt`，可单场导出或将多场会话打包为 `.zip`。记录默认永久保留，也可设置为 7 天、30 天或 90 天后自动移入废纸篓。

## 快捷键与手势

在「设置 → 快捷键」按功能名称或组合键搜索。点击右侧键位可修改下表中的 8 个全局快捷键。各窗口的固定按键按功能分组列出。注册全局快捷键无需辅助功能或输入监听权限。

<table width="100%">
  <thead>
    <tr>
      <th align="left">功能</th>
      <th align="left">默认触发方式</th>
      <th align="left">行为</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>开始或停止翻译</td>
      <td><kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>T</kbd></td>
      <td>切换实时语音采集与悬浮字幕翻译状态</td>
    </tr>
    <tr>
      <td>切换显示模式</td>
      <td><kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>D</kbd></td>
      <td>在字幕条、滚动弹幕与关闭显示之间循环切换</td>
    </tr>
    <tr>
      <td>调整字幕条布局</td>
      <td><kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>L</kbd></td>
      <td>打开未固定字幕条的位置、宽度和高度调整</td>
    </tr>
    <tr>
      <td>字幕历史回看</td>
      <td><kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>P</kbd></td>
      <td>打开或退出可滚动的字幕历史</td>
    </tr>
    <tr>
      <td>打开 Echo 快译</td>
      <td><kbd>⌥</kbd> <kbd>Space</kbd></td>
      <td>唤出独立快译窗口，翻译输入文本、剪贴板或 <kbd>⌘</kbd><kbd>V</kbd> 粘贴的图片</td>
    </tr>
    <tr>
      <td>区域截屏快译</td>
      <td><kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>A</kbd></td>
      <td>单击窗口或框选屏幕画面（按住 <kbd>⌥</kbd> 忽略窗口吸附，<kbd>Space</kbd> 平移选区）并就地识别翻译</td>
    </tr>
    <tr>
      <td>文档与字幕翻译</td>
      <td><kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>F</kbd></td>
      <td>打开文档窗口，按 ⌘O 添加文件，⌘↩ 开始翻译，⌘S 导出</td>
    </tr>
    <tr>
      <td>翻译记录</td>
      <td><kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>H</kbd></td>
      <td>打开会话记录，查找、校订或导出字幕</td>
    </tr>
    <tr>
      <td>移动未固定的字幕条</td>
      <td>将指针悬停在字幕条上</td>
      <td>拖动左上角的 Echo 标志即可移动字幕条</td>
    </tr>
    <tr>
      <td>回看未固定的字幕条</td>
      <td>按住 <kbd>⌥</kbd> 并悬停</td>
      <td>滚动查看近期字幕</td>
    </tr>
    <tr>
      <td>操作单条弹幕</td>
      <td>指针悬停</td>
      <td>暂停当前弹幕，可固定或复制</td>
    </tr>
  </tbody>
</table>

## 开发与打包

v0.2.0 已在 Xcode 27.1 和 Swift 6.4 下完成构建与测试，最低运行系统为 macOS 26。Swift 包要求 Swift 工具链 6.2 或更高版本。首次构建时，Swift Package Manager 会下载 FluidAudio 和 ONNX Runtime 二进制依赖。

打开 `EchoLens.xcodeproj`，选择 `EchoLens` scheme 和 **My Mac**，按 **⌘R** 启动应用，按 **⌘U** 运行测试。在仓库根目录执行 `swift test` 可通过 Swift Package Manager 运行测试。也可以在命令行使用 Xcode 的共享 scheme 运行同一套测试。

```sh
xcodebuild -project EchoLens.xcodeproj -scheme EchoLens -destination 'platform=macOS' test
```

执行 `./Scripts/build_app.sh release` 可生成供本机使用的 `build/EchoLens.app`。脚本优先使用本机的 `Apple Development` 证书，找不到时使用临时签名。需要在多次构建中沿用同一张证书时，可设置 `SIGN_IDENTITY`。

<details>
<summary><b>打包签名公证的正式版</b></summary>

v0.2.0 的 DMG 已使用 Developer ID 签名并通过 Apple 公证。此版本通过 [GitHub Releases](https://github.com/Dtheme/EchoLens/releases) 分发更新。

自行发布时，先准备 `Developer ID Application` 证书，并在钥匙串中配置 `notarytool` 公证凭据。下面的示例使用 v0.2.0 的版本号和构建号，每次发布新版时请递增构建号。

```sh
SIGN_IDENTITY='Developer ID Application: Team Name (TEAMID)' \
NOTARY_KEYCHAIN_PROFILE='EchoLensNotary' \
ECHO_LENS_VERSION=0.2.0 ECHO_LENS_BUILD=5 \
./Scripts/package_release.sh
```

脚本为应用和 DMG 签名，将 DMG 提交给 Apple 公证，再装订并验证公证票据。按上例打包后，将 `build/releases/EchoLens-0.2.0-5.dmg` 上传到发行页面即可。若要在自行构建的版本中启用应用内更新检查，打包前将 `ECHO_LENS_UPDATE_MANIFEST_URL` 和 `ECHO_LENS_RELEASE_PAGE` 分别设为公开的 HTTPS 地址，再将生成的 JSON 发布到清单地址。

</details>

<details>
<summary><b>查看单个应用的音频电平</b></summary>

在「设置 → 音频」选择目标应用，再打开「设置 → 通用 → 会前检查」，即可查看目标应用和麦克风各自的电平。选择浏览器时，采集范围包括该浏览器内所有正在播放声音的标签页。

选择 Safari 时，如果无法确认共享 WebKit 音频的来源，EchoLens 会提示原因并保留所选范围。

</details>

## 许可协议

本项目基于 [MIT License](LICENSE) 开源。第三方依赖与按需加载模型的许可说明见 [Resources/FluidAudio-Licenses.txt](Resources/FluidAudio-Licenses.txt) 与 [Resources/OverlapSeparation-Licenses.txt](Resources/OverlapSeparation-Licenses.txt)。
