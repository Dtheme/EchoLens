<div align="center">

<img src="Assets/EchoAppIcon.png" width="84" height="84" alt="EchoLens" />

# EchoLens

<p>
  在 Mac 上为会议和视频显示实时双语字幕。<br />
  用本机 OCR 截图翻译，左右对照阅读 PDF、Word 文档和字幕文件。
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/tag/v0.1.0-build.3"><img src="https://img.shields.io/badge/release-v0.1.0-18181B?style=flat-square&labelColor=27272A" alt="Release v0.1.0" /></a>
  <a href="Package.swift"><img src="https://img.shields.io/badge/macOS-26%2B-18181B?style=flat-square&labelColor=27272A" alt="macOS 26+" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-18181B?style=flat-square&labelColor=27272A" alt="MIT License" /></a>
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/download/v0.1.0-build.3/EchoLens-0.1.0-3.dmg"><b>下载 v0.1.0（构建 3）</b></a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#安装与构建">安装与构建</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#功能设计">功能设计</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#译文核对与常用译法">译文核对</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#快捷键与手势">快捷键</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#开发与打包">开发与打包</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="README.md">English</a>
</p>

</div>

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/gallery-narrow-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/gallery-narrow-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/gallery-wide-dark.webp" />
    <img src="docs/assets/screenshots/gallery-wide-light.webp" width="880" alt="EchoLens 菜单栏、双语实时字幕、文字快译和截屏翻译，示例场景为预约看展" />
  </picture>
</p>

**v0.1.0 构建 3** 支持在截屏原图上显示译文、双击[文档译文](#文档与字幕翻译)就地修改，也能按功能名或组合键[查找快捷键](#快捷键与手势)。截图使用示例数据。

## 安装与构建

最低系统要求为 **macOS 26**。Release 版主程序与内嵌的 ONNX Runtime 均包含 Apple 芯片（`arm64`）和 Intel（`x86_64`）两种架构。Apple 芯片已实机验证。在兼容 Tahoe 的 Intel Mac 上，实时转写取决于 Apple 为该设备和语言提供的语音模型，Intel 实机端到端测试尚待完成。[兼容的 Mac 机型](https://support.apple.com/zh-cn/122867) · [Apple 语音识别说明](https://developer.apple.com/documentation/speech/speechtranscriber)

### 安装正式版

下载 [EchoLens v0.1.0（构建 3）](https://github.com/Dtheme/EchoLens/releases/download/v0.1.0-build.3/EchoLens-0.1.0-3.dmg)，打开 DMG，将 EchoLens 拖入「应用程序」。该版本已使用 Developer ID 签名并通过 Apple 公证。首次使用时，按需授予麦克风、系统音频录制或屏幕录制权限。

### 从源码构建

[下载构建 3 的源码](https://github.com/Dtheme/EchoLens/archive/refs/tags/v0.1.0-build.3.zip)可获得与正式安装包对应的版本。

安装 Xcode 后，在终端运行以下命令，构建并打开当前主分支版本。

```sh
git clone --branch main https://github.com/Dtheme/EchoLens.git
cd EchoLens
./Scripts/build_app.sh release
open build/EchoLens.app
```

开发调试时，可在仓库目录下改用 `./Scripts/run.sh debug`。它会构建调试版并重启 EchoLens。两种构建共用 `build/EchoLens.app`。

## 功能设计

- **会议与视频**　同时转写麦克风和系统音频，也可以只采集某个应用的声音。无需虚拟声卡。使用扬声器时，EchoGuard 可减少麦克风重复收录的声音。
- **双向翻译**　选择中、英、日、韩、法、德、西等语言组合，或手动指定识别语言。设备端模型可区分发言者，尝试分离两人同时说话的片段。
- **悬浮字幕**　跨桌面和全屏应用显示字幕条或滚动弹幕。可调整位置、大小、文字颜色与背景透明度。固定后点击可穿透字幕条，无字幕时自动隐藏。
- **本地与云端**　装好语音和翻译语言包后，默认引擎可离线使用，无需密钥。可选云端音频同传或流式文本翻译，支持近期上下文和自定义术语表。密钥保存在系统钥匙串中。
- **快译与截屏**　输入文字、粘贴图片，或在任一显示器上选择窗口和区域。截屏后可以复制译文，或将译文排回原处，复制同尺寸的译图。文字识别与图片合成都在本机完成，快译单独记忆所选引擎。
- **文档与字幕**　批量翻译 PDF、DOCX、DOC、RTF、Markdown 和 TXT，扫描版 PDF 可自动识别文字。支持导出为 PDF、Word、Markdown 或纯文本。翻译 SRT、VTT、ASS 和 SSA 字幕时保留时间轴。

## 文档与字幕翻译

按 **⌃⇧F** 打开文档窗口，拖入文件后按 **⌘↩** 开始翻译。单个文件会直接展开阅读，多文件可从左侧队列切换。翻译期间可以继续拖入文件，新增文件留到下一轮处理。中途停止后，保留文件和翻译设置即可继续补译。

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/document-compact-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/document-compact-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/document-detail-dark.webp" />
    <img src="docs/assets/screenshots/document-detail-light.webp" width="880" alt="EchoLens 双语文档阅读器，英文原文与中文译文按段落对齐，底部可预览和跳转到其他章节" />
  </picture>
</p>

- **对照阅读**　宽窗左右并排，窄窗自动改为上下对照。只读译文时，按住 **⌥** 并将指针移到段落上可临时查看原文。点段号可以固定对照。
- **查找与校订**　点文件名打开章节、页码或字幕时间目录，点工具栏的访达图标可定位原文件。按 **⌘F** 同时查找原文和译文。点「核对译文」检查数字差异、缺译或字幕标记。双击译文的任意位置即可就地修改，移开焦点或按 **⌘↩** 确认，按 **Esc** 取消本次修改。右键可还原机器译文。
- **导出**　按 **⌘S** 选择当前文件或全部可导出文件，再选择输出格式和单语或双语排版。阅读视图不会改变导出顺序。PDF 会重新排版，未翻译的段落保留原文。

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
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/quick-saved-dark.png" />
    <img src="docs/assets/screenshots/quick-saved-light.png" width="620" alt="快译从本机常用译法直接取回“推送更改”" />
  </picture>
</p>

**保存常用译法。** 在 Echo 快译中点译文旁的书签，或在截屏结果卡左下角菜单中选「保存为常用译法」，就能将原文和译文保存在这台 Mac。到「设置 → 通用 → 常用译法」可搜索、修改、删除或停用复用。最多保存 200 条，每条原文和译文各限 1,000 字。关闭窗口或清空草稿不会删除已保存的条目。

下次遇到相同原文和语言方向时，快译与截屏翻译直接显示本机译法，跳过翻译请求。匹配会去除首尾空白，保留大小写和标点差异。想看看引擎的新译文，可在快译按 **⌘↩**。使用云端引擎时，这个操作会把原文发给所选服务。

**核对关键数据。** 如果原文写着 18%，译文变成了 80%，结果下方会标出[数字差异](docs/assets/screenshots/quick-review-light.png)。数字、金额、百分比、链接、邮箱和变量均在本机检查。系统只提示，不会替你修改译文。日期格式、单位换算等情况仍需人工判断。

- 快译会先从语言判断样本中排除网址、邮箱和代码片段，原文仍完整保留。纯数字、链接等缺少语言线索的内容可手动指定语言。
- 云端快译和截屏翻译可逐步显示结果，完成后可按回车复制。文档翻译遇到局部响应损坏时会保留可信片段，优先补译受影响的段落。
- Apple 本地文档翻译会复用同一文档内的重复原文。缓存仅用于当前任务，最多 4,096 条。同时解析最多 2 个文件，DOCX 总解压量上限为 256 MiB。

详见[翻译质量验证与性能对照](docs/optimization-report.zh-CN.md)。

## 处理管线

<div align="center">
  <img src="docs/assets/architecture.zh-CN.svg" width="880" alt="EchoLens 处理管线" />
</div>

<p>
  麦克风与系统音频各自维护独立的采集和计时链路；当其中一路发生设备切换、目标应用重启或短暂静音时，另一路识别与翻译继续运行，并在会话日志中记录中断与恢复状态。
</p>

## 会话日志与全文检索

实时会话在运行期间以追加式 `.jsonl` 预写日志落盘，确保异常退出后可确定性回放恢复，并在会话结束时归档为本地 `.json` 与 `.md` 文件。归档目录内置零外部依赖的 SQLite FTS5 全文检索索引（结合 `trigram` 与中日韩 `unicode61` 双分词器），支持跨历史会话检索并返回高亮上下文摘要。

在菜单栏打开「翻译记录」，选中已保存的会话，再点字幕原文即可就地编辑。未改动时，点击附近空白可退出编辑。有未保存的草稿时，点击空白会保留草稿。点击「重译并保存」会在翻译成功后同时更新原文和译文。若只保存原文，仍对应旧原文的译文会标为「译文待重译」。

记录默认显示最新原文。原文有修订的条目会显示「修改记录」，点开即可查看差异。删除的文字带删除线，替换内容紧接在后面。

单条字幕支持加星和添加备注。右键字幕可选择「编辑译文」，也可在会话中修改发言者名称与标题。归档支持导出为 `.md`、`.txt`、`.srt` 或 `.vtt`，可单场导出或将多场会话打包为 `.zip`。记录默认永久保留，也可设置为 7 天、30 天或 90 天后自动移入废纸篓。

## 快捷键与手势

在「设置 → 快捷键」中可按功能名称或组合键搜索。点击右侧键位即可修改全局快捷键。窗口内的固定按键按功能分组列出。全局快捷键通过 Carbon 注册，无需辅助功能或输入监听权限。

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
      <td>悬浮层临时交互</td>
      <td>按住 <kbd>⌥ Option</kbd> 并悬停</td>
      <td>滚轮回看历史字幕、暂停或固定单条弹幕，或一键复制文本</td>
    </tr>
  </tbody>
</table>

**Echo 快译**  在窗口任意位置拖动即可移动它，下次打开会恢复到上次的位置。单击原文可编辑，双击选词或按住 **⇧** 拖动选字。按 **回车** 立即翻译。译文完成后，回车会复制译文并关闭窗口。按 **⇧⌘C** 可只复制译文，**⇧↩** 换行。**⌘V** 粘贴文字或图片，**Delete** 移除图片，**⌘Z** 撤销。若启用自动读取剪贴板并选用云端引擎，打开空白快译窗口时，未命中常用译法的剪贴板文字或图片中识别出的文字会发送给所选服务。

**截屏翻译**  单击选择窗口，拖动框选区域。按住 **Option** 暂停窗口吸附，框选时按住 **空格** 移动选区，按 **Esc** 取消。

- **录屏权限**　点「打开系统设置」，将浮窗里的 EchoLens 拖到「录屏与系统录音」列表，也可以点列表下方的「＋」添加。已有 EchoLens 时，打开旁边的开关即可。确认授权后，点「开始截屏」。
- **复制**　默认选中下方译文，文字完成就能按 **↩** 复制并关闭。按 **↑** 选择上方译图，就绪后按 **↩** 复制原尺寸 PNG。**↓** 回到译文。**⌘C** 优先复制选中的文字，否则复制当前行并保留卡片。**⇧⌘C** 直接复制译文并保留卡片。
- **对照**　双击译图或在结果区按 **空格** 放大，按住 **⌥** 看原图，按 **Esc** 返回。译图会尽量保留嵌套截图里的图标、字号和背景，长译文会利用周围留白换行。识别不稳、空间不足或背景复杂的区域会保留原文。卡片左下角会显示保留数量。即使整张图都无法安全排版，仍可复制译文。
- **校订**　点顶部原图或按 **⌘E** 即可编辑识别文字。停顿后自动重译，按 **⌘↩** 可立即重译。也可直接点击下方译文修改，**⌘↩** 应用到本次结果并重新排图，**Esc** 撤销本次修改。左下角菜单可重新框选或复制原文。

## 开发与打包

主分支已在 Xcode 27.1 和 Swift 6.4 下完成构建与测试，最低运行系统为 macOS 26。Swift 包要求 Swift 工具链 6.2 或更高版本。首次构建时，Swift Package Manager 会下载 FluidAudio 和 ONNX Runtime 二进制依赖。

打开 `EchoLens.xcodeproj`，选择 `EchoLens` scheme 和 **My Mac**，按 **⌘R** 启动应用，按 **⌘U** 运行测试。在仓库根目录执行 `swift test` 可通过 Swift Package Manager 运行测试。也可以在命令行使用 Xcode 的共享 scheme 运行同一套测试。

```sh
xcodebuild -project EchoLens.xcodeproj -scheme EchoLens -destination 'platform=macOS' test
```

可选验证使用固定样句和已安装的本地语言包。若输出为 `downloadable`，说明未安装该方向的语言包，样句会跳过。

```sh
# 仅使用已安装的 Apple 翻译语言包
ECHOLENS_LOCAL_PROBE=1 swift test --no-parallel --filter InstalledTranslationTests

# 本地性能基准
ECHOLENS_BENCHMARK=1 swift test -c release --no-parallel --filter Benchmark
```

执行 `./Scripts/build_app.sh release` 可生成供本机使用的 `build/EchoLens.app`。脚本优先使用本机的 `Apple Development` 证书，找不到时使用临时签名。需要在多次构建中沿用同一张证书时，可设置 `SIGN_IDENTITY`。

<details>
<summary><b>打包签名公证的正式版</b></summary>

v0.1.0 的 DMG 已使用 Developer ID 签名并通过 Apple 公证。此版本通过 [GitHub Releases](https://github.com/Dtheme/EchoLens/releases) 分发更新。

自行发布时，先准备 `Developer ID Application` 证书，并在钥匙串中配置 `notarytool` 公证凭据。下面的示例使用 v0.1.0 的版本号和构建号，每次发布新版时请递增构建号。

```sh
SIGN_IDENTITY='Developer ID Application: Team Name (TEAMID)' \
NOTARY_KEYCHAIN_PROFILE='EchoLensNotary' \
ECHO_LENS_VERSION=0.1.0 ECHO_LENS_BUILD=3 \
./Scripts/package_release.sh
```

脚本为应用和 DMG 签名，将 DMG 提交给 Apple 公证，再装订并验证公证票据。按上例打包后，将 `build/releases/EchoLens-0.1.0-3.dmg` 上传到发行页面即可。若要在自行构建的版本中启用应用内更新检查，打包前将 `ECHO_LENS_UPDATE_MANIFEST_URL` 和 `ECHO_LENS_RELEASE_PAGE` 分别设为公开的 HTTPS 地址，再将生成的 JSON 发布到清单地址。

</details>

<details>
<summary><b>验证单应用音频采集</b></summary>

在「设置 → 音频」选择目标应用，再打开「设置 → 通用 → 会前检查」，即可查看目标应用和麦克风各自的电平。选择浏览器时，采集范围包括该浏览器内所有正在播放声音的标签页。

实机验证时，选中 Chrome 并让 Chrome 与 Safari 同时播放，系统音频电平有响应。暂停 Chrome、只留 Safari 播放后，电平回到静音。选中 Safari 时，如果共享 WebKit 音频的归属无法确认，EchoLens 会提示原因并保留所选范围。Safari 和原生会议客户端尚待验证的场景见[音频验收清单](docs/development-plan.md)。

</details>

## 许可协议

本项目基于 [MIT License](LICENSE) 开源。第三方依赖与按需加载模型的许可说明见 [Resources/FluidAudio-Licenses.txt](Resources/FluidAudio-Licenses.txt) 与 [Resources/OverlapSeparation-Licenses.txt](Resources/OverlapSeparation-Licenses.txt)。
