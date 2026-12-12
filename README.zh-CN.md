<div align="center">

<img src="Assets/EchoAppIcon.png" width="84" height="84" alt="EchoLens" />

# EchoLens

<p>
  macOS 菜单栏实时双路字幕、屏幕选区识图与多格式文档翻译应用。<br />
  支持单应用音频进程隔离、多语种自动互译、点击穿透悬浮字幕与本地离线运行。
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/tag/v0.1.0"><img src="https://img.shields.io/badge/release-v0.1.0-18181B?style=flat-square&labelColor=27272A" alt="Release v0.1.0" /></a>
  <a href="Package.swift"><img src="https://img.shields.io/badge/macOS-26%2B-18181B?style=flat-square&labelColor=27272A" alt="macOS 26+" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-18181B?style=flat-square&labelColor=27272A" alt="MIT License" /></a>
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/download/v0.1.0/EchoLens-0.1.0-1.dmg"><b>下载 macOS 版</b></a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#安装与构建">安装与构建</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#功能设计">功能设计</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#快捷键与手势">快捷键</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#开发与打包">开发与打包</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="README.md">English</a>
</p>

</div>

## 界面预览

<p align="center">
  <picture>
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/live-captions-compact.webp" />
    <img src="docs/assets/screenshots/live-captions.webp" width="840" alt="麦克风和系统音频的实时双语字幕" />
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/gallery-narrow-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/gallery-narrow-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/gallery-wide-dark.webp" />
    <img src="docs/assets/screenshots/gallery-wide-light.webp" width="840" alt="EchoLens 的双语会话记录、《富兰克林自传》节选的中英译文、菜单栏、选区识图和快译。" />
  </picture>
</p>

## 安装与构建

最低系统要求为 **macOS 26**。Release 版主程序与内嵌的 ONNX Runtime 均包含 Apple 芯片（`arm64`）和 Intel（`x86_64`）两种架构。Apple 芯片已实机验证。在兼容 Tahoe 的 Intel Mac 上，实时转写取决于 Apple 为该设备和语言提供的语音模型，Intel 实机端到端测试尚待完成。[兼容的 Mac 机型](https://support.apple.com/zh-cn/122867) · [Apple 语音识别说明](https://developer.apple.com/documentation/speech/speechtranscriber)

<table width="100%">
  <tr>
    <td width="50%" valign="top">
      <h3>安装正式版</h3>
      <p>
        下载 <a href="https://github.com/Dtheme/EchoLens/releases/download/v0.1.0/EchoLens-0.1.0-1.dmg">EchoLens 0.1.0 安装包</a>，打开 DMG 后将 EchoLens 拖入「应用程序」。正式版已使用 Developer ID 签名，并通过 Apple 公证。
      </p>
      <p>
        从「应用程序」打开 EchoLens，按菜单栏提示授予麦克风和系统音频录制权限。
      </p>
    </td>
    <td width="50%" valign="top">
      <h3>通过 Git 构建</h3>
      <p>
        检出 <code>v0.1.0</code> 标签后，即可用仓库内的脚本编译并启动应用。
      </p>
      <pre><code>git clone --branch v0.1.0 https://github.com/Dtheme/EchoLens.git
cd EchoLens
./Scripts/run.sh debug
./Scripts/build_app.sh release</code></pre>
    </td>
  </tr>
</table>

## 功能设计

<table width="100%">
  <tr>
    <td width="50%" valign="top">
      <h3>单应用音频采集与防回声</h3>
      <p>
        基于 Core Audio Process Tap (<code>CATapDescription</code>) 直接在系统层采集音频，无需安装虚拟声卡或配置多输出聚合设备。采集范围支持全局系统混音，也可锁定单个目标应用进程，避免其他软件的播放声与系统通知进入字幕。扬声器外放时，EchoGuard 以过去 500 ms 系统音频包络动态估计回声增益，通过 15 ms 线性渐变消音并在本地开口说话（双讲）时正常放行。
      </p>
    </td>
    <td width="50%" valign="top">
      <h3>多语种双语仲裁与重叠分离</h3>
      <p>
        实时通道支持中文、英语、日语、韩语、法语、德语、西班牙语等双语组合的自动语言识别与双向互译，也可指定系统语音目录中的任意 BCP-47 语言。设备端声纹聚类实时区分不同发言者，本地 ONNX 语音分离模型则对双人同时交叠发言的片段做独立转写与补译。
      </p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>穿透悬浮字幕与多轨弹幕</h3>
      <p>
        字幕条和多轨弹幕均可跨桌面与全屏应用显示。字幕条可直接拖动，点图钉后固定位置并点击穿透。固定后的字幕条在没有字幕时会隐藏，收到新字幕后自动显示。布局调整提供单独的高度手柄和同时调整宽高的角部手柄。外观可设为完全透明背景，也可自定义字幕文字颜色。
      </p>
    </td>
    <td width="50%" valign="top">
      <h3>本地离线与流式翻译接口</h3>
      <p>
        默认采用 macOS 设备端语音识别与翻译。安装好所需的语音和翻译语言包后即可离线使用，无需配置密钥。也可选择实时音频同传或云端文本翻译。云端文本翻译支持草稿预览、近期发言上下文和自定义术语表，接口密钥存于系统钥匙串。
      </p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>区域截屏识图与桌面快译</h3>
      <p>
        多显示器区域截屏基于 <code>ScreenCaptureKit</code> 实现，支持鼠标悬停单击吸附任意窗口或自由拖拽框选（不污染系统剪贴板），通过版面感知的 Vision 高精度 OCR 重建段落，并在选区旁就地锚定流式译文卡片与原文校订抽屉。独立的「Echo 快译」窗口支持手动输入、可选剪贴板导入与粘贴图片翻译，并单独记忆所用引擎。
      </p>
    </td>
    <td width="50%" valign="top">
      <h3>多格式排版文档与字幕批处理</h3>
      <p>
        文档翻译支持 <code>.pdf</code>（数字版式提取加扫描页自动 Vision OCR 回退）、<code>.docx</code>（保留原排版的 OOXML 解析器）、<code>.doc</code>、<code>.rtf</code>、保留语法树结构的 <code>.md</code> 以及 <code>.txt</code>，并可跨格式导出为排版 PDF、Word、Markdown 或纯文本。字幕批量翻译支持 <code>.srt</code>、<code>.vtt</code> 与 <code>.ass</code>/<code>.ssa</code>，保留时间轴，并可核对字幕标签。
      </p>
    </td>
  </tr>
</table>

## 译文核对与常用译法

以下功能随主分支源码提供，可按上面的 Git 构建步骤体验。下载链接仍指向已发布的 v0.1.0。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/quick-saved-dark.png" />
    <img src="docs/assets/screenshots/quick-saved-light.png" width="620" alt="快译从本机常用译法直接取回“推送更改”" />
  </picture>
</p>

**保存常用译法。** 在 Echo 快译或截屏翻译中点译文旁的书签，就能将原文和译文保存在这台 Mac。到「设置 → 通用 → 常用译法」可搜索、修改、删除或停用复用。最多保存 200 条，每条原文和译文各限 1,000 字。关闭窗口或清空草稿不会删除已保存的条目。

下次遇到相同原文和语言方向时，快译与截屏翻译直接显示本机译法，跳过翻译请求。匹配会去除首尾空白，保留大小写和标点差异。想看看引擎的新译文，可在快译按 **⌘↩**。使用云端引擎时，这个操作会把原文发给所选服务。

**核对关键数据。** 如果原文写着 18%，译文变成了 80%，结果下方会标出差异。数字、金额、百分比、链接、邮箱和变量均在本机检查。系统只提示，不会替你修改译文。日期格式、单位换算等情况仍需人工判断。

**校订文档和字幕。** 在译文上方点「核对译文」，集中查看上述差异、缺译和字幕格式标记问题。点一条记录即可校订，完成后会重新检查这一条。点「全部段落」返回全文。核对筛选不改变导出范围。

- 快译会先从语言判断样本中排除网址、邮箱和代码片段，原文仍完整保留。纯数字、链接等缺少语言线索的内容可手动指定语言。
- 云端快译和截屏翻译可逐步显示结果，完成后才启用复制译文。文档翻译遇到局部响应损坏时会保留可信片段，优先补译受影响的段落。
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

全局快捷键通过 Carbon 接口注册，无需向系统申请辅助功能（Accessibility）或输入监听权限，所有键位均可在设置中自定义。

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
      <td>打开文件队列，按 ⌘O 批量添加文件，按 ⌘↩ 开始翻译</td>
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

**Echo 快译**  按 **回车** 立即翻译。译文完成后，回车会复制译文并关闭窗口。按 **⇧⌘C** 可只复制译文，**⇧↩** 换行，**⌘Z** 撤销清空。若启用自动读取剪贴板并选用云端引擎，打开空白快译窗口时，未命中常用译法的剪贴板文字或图片中识别出的文字会发送给所选服务。

**截屏翻译**  单击选择窗口，拖动框选区域。按住 **Option** 暂停窗口吸附，框选时按住 **空格** 移动选区，按 **Esc** 取消。

## 开发与打包

EchoLens 0.1.0（构建号 1）使用 Xcode 27.1 和 macOS 27 SDK 构建，最低运行系统为 macOS 26。Swift 包要求 Swift 工具链 6.2 或更高版本。首次构建时，Swift Package Manager 会下载 FluidAudio 和 ONNX Runtime 二进制依赖。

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
ECHO_LENS_VERSION=0.1.0 ECHO_LENS_BUILD=1 \
./Scripts/package_release.sh
```

脚本为应用和 DMG 签名，将 DMG 提交给 Apple 公证，再装订并验证公证票据。按上例打包后，将 `build/releases/EchoLens-0.1.0-1.dmg` 上传到发行页面即可。若要在自行构建的版本中启用应用内更新检查，打包前将 `ECHO_LENS_UPDATE_MANIFEST_URL` 和 `ECHO_LENS_RELEASE_PAGE` 分别设为公开的 HTTPS 地址，再将生成的 JSON 发布到清单地址。

</details>

<details>
<summary><b>验证单应用音频采集</b></summary>

在「设置 → 音频」选择目标应用，再打开「设置 → 通用 → 会前检查」，即可查看目标应用和麦克风各自的电平。选择浏览器时，采集范围包括该浏览器内所有正在播放声音的标签页。

实机验证时，选中 Chrome 并让 Chrome 与 Safari 同时播放，系统音频电平有响应。暂停 Chrome、只留 Safari 播放后，电平回到静音。选中 Safari 时，如果共享 WebKit 音频的归属无法确认，EchoLens 会提示原因并保留所选范围。Safari 和原生会议客户端尚待验证的场景见[音频验收清单](docs/development-plan.md)。

</details>

## 许可协议

本项目基于 [MIT License](LICENSE) 开源。第三方依赖与按需加载模型的许可说明见 [Resources/FluidAudio-Licenses.txt](Resources/FluidAudio-Licenses.txt) 与 [Resources/OverlapSeparation-Licenses.txt](Resources/OverlapSeparation-Licenses.txt)。
