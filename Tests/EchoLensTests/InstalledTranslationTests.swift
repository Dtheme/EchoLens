import Foundation
import Testing
@testable import EchoLens

/// Manual acceptance on a Mac with downloaded packs. Never requests a download or a cloud provider.
struct InstalledTranslationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_LOCAL_PROBE"] == "1"))
    func translateInstalledPairs() async throws {
        let translator = AppleTranslator()
        let samples: [(SpeechLanguage, SpeechLanguage, [String])] = [
            (.english, .chinese, ["Do not restart the server.", "The discount increased from 12% to 18%.",
                                 "Please send the updated schedule by Friday.", "The next train leaves at 14:30."]),
            (.chinese, .english, ["请不要取消订单。", "我们需要在周五之前完成测试。", "电量还剩 45%。", "请将订单号 4827 发给我。"])
        ]
        for (source, target, lines) in samples {
            let status = await AppleTranslator.status(from: source, to: target)
            print("Local pair \(source.rawValue) → \(target.rawValue): \(status)")
            guard status == .installed else { continue }
            for text in lines {
                let start = ContinuousClock.now
                let output = try await translator.translate(text, from: source, to: target, context: [])
                let elapsed = start.duration(to: .now)
                #expect(!output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                let review = TranslationReview.warning(source: text, translation: output)
                print("Local sample • \(text) → \(output) • \(elapsed) • \(review ?? "—")")
            }
        }
    }
}
