import CoreGraphics
import Foundation

struct QuickTranslationWindowPosition: Codable, Equatable, Sendable {
    private static let defaultsKey = "quickTranslationWindowPosition"

    let displayID: UInt32
    private let leftInset: CGFloat
    private let topInset: CGFloat

    init?(windowFrame: CGRect, visibleFrame: CGRect, displayID: UInt32) {
        let leftInset = windowFrame.minX - visibleFrame.minX
        let topInset = visibleFrame.maxY - windowFrame.maxY
        guard !windowFrame.isEmpty, !visibleFrame.isEmpty, leftInset.isFinite, topInset.isFinite else { return nil }

        self.displayID = displayID
        self.leftInset = leftInset
        self.topInset = topInset
    }

    func origin(visibleFrame: CGRect, windowSize: CGSize) -> CGPoint {
        let x = visibleFrame.minX + leftInset
        let y = visibleFrame.maxY - topInset - windowSize.height
        let right = max(visibleFrame.minX, visibleFrame.maxX - windowSize.width)
        let top = max(visibleFrame.minY, visibleFrame.maxY - windowSize.height)

        return CGPoint(x: min(max(visibleFrame.minX, x), right),
                       y: min(max(visibleFrame.minY, y), top))
    }

    static func load(from defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
