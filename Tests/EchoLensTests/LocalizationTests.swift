import Foundation
import Testing
@testable import EchoLens

struct LocalizationTests {
    @Test(arguments: ["zh-Hans", "en", "ja", "ko", "fr", "de", "es"])
    func localizedResourcesAreComplete(language: String) throws {
        let base = try table("Localizable", language: "zh-Hans")
        let localized = try table("Localizable", language: language)
        #expect(localized.keys == base.keys)
        let settings = try #require(localized["设置"])
        if language != "zh-Hans" { #expect(settings != "设置") }
        #expect(localized.values.allSatisfy { !$0.isEmpty })

        let invalid = localized.keys.filter { key in
            let count = key.components(separatedBy: "%@").count - 1
            let value = localized[key, default: ""]
            if value.contains("%%") != key.contains("%%") { return true }
            let slots = value.matches(of: #/%(?:([0-9]+)\$)?@/#)
            let indices = slots.enumerated().map { index, match in
                match.1.flatMap { Int($0) } ?? index + 1
            }
            return indices.sorted() != Array(1..<(count + 1))
        }
        #expect(invalid.isEmpty)

        let permissions = try table("InfoPlist", language: language)
        for key in ["NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription",
                    "NSLocalNetworkUsageDescription", "NSScreenCaptureUsageDescription",
                    "NSDesktopFolderUsageDescription", "NSDocumentsFolderUsageDescription",
                    "NSDownloadsFolderUsageDescription"] {
            #expect(permissions[key]?.isEmpty == false)
        }
    }

    @Test func formatsUserTextAndLiteralPercentSigns() {
        let progress = L10n.tr("正在下载语音模型… %@%%", "42")
        #expect(progress.contains("42") && progress.hasSuffix("%") && !progress.contains("%%"))
        #expect(L10n.tr("启用%@", "USB 100% %@").contains("USB 100% %@"))
    }

    private func table(_ name: String, language: String) throws -> [String: String] {
        let root = try #require(L10n.bundle.resourceURL)
        let url = root.appending(path: "\(language).lproj/\(name).strings")
        let data = try Data(contentsOf: url)
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }
}
