import Foundation

/// Reserve the localized suffix, collision number and extension before cutting whole characters.
nonisolated func exportFilename(stem: String, suffix: String) -> String {
    var available = 255 - suffix.utf8.count
    guard stem.utf8.count > available else { return stem + suffix }
    var end = stem.startIndex
    while end < stem.endIndex {
        let next = stem.index(after: end)
        available -= stem[end..<next].utf8.count
        guard available >= 0 else { break }
        end = next
    }
    return (end == stem.startIndex ? "EchoLens" : String(stem[..<end])) + suffix
}
