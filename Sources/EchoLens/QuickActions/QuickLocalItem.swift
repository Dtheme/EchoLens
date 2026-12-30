import Foundation
import UniformTypeIdentifiers

enum SearchFolder: String, CaseIterable {
    case desktop, documents, downloads

    var url: URL {
        switch self {
        case .desktop: .desktopDirectory
        case .documents: .documentsDirectory
        case .downloads: .downloadsDirectory
        }
    }

    var title: String {
        switch self {
        case .desktop: L10n.tr("桌面")
        case .documents: L10n.tr("文稿")
        case .downloads: L10n.tr("下载项")
        }
    }
}

struct QuickLocalItem: Equatable, Sendable {
    let id: String
    let url: URL
    let name: String
    let stem: String
    let isApplication: Bool
    let isSystemApplication: Bool
    let modified: Date?

    init(url: URL, name: String, isApplication: Bool, modified: Date?) {
        self.url = url
        self.name = name
        stem = url.deletingPathExtension().lastPathComponent
        self.isApplication = isApplication
        self.modified = modified
        id = url.standardizedFileURL.path
        isSystemApplication = isApplication && (id.hasPrefix("/System/Applications/") ||
            url.resolvingSymlinksInPath().path.hasPrefix(Self.cryptexApps))
    }

    static func applicationRoots(in home: URL) -> [URL] {
        [URL(filePath: "/System/Applications"), URL(filePath: "/Applications"), home.appending(path: "Applications")]
    }

    // On recent macOS versions Safari is indexed at the target of its system-managed link.
    static let cryptexApps = URL(filePath: "/System/Cryptexes/App/System/Applications")
        .resolvingSymlinksInPath().path + "/"

    private static let otherDocuments: Set<String> = [
        "xls", "xlsx", "csv", "tsv", "ods", "odt", "pages", "numbers", "key", "ppt", "pptx", "epub"
    ]

    @concurrent
    func isAllowed(excluding folders: [URL] = []) async -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Self.isAllowed(url, application: isApplication,
                              roots: isApplication ? Self.applicationRoots(in: home) : [home], excluding: folders)
    }

    static func isSearchableFolder(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty {
            if ["app", "framework", "bundle", "appex", "xpc", "plugin", "photoslibrary"].contains(ext) { return false }
            if UTType(filenameExtension: ext, conformingTo: .directory)?.conforms(to: .package) == true { return false }
        }
        guard let values = try? url.resourceValues(forKeys: [.isHiddenKey, .isPackageKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isHidden != true && values.isPackage != true && values.isSymbolicLink != true
    }

    static func isAllowed(_ url: URL, application: Bool, roots: [URL], excluding folders: [URL] = [],
                          checkFolder: (URL) -> Bool = isSearchableFolder) -> Bool {
        guard url.isFileURL, url.host?.isEmpty != false else { return false }
        let path = url.standardizedFileURL.path
        guard let root = roots.first(where: { path.hasPrefix($0.path + "/") }),
              application || !folders.contains(where: { path.hasPrefix($0.path + "/") }) else { return false }
        let relative = path.dropFirst(root.path.count + 1).split(separator: "/")
        guard !relative.contains(where: { $0.hasPrefix(".") || ["library", "caches"].contains($0.lowercased()) }) else {
            return false
        }

        let ext = url.pathExtension.lowercased()
        if application {
            guard ext == "app" else { return false }
        } else {
            guard TranslationDocumentFormat(fileExtension: ext) != nil ||
                    otherDocuments.contains(ext) ||
                    UTType(filenameExtension: ext)?.conforms(to: .image) == true else { return false }
        }

        var parent = root
        for folder in relative.dropLast() {
            parent.append(path: String(folder), directoryHint: .isDirectory)
            guard checkFolder(parent) else { return false }
        }
        let resolved = url.resolvingSymlinksInPath()
        let systemLink = application && path == "/Applications/" + url.lastPathComponent &&
            resolved.path == cryptexApps + url.lastPathComponent
        guard resolved.path == path || systemLink,
              let values = try? resolved.resourceValues(forKeys: [
                .isReadableKey, .isHiddenKey, .isAliasFileKey, .volumeIsLocalKey, .isRegularFileKey,
                .isApplicationKey, .isExecutableKey, .ubiquitousItemDownloadingStatusKey
              ]), values.isReadable == true, values.isHidden != true, values.isAliasFile != true,
              values.volumeIsLocal == true, values.ubiquitousItemDownloadingStatus != .notDownloaded else { return false }
        if application { return values.isApplication == true }
        return values.isRegularFile == true && values.isExecutable == false
    }
}
