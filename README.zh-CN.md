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
    <img src="docs/assets/screenshots/live-captions.webp" width="750" alt="麦克风和系统音频的实时双语字幕" />
  </picture>
</p>

<p align="center">
  <img src="docs/assets/screenshots/menu-bar.webp" width="252" alt="双路音频均已开启的 EchoLens 菜单栏" />
  &ensp;
  <picture>
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/session-detail-compact.webp" />
    <img src="docs/assets/screenshots/session-history.webp" width="546" alt="显示双语原文和译文的会话记录" />
  </picture>
</p>

<p>
  <picture>
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/document-translation-compact.webp" />
    <img align="left" src="docs/assets/screenshots/document-translation.webp" width="520" alt="文档翻译中的富兰克林《自传》第九章节选，显示英文原文和中文译文" />
  </picture>
</p>

<p align="right">
  <img src="docs/assets/screenshots/region-translation.webp" width="284" alt="选区识图卡片中的英文原文和中文译文" />
</p>

<p align="right">
  <img src="docs/assets/screenshots/quick-translate.webp" width="284" alt="快译窗口中的英文原句和中文译文" />
</p>

<p align="right">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/brand-dark.webp" />
    <img src="docs/assets/screenshots/brand-light.webp" width="132" alt="EchoLens" />
  </picture>
</p>

<br clear="all" />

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
        默认采用 macOS 设备端语音识别与系统本地翻译，无需联网或配置密钥，数据全部留在本机。需要接入外部服务时，可配置双向实时音频流同传接口或标准流式文本翻译接口，支持快速草稿预览、10 句发言人上下文窗口与自定义术语表，接口密钥仅存储于系统钥匙串。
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
        文档翻译支持 <code>.pdf</code>（数字版式提取加扫描页自动 Vision OCR 回退）、<code>.docx</code>（保留原排版的 OOXML 解析器）、<code>.doc</code>、<code>.rtf</code>、保留语法树结构的 <code>.md</code> 以及 <code>.txt</code>，并可跨格式导出为排版 PDF、Word、Markdown 或纯文本。字幕批量翻译支持 <code>.srt</code>、<code>.vtt</code> 与 <code>.ass</code>/<code>.ssa</code>，完整保留时间轴与特效标签。
      </p>
    </td>
  </tr>
</table>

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
      <td><kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>S</kbd></td>
      <td>单击窗口或框选屏幕画面（按住 <kbd>⌥</kbd> 忽略窗口吸附，<kbd>Space</kbd> 平移选区）并就地识别翻译</td>
    </tr>
    <tr>
      <td>悬浮层临时交互</td>
      <td>按住 <kbd>⌥ Option</kbd> 并悬停</td>
      <td>滚轮回看历史字幕、暂停或固定单条弹幕，或一键复制文本</td>
    </tr>
  </tbody>
</table>

## 开发与打包

源码构建需要 Xcode，内含 macOS 26 或更高版本的 SDK，以及 Swift 6.2 或更高版本。

打开 `EchoLens.xcodeproj`，选择 `EchoLens` scheme 和 `My Mac`，按 <kbd>⌘</kbd><kbd>R</kbd> 启动 Debug 版，按 <kbd>⌘</kbd><kbd>U</kbd> 运行单元测试。Xcode 工程目标与 `Package.swift`（支持 `swift test`）共用 `Sources/EchoLens` 源码和 `Tests/EchoLensTests` 测试目录。

```sh
xcodebuild -project EchoLens.xcodeproj -scheme EchoLens -destination 'platform=macOS' test
```

`Scripts/build_app.sh` 默认优先选用本机的 `Apple Development` 证书签名，也可通过 `SIGN_IDENTITY` 指定证书身份，减少重新构建后重复触发麦克风、系统音频与屏幕录制授权提示。

<details>
<summary><b>公证与发行 DMG 打包</b></summary>

<br />

`Scripts/package_release.sh` 使用 `Developer ID Application` 证书启用 Hardened Runtime 签名，生成 DMG、提交 Apple `notarytool` 公证并装订票据，同时按需生成供版本检查使用的 JSON 清单：

```sh
SIGN_IDENTITY='Developer ID Application: Team Name (TEAMID)' \
NOTARY_KEYCHAIN_PROFILE='EchoLensNotary' \
ECHO_LENS_VERSION=0.1.0 ECHO_LENS_BUILD=1 \
./Scripts/package_release.sh
```

运行前需在钥匙串中配置 `notarytool` 使用的公证资料。构建产物输出至 `build/releases/`。如需启用更新检查，请同时设置 `ECHO_LENS_UPDATE_MANIFEST_URL` 与 `ECHO_LENS_RELEASE_PAGE` 两个公开 HTTPS 地址，并将生成的 JSON 发布至清单地址。

</details>

<details>
<summary><b>功能验收与 v1.0 计划</b></summary>

<br />

- **会前检查**：在通用设置打开「会前检查」，可分别检验麦克风电平、所选应用收音电平及固定样例试译；音频检查仅读取电平，诊断报告支持预览、脱敏与导出。
- **单应用隔离与断流恢复**：同时在两个独立进程播放音频时，确认指定应用模式下仅输出目标应用的字幕；断开并恢复其中一路音频输入，确认另一路不中断且会话记录保留恢复信息。
- **v1.0 待办事项**：持续完善 Safari 共享 WebKit 音频进程的归属验证与多客户端长时稳定性验收，详见 [docs/development-plan.md](docs/development-plan.md)。

</details>

## 许可协议

本项目基于 [MIT License](LICENSE) 开源。第三方依赖与按需加载模型的许可说明见 [Resources/FluidAudio-Licenses.txt](Resources/FluidAudio-Licenses.txt) 与 [Resources/OverlapSeparation-Licenses.txt](Resources/OverlapSeparation-Licenses.txt)。
