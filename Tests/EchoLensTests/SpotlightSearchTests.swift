import Foundation
import Testing
@testable import EchoLens

struct SpotlightSearchTests {
    @Test @MainActor func protectedFoldersAreOptInAndPersistIndependently() throws {
        let suite = "EchoLens.Folders.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        #expect(state.searchFolders.isEmpty)
        #expect(state.excludedSearchFolders.count == 3)
        state.searchFolders.insert(.desktop)
        state.searchFolders.insert(.downloads)
        let restored = AppState(defaults: defaults)
        #expect(restored.searchFolders == [.desktop, .downloads])
        #expect(restored.excludedSearchFolders == [.documentsDirectory])
        restored.searchFolders.remove(.desktop)
        #expect(AppState(defaults: defaults).searchFolders == [.downloads])
    }

    @Test @MainActor func fullDiskSettingsSelectAllOnceAndRespectLaterExclusions() throws {
        let suite = "EchoLens.FullDisk.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.searchFolders = [.downloads]
        #expect(!state.chooseFullDiskAccess(openSettings: { false }))
        #expect(state.searchFolders == [.downloads])
        #expect(state.chooseFullDiskAccess(openSettings: { true }))
        #expect(state.searchFolders == Set(SearchFolder.allCases))
        #expect(state.excludedSearchFolders.isEmpty)
        let restored = AppState(defaults: defaults)
        #expect(restored.searchFolders == Set(SearchFolder.allCases))
        restored.searchFolders.remove(.documents)
        #expect(AppState(defaults: defaults).excludedSearchFolders == [.documentsDirectory])
    }

    @Test func fileActionsRequireReadableLocalDocumentsInsideTheSearchRoot() throws {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: temporary) }
        let home = temporary.appending(path: "home")

        func write(_ path: String) throws -> URL {
            let url = temporary.appending(path: path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            return url
        }

        func allowed(_ url: URL) -> Bool {
            QuickLocalItem.isAllowed(url, application: false, roots: [home])
        }

        for path in ["home/文稿/季度预算.pdf", "home/Downloads/Subtitles.SRT", "home/Notes/README.md",
                     "home/Reports/table.xlsx", "home/Pictures/example.png"] {
            let url = try write(path)
            #expect(allowed(url))
            #expect(!QuickLocalItem.isAllowed(url, application: true, roots: [home]))
            #expect(!QuickLocalItem.isAllowed(url, application: false, roots: []))
        }

        for path in ["home-backup/foreign.txt", "home/Library/Notes.txt", "home/Caches/report.pdf",
                     "home/.hidden/private.txt", "home/Notes/.private.txt", "home/Notes.app/Contents/notes.txt",
                     "home/Tools.framework/README.md", "home/script.command", "home/launch.sh", "home/file.scpt"] {
            let url = try write(path)
            #expect(!allowed(url))
        }
        let excluded = [home.appending(path: "Desktop"), home.appending(path: "Documents")]
        let nested = try write("home/Desktop/Folder/notes.txt")
        let similar = try write("home/DesktopArchive/notes.txt")
        #expect(allowed(nested))
        #expect(!QuickLocalItem.isAllowed(nested, application: false, roots: [home], excluding: excluded))
        #expect(QuickLocalItem.isAllowed(similar, application: false, roots: [home], excluding: excluded))
        let hidden = try write("home/Hidden Folder/public.txt")
        var folder = hidden.deletingLastPathComponent()
        var values = URLResourceValues()
        values.isHidden = true
        try folder.setResourceValues(values)
        #expect(!allowed(hidden))
        let lower = try write("home/caches/public.txt")
        #expect(!allowed(lower))
        let appFile = try write("home/Notes.APP/Resources/note.txt")
        #expect(!allowed(appFile))
        let removed = try write("home/removed.md")
        #expect(allowed(removed))
        try manager.removeItem(at: removed)
        #expect(!allowed(removed))

        let executable = try write("home/executable.txt")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        #expect(!allowed(executable))
        let directory = home.appending(path: "folder.pdf")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(!allowed(directory))
        let link = home.appending(path: "link.txt")
        let target = try write("other/target.txt")
        try manager.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(!allowed(link))
        let remote = try #require(URL(string: "https://example.org/notes.pdf"))
        #expect(!allowed(remote))
    }

    @Test @MainActor func cancellingOrReplacingAQueryDiscardsThePreviousCallback() async {
        let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let search = SpotlightSearch(.files, roots: [missing])
        var previousCount = 0
        search.search("first") { _, _, _ in previousCount += 1 }
        search.cancelQuery()
        await withCheckedContinuation { continuation in
            search.search("second") { items, loading, failed in
                #expect(items.isEmpty)
                #expect(!failed)
                if !loading { continuation.resume() }
            }
        }
        #expect(previousCount == 1)
        search.stop()
        search.search("   ") { items, loading, failed in
            #expect(items.isEmpty)
            #expect(!loading)
            #expect(!failed)
        }
    }

    @Test @MainActor func indexedProjectAndSystemApplicationWhenEnabled() async {
        guard ProcessInfo.processInfo.environment["ECHOLENS_SPOTLIGHT_PROBE"] == "1" else { return }
        let project = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = SpotlightSearch(.files, roots: [project])
        let apps = SpotlightSearch(.applications, roots: [URL(filePath: "/System/Applications")])
        defer { files.stop(); apps.stop() }

        func results(_ term: String, excluding folders: [URL] = [], applications: Bool = false) async -> [QuickLocalItem] {
            await withCheckedContinuation { continuation in
                let search = applications ? apps : files
                search.search(term, excluding: folders) { items, loading, failed in
                    if !loading {
                        #expect(!failed)
                        continuation.resume(returning: items)
                    }
                }
            }
        }

        let readme = await results("readme")
        #expect(readme.contains { $0.url == project.appending(path: "README.md") && !$0.isApplication })
        let hidden = await results("readme", excluding: [project])
        #expect(!hidden.contains { !$0.isApplication })
        let calculator = await results("calculator", applications: true)
        #expect(calculator.contains { $0.url.lastPathComponent == "Calculator.app" && $0.isApplication })
        #expect(calculator.count == Set(calculator.map(\.url)).count)
        apps.search("calculator") { _, loading, _ in
            if !loading { Issue.record("A superseded cached app query reached the UI") }
        }
        await withCheckedContinuation { continuation in
            apps.search("calculator", matching: { item in
                #expect(!Thread.isMainThread)
                return item.stem != "Calculator"
            }) { items, loading, failed in
                if !loading {
                    #expect(Thread.isMainThread)
                    #expect(!failed && !items.contains { $0.stem == "Calculator" })
                    continuation.resume()
                }
            }
        }
        let wildcard = await results("read*me")
        #expect(wildcard.isEmpty)

        let expired = SpotlightSearch(.files, roots: [project], timeout: 0)
        await withCheckedContinuation { continuation in
            expired.search("readme") { items, loading, failed in
                if !loading {
                    #expect(failed && items.isEmpty)
                    continuation.resume()
                }
            }
        }
        expired.stop()
    }
}
