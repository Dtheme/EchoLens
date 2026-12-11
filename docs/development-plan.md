# EchoLens 开发计划

## 采集和数据由用户控制

让用户决定实时翻译采集哪个应用、Echo快译何时读取剪贴板及调用哪个引擎，以及会话记录在本机保留多久。

### 优先验证指定 App 采集

「设置 → 音频 → 采集范围」默认选择「所有 App」，使用系统混音。也可以从运行中的 App 列表选择，或点击「选择 App…」从“应用程序”文件夹添加尚未运行的 App。指定 App 时，采集只绑定已确认属于该应用的音频进程。浏览器按整个应用采集，同一浏览器的其他发声标签页也属于这个范围。

- [x] 在菜单栏的系统音频一行显示当前采集范围，方便用户开始翻译前确认所选 App。
- [x] 验证应用程序选择器。选中尚未运行的 QuickTime Player 后显示「未运行」，可切回「所有 App」。
- [x] 实机验证 Chrome 的音频隔离。Chrome 和 Safari 同时播放时，Chrome 范围检测到音频；停掉 Chrome、只留 Safari 播放后无信号。
- [ ] 在原生会议客户端和 Safari、Chrome 中做双音源验收。关闭麦克风，分别让会议和另一应用播放不同的测试句，只应识别并翻译所选 App 的测试句。覆盖系统通知及浏览器辅助音频进程。
- [ ] 验证所选 App 退出、重新打开、切换耳机和恢复权限时的行为。找不到目标进程时应显示等待，采集范围保持原选择。开启麦克风再重复一遍，验证麦克风继续工作，恢复的系统音频回到同一会话。

本机 Safari 实测使用共享的 WebKit 音频进程。归属无法确认时，EchoLens 会显示原因并保持原范围。Safari 作为采集目标的正向验收仍待完成。

相关代码 [系统音频 Tap](../Sources/EchoLens/Audio/SystemAudioTap.swift) · [音频设置](../Sources/EchoLens/UI/Settings/AudioSettingsTab.swift) · [进程归属测试](../Tests/EchoLensTests/SystemAudioScopeTests.swift)

### 提供独立的 Echo快译引擎选择

打开 Echo快译空白窗口时可按设置自动读取剪贴板。Echo快译独立记住自己的引擎。

- [x] 在「设置 → 通用 → Echo快译」提供「Apple 本地翻译」与「自定义 AI 翻译」两项。以升级前实际使用的引擎为初始值，Echo快译和实时翻译各自保存引擎选择。
- [x] 复用已有的云端接口配置。已配置时立即切换。缺少配置时跳转到「设置 → 翻译」的接口配置，配置就绪后再生效。文本和图片文字共用 Echo快译的引擎设置。
- [x] 用自动化测试覆盖关闭剪贴板自动导入后手动粘贴、引擎持久化和迁移、文字及图片文字的引擎路由。在界面验证缺少配置时直达 Echo快译接口设置。

相关代码 [Echo快译设置](../Sources/EchoLens/UI/Settings/GeneralSettingsTab.swift) · [Echo快译窗口](../Sources/EchoLens/App/QuickTranslationController.swift) · [引擎偏好](../Sources/EchoLens/App/AppState.swift) · [Echo快译测试](../Tests/EchoLensTests/QuickTranslationModelTests.swift)

### 为会话记录增加自动保留期限

会话记录已支持手动批量清理 30 天前、90 天前或全部归档。新增保留期限后，用户可以选择是否让应用自动清理已结束的会话。

- [x] 在「设置 → 通用 → 会话记录」增加保留期限。现有用户和新用户默认永久保留，可选 7 天、30 天、90 天。启用或缩短期限前显示当前将受影响的记录数量。
- [x] 应用启动后及持续运行期间定期检查过期记录。沿用手动清理的日期规则和归档写入边界，保护录制中、待保存及读取失败的记录。清理范围限于应用内归档，JSON 与配套 Markdown 一并处理。自动清理移到废纸篓，并在部分失败时显示实际结果。
- [x] 用临时归档覆盖到期边界、旧版归档、保存失败、重启扫描、取消和配对移动失败。用独立 App 验证确认前的计数以及过期归档移到废纸篓。

相关代码 [归档读写](../Sources/EchoLens/Core/TranscriptLog.swift) · [会话记录](../Sources/EchoLens/UI/History/HistoryView.swift) · [归档测试](../Tests/EchoLensTests/TranscriptTests.swift)
