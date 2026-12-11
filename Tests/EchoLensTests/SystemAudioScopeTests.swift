import Testing
@testable import EchoLens

@Suite("系统音频采集范围")
struct SystemAudioScopeTests {
    @Test("可匹配所选 App 及其命名空间下的辅助进程")
    func matchesSelectedApplication() {
        #expect(CoreAudioUtil.matchesAudioProcess("example.notes", applicationBundleID: "example.notes"))
        #expect(CoreAudioUtil.matchesAudioProcess("example.notes.helper", applicationBundleID: "example.notes"))
    }

    @Test("无法确认进程归属时不纳入采集")
    func excludesUnknownAndUnrelatedProcesses() {
        #expect(!CoreAudioUtil.matchesAudioProcess(nil, applicationBundleID: "example.notes"))
        #expect(!CoreAudioUtil.matchesAudioProcess("example.notesplus", applicationBundleID: "example.notes"))
        #expect(!CoreAudioUtil.matchesAudioProcess("example.web.helper", applicationBundleID: "example.notes"))
    }

    @Test("Chromium 辅助进程归入同一范围，共享 WebKit 进程不归入 Safari")
    func browserHelperOwnership() {
        #expect(CoreAudioUtil.matchesAudioProcess("com.google.Chrome.helper", applicationBundleID: "com.google.Chrome"))
        #expect(CoreAudioUtil.matchesAudioProcess("com.google.chrome.helper", applicationBundleID: "com.google.Chrome"))
        #expect(CoreAudioUtil.matchesAudioProcess("company.thebrowser.browser.helper", applicationBundleID: "company.thebrowser.Browser"))
        #expect(CoreAudioUtil.matchesAudioProcess("com.microsoft.edgemac.helper", applicationBundleID: "com.microsoft.edgemac"))
        #expect(CoreAudioUtil.matchesAudioProcess("com.apple.Safari.SandboxBroker", applicationBundleID: "com.apple.Safari"))
        #expect(!CoreAudioUtil.matchesAudioProcess("com.apple.WebKit.GPU", applicationBundleID: "com.apple.Safari"))
        #expect(!CoreAudioUtil.matchesAudioProcess("com.apple.webkit.gpu", applicationBundleID: "com.apple.Safari"))
        #expect(!CoreAudioUtil.matchesAudioProcess("com.apple.WebKit.WebContent", applicationBundleID: "com.apple.Safari"))
        #expect(!CoreAudioUtil.matchesAudioProcess("com.apple.WebKit.Networking", applicationBundleID: "com.apple.Safari"))
    }

    @Test("Zoom 独立音频辅助进程归入 us.zoom.xos 范围")
    func zoomHelperOwnership() {
        #expect(CoreAudioUtil.matchesAudioProcess("us.zoom.xos", applicationBundleID: "us.zoom.xos"))
        #expect(CoreAudioUtil.matchesAudioProcess("us.zoom.CptHost", applicationBundleID: "us.zoom.xos"))
        #expect(CoreAudioUtil.matchesAudioProcess("us.zoom.airhost", applicationBundleID: "us.zoom.xos"))
        #expect(!CoreAudioUtil.matchesAudioProcess("us.zoomplus.helper", applicationBundleID: "us.zoom.xos"))
    }
}
