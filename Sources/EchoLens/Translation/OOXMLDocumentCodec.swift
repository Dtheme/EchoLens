import AppKit
import Foundation
import zlib

// MARK: - Errors

enum OOXMLDocumentError: LocalizedError, Equatable, Sendable {
    case invalidZipArchive(String)
    case unsupportedCompressionMethod(UInt16)
    case crcMismatch(path: String)
    case zipCompressionFailed(Int32)
    case zipDecompressionFailed(Int32)
    case entryTooLarge(path: String)
    case missingWordDocumentXML
    case malformedXML(path: String)
    case unreadableLegacyDocument

    var errorDescription: String? {
        switch self {
        case .invalidZipArchive(let detail):
            return L10n.tr("Word 文档压缩包结构无效（%@）。", detail)
        case .unsupportedCompressionMethod(let method):
            return L10n.tr("不支持的 ZIP 压缩方式（方式 %@）。", String(method))
        case .crcMismatch(let path):
            return L10n.tr("文档内部文件校验失败（%@）。", path)
        case .zipCompressionFailed(let code):
            return L10n.tr("生成 Word 压缩包失败（zlib %@）。", String(code))
        case .zipDecompressionFailed(let code):
            return L10n.tr("解压 Word 文档失败（zlib %@）。", String(code))
        case .entryTooLarge(let path):
            return L10n.tr("文档内嵌内容超出安全上限（%@）。", path)
        case .missingWordDocumentXML:
            return L10n.tr("不是有效的 .docx 文档（缺少 word/document.xml）。")
        case .malformedXML(let path):
            return L10n.tr("无法解析 Word XML 结构（%@）。", path)
        case .unreadableLegacyDocument:
            return L10n.tr("无法读取该 Word / 富文本文档内容。")
        }
    }
}

// MARK: - Pure-Swift ZIP Archive Reader & Writer (Store + Raw Deflate)

enum OOXMLZipCompressionMethod: UInt16, Sendable {
    case store = 0
    case deflate = 8
}

struct OOXMLZipEntry: Equatable, Sendable {
    var path: String
    var data: Data
    var compressionMethod: OOXMLZipCompressionMethod

    init(path: String, data: Data, compressionMethod: OOXMLZipCompressionMethod = .deflate) {
        self.path = path
        self.data = data
        self.compressionMethod = compressionMethod
    }
}

struct OOXMLZipArchive: Equatable, Sendable {
    private static let localHeaderSignature: UInt32 = 0x0403_4B50
    private static let dataDescriptorSignature: UInt32 = 0x0807_4B50
    private static let centralHeaderSignature: UInt32 = 0x0201_4B50
    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let utf8LanguageEncodingFlag: UInt16 = 1 << 11
    private static let dataDescriptorFlag: UInt16 = 1 << 3
    private static let maxUncompressedEntryBytes = 64 * 1_024 * 1_024
    // Each imported document keeps all decoded entries in memory during parsing.
    private static let maxUncompressedArchiveBytes = 256 * 1_024 * 1_024

    var entries: [OOXMLZipEntry]

    init(entries: [OOXMLZipEntry] = []) {
        self.entries = entries
    }

    func entry(at path: String) -> OOXMLZipEntry? {
        entries.first { $0.path == path }
    }

    mutating func setEntry(
        path: String,
        data: Data,
        method: OOXMLZipCompressionMethod = .deflate
    ) {
        if let index = entries.firstIndex(where: { $0.path == path }) {
            entries[index].data = data
            entries[index].compressionMethod = method
        } else {
            entries.append(OOXMLZipEntry(path: path, data: data, compressionMethod: method))
        }
    }

    // MARK: ZIP Reader

    init(data: Data) throws {
        guard data.count >= 22 else {
            throw OOXMLDocumentError.invalidZipArchive(L10n.tr("文件过短"))
        }

        let eocdOffset = try Self.locateEndOfCentralDirectory(in: data)
        let totalEntries = Int(data.readUInt16LE(at: eocdOffset + 10))
        let centralDirSize = Int(data.readUInt32LE(at: eocdOffset + 12))
        let centralDirOffset = Int(data.readUInt32LE(at: eocdOffset + 16))

        guard centralDirOffset >= 0,
              centralDirSize >= 0,
              centralDirOffset + centralDirSize <= eocdOffset else {
            throw OOXMLDocumentError.invalidZipArchive(L10n.tr("中央目录偏移越界"))
        }

        var parsedEntries: [OOXMLZipEntry] = []
        parsedEntries.reserveCapacity(totalEntries)

        var cursor = centralDirOffset
        let centralDirEnd = centralDirOffset + centralDirSize
        var remainingBytes = Self.maxUncompressedArchiveBytes

        for _ in 0..<totalEntries {
            try Task.checkCancellation()
            guard cursor + 46 <= centralDirEnd else {
                throw OOXMLDocumentError.invalidZipArchive(L10n.tr("中央目录项不完整"))
            }
            let sig = data.readUInt32LE(at: cursor)
            guard sig == Self.centralHeaderSignature else {
                throw OOXMLDocumentError.invalidZipArchive(L10n.tr("中央目录签名不匹配"))
            }

            let flags = data.readUInt16LE(at: cursor + 8)
            let methodRaw = data.readUInt16LE(at: cursor + 10)
            let expectedCRC = data.readUInt32LE(at: cursor + 16)
            let compressedSize = Int(data.readUInt32LE(at: cursor + 20))
            let uncompressedSize = Int(data.readUInt32LE(at: cursor + 24))
            let fileNameLen = Int(data.readUInt16LE(at: cursor + 28))
            let extraLen = Int(data.readUInt16LE(at: cursor + 30))
            let commentLen = Int(data.readUInt16LE(at: cursor + 32))
            let localHeaderOffset = Int(data.readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let nextCursor = nameStart + fileNameLen + extraLen + commentLen
            guard nextCursor <= centralDirEnd else {
                throw OOXMLDocumentError.invalidZipArchive(L10n.tr("中央目录文件名越界"))
            }

            let nameData = data.subdata(in: nameStart..<(nameStart + fileNameLen))
            let path = Self.decodeFilename(nameData, flags: flags)
            cursor = nextCursor

            // Skip directory markers and macOS Finder metadata junk
            if path.isEmpty || path.hasSuffix("/") || path.hasPrefix("__MACOSX/") {
                continue
            }
            guard uncompressedSize <= Self.maxUncompressedEntryBytes else {
                throw OOXMLDocumentError.entryTooLarge(path: path)
            }
            guard uncompressedSize <= remainingBytes else {
                throw OOXMLDocumentError.entryTooLarge(path: L10n.tr("解压后总大小超过 256 MB"))
            }
            remainingBytes -= uncompressedSize
            guard let method = OOXMLZipCompressionMethod(rawValue: methodRaw) else {
                throw OOXMLDocumentError.unsupportedCompressionMethod(methodRaw)
            }
            guard method != .store || compressedSize == uncompressedSize else {
                throw OOXMLDocumentError.invalidZipArchive(L10n.tr("存储条目大小不匹配（%@）", path))
            }

            // Read Local File Header to locate exact compressed payload
            guard localHeaderOffset >= 0, localHeaderOffset + 30 <= data.count else {
                throw OOXMLDocumentError.invalidZipArchive(L10n.tr("本地文件头偏移无效"))
            }
            let localSig = data.readUInt32LE(at: localHeaderOffset)
            guard localSig == Self.localHeaderSignature else {
                throw OOXMLDocumentError.invalidZipArchive(L10n.tr("本地文件头签名无效"))
            }
            let localFlags = data.readUInt16LE(at: localHeaderOffset + 6)
            let localNameLen = Int(data.readUInt16LE(at: localHeaderOffset + 26))
            let localExtraLen = Int(data.readUInt16LE(at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize

            guard payloadStart >= 0, compressedSize >= 0, payloadEnd <= centralDirOffset else {
                throw OOXMLDocumentError.invalidZipArchive(L10n.tr("数据负载越界（%@）", path))
            }

            // If bit 3 (Data Descriptor) is set on the local header, local CRC/sizes may be 0;
            // the Central Directory always carries authoritative values, and an optional
            // 12- or 16-byte Data Descriptor follows payloadEnd.
            if (localFlags & Self.dataDescriptorFlag) != 0, payloadEnd + 12 <= centralDirOffset {
                let maybeSig = data.readUInt32LE(at: payloadEnd)
                if maybeSig == Self.dataDescriptorSignature, payloadEnd + 16 <= centralDirOffset {
                    let ddCRC = data.readUInt32LE(at: payloadEnd + 4)
                    if ddCRC != 0 && expectedCRC != 0 && ddCRC != expectedCRC {
                        throw OOXMLDocumentError.crcMismatch(path: path)
                    }
                }
            }

            let payload = data.subdata(in: payloadStart..<payloadEnd)
            let extracted: Data
            switch method {
            case .store:
                extracted = payload
            case .deflate:
                extracted = try Self.rawInflate(payload, expectedSize: uncompressedSize)
            }

            let actualCRC = Self.computeCRC32(extracted)
            guard actualCRC == expectedCRC else {
                throw OOXMLDocumentError.crcMismatch(path: path)
            }

            parsedEntries.append(OOXMLZipEntry(path: path, data: extracted, compressionMethod: method))
        }

        self.entries = parsedEntries
    }

    // MARK: ZIP Writer

    func serialize(
        defaultMethod: OOXMLZipCompressionMethod? = nil,
        useDataDescriptor: Bool = false
    ) throws -> Data {
        struct WrittenEntryMeta {
            let pathBytes: Data
            let method: OOXMLZipCompressionMethod
            let flags: UInt16
            let crc: UInt32
            let compressedSize: UInt32
            let uncompressedSize: UInt32
            let localHeaderOffset: UInt32
        }

        var archive = Data()
        var directoryMeta: [WrittenEntryMeta] = []
        directoryMeta.reserveCapacity(entries.count)

        // Deterministic MS-DOS timestamp (2026-01-01 00:00:00) for reproducible test & package output
        let dosTime: UInt16 = 0
        let dosDate: UInt16 = ((2026 - 1980) << 9) | (1 << 5) | 1

        for entry in entries {
            try Task.checkCancellation()
            let cleanPath = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if cleanPath.isEmpty || cleanPath.hasPrefix("__MACOSX/") { continue }

            let pathBytes = Data(cleanPath.utf8)
            let effectiveMethod: OOXMLZipCompressionMethod
            if entry.data.isEmpty {
                effectiveMethod = .store
            } else if let defaultMethod {
                effectiveMethod = defaultMethod
            } else {
                effectiveMethod = entry.compressionMethod
            }

            let crc = Self.computeCRC32(entry.data)
            let compressed: Data
            switch effectiveMethod {
            case .store:
                compressed = entry.data
            case .deflate:
                compressed = try Self.rawDeflate(entry.data)
            }

            let localOffset = UInt32(archive.count)
            let flags: UInt16 = Self.utf8LanguageEncodingFlag | (useDataDescriptor ? Self.dataDescriptorFlag : 0)
            let compressedSize = UInt32(compressed.count)
            let uncompressedSize = UInt32(entry.data.count)
            let versionNeeded: UInt16 = effectiveMethod == .deflate || useDataDescriptor ? 20 : 10

            // Local File Header (30 bytes + filename)
            archive.appendUInt32LE(Self.localHeaderSignature)
            archive.appendUInt16LE(versionNeeded)
            archive.appendUInt16LE(flags)
            archive.appendUInt16LE(effectiveMethod.rawValue)
            archive.appendUInt16LE(dosTime)
            archive.appendUInt16LE(dosDate)
            archive.appendUInt32LE(useDataDescriptor ? 0 : crc)
            archive.appendUInt32LE(useDataDescriptor ? 0 : compressedSize)
            archive.appendUInt32LE(useDataDescriptor ? 0 : uncompressedSize)
            archive.appendUInt16LE(UInt16(pathBytes.count))
            archive.appendUInt16LE(0) // extra length
            archive.append(pathBytes)
            archive.append(compressed)

            if useDataDescriptor {
                archive.appendUInt32LE(Self.dataDescriptorSignature)
                archive.appendUInt32LE(crc)
                archive.appendUInt32LE(compressedSize)
                archive.appendUInt32LE(uncompressedSize)
            }

            directoryMeta.append(
                WrittenEntryMeta(
                    pathBytes: pathBytes,
                    method: effectiveMethod,
                    flags: flags,
                    crc: crc,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localOffset
                )
            )
        }

        let centralDirectoryStart = UInt32(archive.count)
        for meta in directoryMeta {
            let versionNeeded: UInt16 = meta.method == .deflate || useDataDescriptor ? 20 : 10
            archive.appendUInt32LE(Self.centralHeaderSignature)
            archive.appendUInt16LE(20) // version made by
            archive.appendUInt16LE(versionNeeded)
            archive.appendUInt16LE(meta.flags)
            archive.appendUInt16LE(meta.method.rawValue)
            archive.appendUInt16LE(dosTime)
            archive.appendUInt16LE(dosDate)
            archive.appendUInt32LE(meta.crc)
            archive.appendUInt32LE(meta.compressedSize)
            archive.appendUInt32LE(meta.uncompressedSize)
            archive.appendUInt16LE(UInt16(meta.pathBytes.count))
            archive.appendUInt16LE(0) // extra length
            archive.appendUInt16LE(0) // comment length
            archive.appendUInt16LE(0) // disk number start
            archive.appendUInt16LE(0) // internal file attrs
            archive.appendUInt32LE(0) // external file attrs
            archive.appendUInt32LE(meta.localHeaderOffset)
            archive.append(meta.pathBytes)
        }

        let centralDirectorySize = UInt32(archive.count) - centralDirectoryStart
        let entryCount = UInt16(directoryMeta.count)

        // End of Central Directory Record (22 bytes)
        archive.appendUInt32LE(Self.eocdSignature)
        archive.appendUInt16LE(0) // disk number
        archive.appendUInt16LE(0) // disk with central dir
        archive.appendUInt16LE(entryCount)
        archive.appendUInt16LE(entryCount)
        archive.appendUInt32LE(centralDirectorySize)
        archive.appendUInt32LE(centralDirectoryStart)
        archive.appendUInt16LE(0) // comment length

        return archive
    }

    // MARK: zlib Raw Deflate / Inflate / CRC32

    static func computeCRC32(_ data: Data) -> UInt32 {
        var crc = zlib.crc32(0, nil, 0)
        guard !data.isEmpty else { return UInt32(crc & 0xFFFF_FFFF) }
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            var offset = 0
            let total = data.count
            while offset < total {
                let chunk = min(total - offset, 65_536)
                crc = zlib.crc32(crc, base.advanced(by: offset), uInt(chunk))
                offset += chunk
            }
        }
        return UInt32(crc & 0xFFFF_FFFF)
    }

    static func rawDeflate(_ data: Data) throws -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw OOXMLDocumentError.zipCompressionFailed(initStatus)
        }
        defer { deflateEnd(&stream) }

        let chunkSize = 32_768
        var output = Data(capacity: max(64, data.count / 2))
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)

        return try data.withUnsafeBytes { rawIn -> Data in
            let base = rawIn.bindMemory(to: Bytef.self).baseAddress
            var inOffset = 0
            let totalIn = data.count

            while true {
                try Task.checkCancellation()
                if stream.avail_in == 0 && inOffset < totalIn, let base {
                    let feed = min(totalIn - inOffset, 1_048_576)
                    stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base.advanced(by: inOffset))
                    stream.avail_in = uInt(feed)
                    inOffset += feed
                }
                let flush: Int32 = (inOffset >= totalIn) ? Z_FINISH : Z_NO_FLUSH

                let status: Int32 = outBuffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    let code = deflate(&stream, flush)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let ptr = outBuf.baseAddress {
                        output.append(ptr, count: produced)
                    }
                    return code
                }

                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK && status != Z_BUF_ERROR {
                    throw OOXMLDocumentError.zipCompressionFailed(status)
                }
                if flush == Z_FINISH && status == Z_BUF_ERROR && stream.avail_out > 0 {
                    throw OOXMLDocumentError.zipCompressionFailed(status)
                }
            }
            return output
        }
    }

    static func rawInflate(_ data: Data, expectedSize: Int) throws -> Data {
        if data.isEmpty && expectedSize == 0 {
            return Data()
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw OOXMLDocumentError.zipDecompressionFailed(initStatus)
        }
        defer { inflateEnd(&stream) }

        let chunkSize = 32_768
        var output = Data(capacity: min(max(64, expectedSize), 16 * 1_024 * 1_024))
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)

        return try data.withUnsafeBytes { rawIn -> Data in
            let base = rawIn.bindMemory(to: Bytef.self).baseAddress
            var inOffset = 0
            let totalIn = data.count

            while true {
                try Task.checkCancellation()
                if stream.avail_in == 0 && inOffset < totalIn, let base {
                    let feed = min(totalIn - inOffset, 1_048_576)
                    stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base.advanced(by: inOffset))
                    stream.avail_in = uInt(feed)
                    inOffset += feed
                }

                var producedThisStep = 0
                let status: Int32 = outBuffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    let code = inflate(&stream, Z_NO_FLUSH)
                    producedThisStep = chunkSize - Int(stream.avail_out)
                    if producedThisStep > 0, let ptr = outBuf.baseAddress {
                        output.append(ptr, count: producedThisStep)
                    }
                    return code
                }

                if output.count > Self.maxUncompressedEntryBytes {
                    throw OOXMLDocumentError.entryTooLarge(path: "deflate-stream")
                }
                guard output.count <= expectedSize, status != Z_STREAM_END || output.count == expectedSize else {
                    throw OOXMLDocumentError.invalidZipArchive(L10n.tr("解压后数据大小不匹配"))
                }
                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK {
                    throw OOXMLDocumentError.zipDecompressionFailed(status)
                }
                if producedThisStep == 0 && stream.avail_in == 0 && inOffset >= totalIn {
                    throw OOXMLDocumentError.zipDecompressionFailed(Z_BUF_ERROR)
                }
            }
            return output
        }
    }

    private static func locateEndOfCentralDirectory(in data: Data) throws -> Int {
        let minOffset = max(0, data.count - 65_557)
        var candidate = data.count - 22
        while candidate >= minOffset {
            if data.readUInt32LE(at: candidate) == eocdSignature {
                let commentLen = Int(data.readUInt16LE(at: candidate + 20))
                if candidate + 22 + commentLen == data.count {
                    return candidate
                }
            }
            candidate -= 1
        }
        // Fallback if trailing padding exists after comment
        candidate = data.count - 22
        while candidate >= minOffset {
            if data.readUInt32LE(at: candidate) == eocdSignature {
                return candidate
            }
            candidate -= 1
        }
        throw OOXMLDocumentError.invalidZipArchive(L10n.tr("未找到 ZIP 结尾记录"))
    }

    private static func decodeFilename(_ raw: Data, flags: UInt16) -> String {
        if (flags & utf8LanguageEncodingFlag) != 0, let utf8 = String(data: raw, encoding: .utf8) {
            return utf8
        }
        if let utf8 = String(data: raw, encoding: .utf8) {
            return utf8
        }
        return String(data: raw, encoding: .isoLatin1) ?? ""
    }
}

// MARK: - OOXML Word (.docx) & Legacy (.doc / .rtf) Codec

struct OOXMLRunStyle: Equatable, Sendable {
    var fontName: String?
    var isBold: Bool = false
    var isItalic: Bool = false
    var fontSizeHalfPoints: Int?
    var colorHex: String?
}

struct OOXMLParagraphLocation: Equatable, Sendable {
    let partPath: String
    let paragraphOrdinalInPart: Int
    let sourceText: String
    let dominantStyle: OOXMLRunStyle
    let kind: TranslationSegmentKind
}

struct ExtractedOOXMLDocument: Sendable {
    let archiveData: Data
    let paragraphs: [OOXMLParagraphLocation]
}

struct ExtractedRichTextDocument: Sendable {
    struct Paragraph: Equatable, Sendable {
        let text: String
        let kind: TranslationSegmentKind
    }
    let paragraphs: [Paragraph]
}

enum OOXMLDocumentCodec {
    static let secondaryBilingualSlateHex = "5D6571"
    private static let wordMLNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    // MARK: - Extract Translatable Paragraphs from .docx

    static func extractDocx(from data: Data) throws -> ExtractedOOXMLDocument {
        let archive = try OOXMLZipArchive(data: data)
        guard archive.entry(at: "word/document.xml") != nil else {
            throw OOXMLDocumentError.missingWordDocumentXML
        }

        let targetPartPaths = orderedTranslatablePartPaths(in: archive)
        var locations: [OOXMLParagraphLocation] = []

        for partPath in targetPartPaths {
            guard let entry = archive.entry(at: partPath) else { continue }
            let xmlDoc: XMLDocument
            do {
                xmlDoc = try XMLDocument(data: entry.data, options: [.nodePreserveWhitespace])
            } catch {
                throw OOXMLDocumentError.malformedXML(path: partPath)
            }
            guard let root = xmlDoc.rootElement() else { continue }

            let partDefaultKind: TranslationSegmentKind?
            if partPath.hasPrefix("word/header") {
                partDefaultKind = .header
            } else if partPath.hasPrefix("word/footer") {
                partDefaultKind = .footer
            } else {
                partDefaultKind = nil
            }

            var discovered: [DiscoveredParagraph] = []
            collectParagraphs(in: root, insideTableCell: false, defaultKind: partDefaultKind, into: &discovered)

            for (ordinal, item) in discovered.enumerated() {
                try Task.checkCancellation()
                let extracted = extractTextAndStyle(from: item.element)
                let trimmed = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }

                locations.append(
                    OOXMLParagraphLocation(
                        partPath: partPath,
                        paragraphOrdinalInPart: ordinal,
                        sourceText: extracted.text,
                        dominantStyle: extracted.dominantStyle,
                        kind: item.resolvedKind
                    )
                )
            }
        }

        return ExtractedOOXMLDocument(archiveData: data, paragraphs: locations)
    }

    // MARK: - Lossless Format-Preserving .docx Re-Serialization

    static func renderDocx(
        archiveData: Data,
        locations: [OOXMLParagraphLocation],
        translationsByIndex: [Int: String],
        layout: DocumentOutputLayout
    ) throws -> Data {
        var archive = try OOXMLZipArchive(data: archiveData)
        guard archive.entry(at: "word/document.xml") != nil else {
            throw OOXMLDocumentError.missingWordDocumentXML
        }

        // Group paragraph targets by XML part path while preserving segment indices
        var targetsByPart: [String: [(segmentIndex: Int, location: OOXMLParagraphLocation)]] = [:]
        for (segmentIndex, location) in locations.enumerated() {
            targetsByPart[location.partPath, default: []].append((segmentIndex, location))
        }

        for (partPath, targets) in targetsByPart {
            guard let entry = archive.entry(at: partPath) else { continue }
            let xmlDoc: XMLDocument
            do {
                xmlDoc = try XMLDocument(data: entry.data, options: [.nodePreserveWhitespace])
            } catch {
                throw OOXMLDocumentError.malformedXML(path: partPath)
            }
            guard let root = xmlDoc.rootElement() else { continue }

            // Collect all <w:p> pointers upfront BEFORE mutating any parent container
            var discovered: [DiscoveredParagraph] = []
            collectParagraphs(in: root, insideTableCell: false, defaultKind: nil, into: &discovered)

            for (segmentIndex, location) in targets {
                try Task.checkCancellation()
                guard location.paragraphOrdinalInPart < discovered.count else { continue }
                guard let translatedText = translationsByIndex[segmentIndex]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !translatedText.isEmpty else { continue }
                let paragraphElement = discovered[location.paragraphOrdinalInPart].element

                applyTranslation(
                    translatedText,
                    to: paragraphElement,
                    layout: layout
                )
            }

            let serializedXML = xmlDoc.xmlData(options: [])
            archive.setEntry(path: partPath, data: serializedXML, method: entry.compressionMethod)
        }

        return try archive.serialize()
    }

    // MARK: - Synthesize Minimal Valid OOXML .docx (for PDF / RTF / DOC / MD / TXT -> .docx export)

    static func synthesizeDocx(
        blocks: [TranslationDocumentBlock],
        layout: DocumentOutputLayout,
        title: String? = nil
    ) throws -> Data {
        let contentTypesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        </Types>
        """

        let rootRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """

        let docRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """

        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:docDefaults>
            <w:rPrDefault>
              <w:rPr>
                <w:rFonts w:ascii="Helvetica Neue" w:hAnsi="Helvetica Neue" w:eastAsia="PingFang SC"/>
                <w:sz w:val="23"/>
                <w:szCs w:val="23"/>
                <w:color w:val="24272A"/>
              </w:rPr>
            </w:rPrDefault>
            <w:pPrDefault>
              <w:pPr>
                <w:spacing w:after="160" w:line="340" w:lineRule="auto"/>
              </w:pPr>
            </w:pPrDefault>
          </w:docDefaults>
          <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
            <w:name w:val="Normal"/>
            <w:qFormat/>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading1">
            <w:name w:val="heading 1"/>
            <w:basedOn w:val="Normal"/>
            <w:qFormat/>
            <w:pPr>
              <w:keepNext/>
              <w:spacing w:before="280" w:after="120"/>
              <w:outlineLvl w:val="0"/>
            </w:pPr>
            <w:rPr>
              <w:b/>
              <w:sz w:val="32"/>
              <w:szCs w:val="32"/>
            </w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading2">
            <w:name w:val="heading 2"/>
            <w:basedOn w:val="Normal"/>
            <w:qFormat/>
            <w:pPr>
              <w:keepNext/>
              <w:spacing w:before="220" w:after="100"/>
              <w:outlineLvl w:val="1"/>
            </w:pPr>
            <w:rPr>
              <w:b/>
              <w:sz w:val="28"/>
              <w:szCs w:val="28"/>
            </w:rPr>
          </w:style>
        </w:styles>
        """

        var bodyXML = ""
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            bodyXML += synthesizedParagraphXML(text: title, isHeading: true, headingLevel: 1, isSecondary: false)
        }

        for block in blocks {
            try Task.checkCancellation()
            let translation = block.translatedText.isEmpty ? block.sourceText : block.translatedText
            switch layout {
            case .translationOnly:
                bodyXML += synthesizedParagraphXML(
                    text: translation,
                    isHeading: block.isHeading,
                    headingLevel: block.headingLevel,
                    isSecondary: false
                )
            case .bilingualTranslationFirst:
                bodyXML += synthesizedParagraphXML(
                    text: translation,
                    isHeading: block.isHeading,
                    headingLevel: block.headingLevel,
                    isSecondary: false
                )
                if !block.translatedText.isEmpty {
                    bodyXML += synthesizedParagraphXML(
                        text: block.sourceText,
                        isHeading: false,
                        headingLevel: 0,
                        isSecondary: true
                    )
                }
            case .bilingualOriginalFirst:
                bodyXML += synthesizedParagraphXML(
                    text: block.sourceText,
                    isHeading: block.isHeading,
                    headingLevel: block.headingLevel,
                    isSecondary: false
                )
                if !block.translatedText.isEmpty {
                    bodyXML += synthesizedParagraphXML(
                        text: translation,
                        isHeading: false,
                        headingLevel: 0,
                        isSecondary: true
                    )
                }
            }
        }

        // Standard A4 section properties with 54pt (1080 dxa) margins
        bodyXML += """
          <w:sectPr>
            <w:pgSz w:w="11906" w:h="16838"/>
            <w:pgMar w:top="1080" w:right="1080" w:bottom="1080" w:left="1080" w:header="720" w:footer="720" w:gutter="0"/>
          </w:sectPr>
        """

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
        \(bodyXML)
          </w:body>
        </w:document>
        """

        let archive = OOXMLZipArchive(entries: [
            OOXMLZipEntry(path: "[Content_Types].xml", data: Data(contentTypesXML.utf8)),
            OOXMLZipEntry(path: "_rels/.rels", data: Data(rootRelsXML.utf8)),
            OOXMLZipEntry(path: "word/_rels/document.xml.rels", data: Data(docRelsXML.utf8)),
            OOXMLZipEntry(path: "word/styles.xml", data: Data(stylesXML.utf8)),
            OOXMLZipEntry(path: "word/document.xml", data: Data(documentXML.utf8))
        ])
        return try archive.serialize()
    }

    // MARK: - Legacy .doc & .rtf Extraction and .rtf Export

    static func extractRichText(from data: Data, format: TranslationDocumentFormat) throws -> ExtractedRichTextDocument {
        let attributed: NSAttributedString
        let preferredType: NSAttributedString.DocumentType = (format == .doc) ? .docFormat : .rtf
        if let parsed = try? NSAttributedString(
            data: data,
            options: [.documentType: preferredType],
            documentAttributes: nil
        ) {
            attributed = parsed
        } else if let fallback = try? NSAttributedString(
            data: data,
            options: [:],
            documentAttributes: nil
        ) {
            attributed = fallback
        } else {
            throw OOXMLDocumentError.unreadableLegacyDocument
        }

        let fullString = attributed.string as NSString
        guard fullString.length > 0 else {
            return ExtractedRichTextDocument(paragraphs: [])
        }

        var paragraphs: [ExtractedRichTextDocument.Paragraph] = []
        var location = 0
        while location < fullString.length {
            try Task.checkCancellation()
            let paraRange = fullString.paragraphRange(for: NSRange(location: location, length: 0))
            guard paraRange.length > 0 else { break }
            location = NSMaxRange(paraRange)

            let rawText = fullString.substring(with: paraRange)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }

            var maxFontSize: CGFloat = 12
            var isBold = false
            attributed.enumerateAttribute(.font, in: paraRange) { value, _, _ in
                if let font = value as? NSFont {
                    if font.pointSize > maxFontSize {
                        maxFontSize = font.pointSize
                    }
                    if font.fontDescriptor.symbolicTraits.contains(.bold) {
                        isBold = true
                    }
                }
            }

            let kind: TranslationSegmentKind
            if maxFontSize >= 17 || (maxFontSize >= 14.5 && isBold && rawText.count <= 100) {
                kind = .heading(level: maxFontSize >= 20 ? 1 : 2)
            } else if rawText.hasPrefix("•") || rawText.hasPrefix("- ") || rawText.hasPrefix("·") {
                kind = .listItem
            } else {
                kind = .paragraph
            }

            paragraphs.append(.init(text: rawText, kind: kind))
        }

        return ExtractedRichTextDocument(paragraphs: paragraphs)
    }

    static func synthesizeRTF(
        blocks: [TranslationDocumentBlock],
        layout: DocumentOutputLayout
    ) throws -> Data {
        let result = NSMutableAttributedString()
        let primaryColor = NSColor(srgbRed: 0x24 / 255.0, green: 0x27 / 255.0, blue: 0x2A / 255.0, alpha: 1)
        let secondaryColor = NSColor(srgbRed: 0x5D / 255.0, green: 0x65 / 255.0, blue: 0x71 / 255.0, alpha: 1)

        func appendParagraph(_ text: String, isHeading: Bool, isSecondary: Bool) {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = isHeading ? 3 : 4
            style.paragraphSpacing = isSecondary ? 11 : (layout == .translationOnly ? 9 : 3)
            if isHeading {
                style.paragraphSpacingBefore = 8
            }
            if isSecondary {
                style.firstLineHeadIndent = 8
                style.headIndent = 8
            }

            let font: NSFont = isHeading
                ? .systemFont(ofSize: 16, weight: .semibold)
                : .systemFont(ofSize: isSecondary ? 10.5 : 11.5, weight: .regular)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isSecondary ? secondaryColor : primaryColor,
                .paragraphStyle: style
            ]
            result.append(NSAttributedString(string: text + "\n", attributes: attrs))
        }

        for block in blocks {
            try Task.checkCancellation()
            let translation = block.translatedText.isEmpty ? block.sourceText : block.translatedText
            switch block.translatedText.isEmpty ? .translationOnly : layout {
            case .translationOnly:
                appendParagraph(translation, isHeading: block.isHeading, isSecondary: false)
            case .bilingualTranslationFirst:
                appendParagraph(translation, isHeading: block.isHeading, isSecondary: false)
                appendParagraph(block.sourceText, isHeading: false, isSecondary: true)
            case .bilingualOriginalFirst:
                appendParagraph(block.sourceText, isHeading: block.isHeading, isSecondary: false)
                appendParagraph(translation, isHeading: false, isSecondary: true)
            }
        }

        guard let rtfData = result.rtf(
            from: NSRange(location: 0, length: result.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        ) else {
            throw OOXMLDocumentError.unreadableLegacyDocument
        }
        return rtfData
    }

    // MARK: - Internal XML DOM Helpers

    private struct DiscoveredParagraph {
        let element: XMLElement
        let resolvedKind: TranslationSegmentKind
    }

    private static func orderedTranslatablePartPaths(in archive: OOXMLZipArchive) -> [String] {
        var paths: [String] = ["word/document.xml"]
        let headers = archive.entries
            .map(\.path)
            .filter { $0.hasPrefix("word/header") && $0.hasSuffix(".xml") }
            .sorted()
        let footers = archive.entries
            .map(\.path)
            .filter { $0.hasPrefix("word/footer") && $0.hasSuffix(".xml") }
            .sorted()
        paths.append(contentsOf: headers)
        paths.append(contentsOf: footers)
        return paths
    }

    private static func isWordElement(_ element: XMLElement, localName: String) -> Bool {
        guard element.localName == localName || element.name == "w:\(localName)" else { return false }
        if let prefix = element.prefix, !prefix.isEmpty {
            return prefix == "w"
        }
        if let uri = element.uri, !uri.isEmpty {
            return uri == wordMLNamespace
        }
        return true
    }

    private static func collectParagraphs(
        in element: XMLElement,
        insideTableCell: Bool,
        defaultKind: TranslationSegmentKind?,
        into output: inout [DiscoveredParagraph]
    ) {
        let isTableCell = insideTableCell || isWordElement(element, localName: "tc")
        if isWordElement(element, localName: "p") {
            let kind = classifyParagraph(element, insideTableCell: isTableCell, defaultKind: defaultKind)
            output.append(DiscoveredParagraph(element: element, resolvedKind: kind))
        }

        guard let children = element.children else { return }
        for case let child as XMLElement in children {
            collectParagraphs(
                in: child,
                insideTableCell: isTableCell,
                defaultKind: defaultKind,
                into: &output
            )
        }
    }

    private static func classifyParagraph(
        _ paragraph: XMLElement,
        insideTableCell: Bool,
        defaultKind: TranslationSegmentKind?
    ) -> TranslationSegmentKind {
        if let defaultKind {
            return defaultKind
        }
        if insideTableCell {
            return .tableCell
        }
        guard let pPr = firstWordChild(in: paragraph, localName: "pPr") else {
            return .paragraph
        }
        if let pStyle = firstWordChild(in: pPr, localName: "pStyle"),
           let styleVal = wordAttribute(in: pStyle, localName: "val")?.lowercased() {
            if styleVal == "title" || styleVal == "subtitle" || styleVal.hasPrefix("heading") || styleVal.hasPrefix("标题") {
                let digits = styleVal.filter(\.isNumber)
                let level = Int(digits).map { max(1, min(6, $0)) } ?? 1
                return .heading(level: level)
            }
        }
        if let outline = firstWordChild(in: pPr, localName: "outlineLvl"),
           let valStr = wordAttribute(in: outline, localName: "val"),
           let outlineVal = Int(valStr), (0...5).contains(outlineVal) {
            return .heading(level: outlineVal + 1)
        }
        if firstWordChild(in: pPr, localName: "numPr") != nil {
            return .listItem
        }
        return .paragraph
    }

    private static func extractTextAndStyle(from paragraph: XMLElement) -> (text: String, dominantStyle: OOXMLRunStyle) {
        var textBuilder = ""
        var bestRunLength = -1
        var bestStyle = OOXMLRunStyle()

        func inspectInlineContainer(_ container: XMLElement) {
            guard let children = container.children else { return }
            for case let child as XMLElement in children {
                // Do not cross into nested text-box paragraphs or nested tables
                if isWordElement(child, localName: "txbxContent")
                    || isWordElement(child, localName: "p")
                    || isWordElement(child, localName: "tbl")
                    || child.localName == "oMath"
                    || child.localName == "oMathPara" {
                    continue
                }

                if isWordElement(child, localName: "r") {
                    let runResult = extractRunTextAndStyle(from: child)
                    textBuilder += runResult.text
                    let trimmedCount = runResult.text.trimmingCharacters(in: .whitespacesAndNewlines).count
                    if trimmedCount > bestRunLength {
                        bestRunLength = trimmedCount
                        bestStyle = runResult.style
                    }
                } else if isWordElement(child, localName: "hyperlink")
                    || isWordElement(child, localName: "ins")
                    || isWordElement(child, localName: "smartTag")
                    || isWordElement(child, localName: "fldSimple")
                    || isWordElement(child, localName: "sdtContent") {
                    inspectInlineContainer(child)
                }
            }
        }

        inspectInlineContainer(paragraph)
        return (textBuilder, bestStyle)
    }

    private static func extractRunTextAndStyle(from run: XMLElement) -> (text: String, style: OOXMLRunStyle) {
        var style = OOXMLRunStyle()
        if let rPr = firstWordChild(in: run, localName: "rPr") {
            style = parseRunProperties(rPr)
        }

        var text = ""
        if let children = run.children {
            for case let child as XMLElement in children {
                if isWordElement(child, localName: "txbxContent") || isWordElement(child, localName: "drawing") {
                    continue
                }
                if isWordElement(child, localName: "t") {
                    text += child.stringValue ?? ""
                } else if isWordElement(child, localName: "tab") {
                    text += "\t"
                } else if isWordElement(child, localName: "br") || isWordElement(child, localName: "cr") {
                    text += "\n"
                }
            }
        }
        return (text, style)
    }

    private static func parseRunProperties(_ rPr: XMLElement) -> OOXMLRunStyle {
        var style = OOXMLRunStyle()
        if let rFonts = firstWordChild(in: rPr, localName: "rFonts") {
            style.fontName = wordAttribute(in: rFonts, localName: "eastAsia")
                ?? wordAttribute(in: rFonts, localName: "ascii")
                ?? wordAttribute(in: rFonts, localName: "hAnsi")
        }
        if let b = firstWordChild(in: rPr, localName: "b") {
            let val = wordAttribute(in: b, localName: "val")?.lowercased()
            style.isBold = (val != "0" && val != "false")
        }
        if let i = firstWordChild(in: rPr, localName: "i") {
            let val = wordAttribute(in: i, localName: "val")?.lowercased()
            style.isItalic = (val != "0" && val != "false")
        }
        if let sz = firstWordChild(in: rPr, localName: "sz"),
           let val = wordAttribute(in: sz, localName: "val"),
           let halfPts = Int(val) {
            style.fontSizeHalfPoints = halfPts
        }
        if let color = firstWordChild(in: rPr, localName: "color"),
           let val = wordAttribute(in: color, localName: "val"),
           val.lowercased() != "auto" {
            style.colorHex = val
        }
        return style
    }

    private static func dominantRPrElement(in paragraph: XMLElement) -> XMLElement? {
        var bestLength = -1
        var bestRPr: XMLElement?

        func scan(_ container: XMLElement) {
            guard let children = container.children else { return }
            for case let child as XMLElement in children {
                if isWordElement(child, localName: "txbxContent")
                    || isWordElement(child, localName: "p")
                    || isWordElement(child, localName: "tbl") {
                    continue
                }
                if isWordElement(child, localName: "r") {
                    let runText = extractRunTextAndStyle(from: child).text
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !runText.isEmpty else { continue }
                    if let rPr = firstWordChild(in: child, localName: "rPr"), runText.count > bestLength {
                        bestLength = runText.count
                        bestRPr = rPr
                    }
                } else if isWordElement(child, localName: "hyperlink")
                    || isWordElement(child, localName: "ins")
                    || isWordElement(child, localName: "smartTag")
                    || isWordElement(child, localName: "fldSimple") {
                    scan(child)
                }
            }
        }

        scan(paragraph)
        return bestRPr?.copy() as? XMLElement
    }

    private static func applyTranslation(
        _ translatedText: String,
        to paragraph: XMLElement,
        layout: DocumentOutputLayout
    ) {
        let prefix = paragraph.prefix ?? "w"
        let dominantRPr = dominantRPrElement(in: paragraph)

        switch layout {
        case .translationOnly:
            replaceInlineTextRuns(
                in: paragraph,
                with: translatedText,
                prefix: prefix,
                dominantRPr: dominantRPr,
                secondaryColorHex: nil,
                stripMediaAndBookmarks: false
            )

        case .bilingualTranslationFirst:
            guard let parent = paragraph.parent as? XMLElement,
                  let secondaryOriginalClone = paragraph.copy() as? XMLElement else {
                replaceInlineTextRuns(
                    in: paragraph,
                    with: translatedText,
                    prefix: prefix,
                    dominantRPr: dominantRPr,
                    secondaryColorHex: nil,
                    stripMediaAndBookmarks: false
                )
                return
            }

            // Primary (top): translated text keeping <w:pPr>, <w:numPr>, and embedded <w:drawing>
            replaceInlineTextRuns(
                in: paragraph,
                with: translatedText,
                prefix: prefix,
                dominantRPr: dominantRPr,
                secondaryColorHex: nil,
                stripMediaAndBookmarks: false
            )

            // Secondary (below): original text runs preserved, <w:numPr> & media stripped, muted slate color applied
            stripNumberingAndDuplicateMedia(in: secondaryOriginalClone)
            applySecondaryColorToExistingRuns(in: secondaryOriginalClone, prefix: prefix, colorHex: secondaryBilingualSlateHex)
            parent.insertChild(secondaryOriginalClone, at: paragraph.index + 1)

        case .bilingualOriginalFirst:
            guard let parent = paragraph.parent as? XMLElement,
                  let secondaryTranslatedClone = paragraph.copy() as? XMLElement else {
                return
            }

            // Primary (top): original <w:p> stays untouched
            // Secondary (below): translated clone with <w:numPr> & media stripped and muted slate color applied
            stripNumberingAndDuplicateMedia(in: secondaryTranslatedClone)
            replaceInlineTextRuns(
                in: secondaryTranslatedClone,
                with: translatedText,
                prefix: prefix,
                dominantRPr: dominantRPr,
                secondaryColorHex: secondaryBilingualSlateHex,
                stripMediaAndBookmarks: true
            )
            parent.insertChild(secondaryTranslatedClone, at: paragraph.index + 1)
        }
    }

    private static func stripNumberingAndDuplicateMedia(in paragraph: XMLElement) {
        if let pPr = firstWordChild(in: paragraph, localName: "pPr"),
           let children = pPr.children {
            for index in children.indices.reversed() {
                if let el = children[index] as? XMLElement, isWordElement(el, localName: "numPr") {
                    pPr.removeChild(at: index)
                }
            }
        }
        stripMediaAndBookmarksRecursively(in: paragraph)
    }

    private static func stripMediaAndBookmarksRecursively(in container: XMLElement) {
        guard let children = container.children else { return }
        for index in children.indices.reversed() {
            guard let child = children[index] as? XMLElement else { continue }
            let local = child.localName ?? child.name ?? ""
            if local == "drawing"
                || local == "pict"
                || local == "AlternateContent"
                || local == "object"
                || local == "bookmarkStart"
                || local == "bookmarkEnd" {
                container.removeChild(at: index)
            } else if !isWordElement(child, localName: "p") {
                stripMediaAndBookmarksRecursively(in: child)
            }
        }
    }

    private static func applySecondaryColorToExistingRuns(
        in container: XMLElement,
        prefix: String,
        colorHex: String
    ) {
        guard let children = container.children else { return }
        for case let child as XMLElement in children {
            if isWordElement(child, localName: "p") || isWordElement(child, localName: "txbxContent") {
                continue
            }
            if isWordElement(child, localName: "r") {
                let rPr: XMLElement
                if let existing = firstWordChild(in: child, localName: "rPr") {
                    rPr = existing
                } else {
                    let created = XMLElement(name: qualifiedName("rPr", prefix: prefix))
                    child.insertChild(created, at: 0)
                    rPr = created
                }
                setRunColor(colorHex, on: rPr, prefix: prefix)
            } else {
                applySecondaryColorToExistingRuns(in: child, prefix: prefix, colorHex: colorHex)
            }
        }
    }

    private static func replaceInlineTextRuns(
        in paragraph: XMLElement,
        with text: String,
        prefix: String,
        dominantRPr: XMLElement?,
        secondaryColorHex: String?,
        stripMediaAndBookmarks: Bool
    ) {
        let children = paragraph.children ?? []
        var insertionIndex: Int?
        var indicesToRemove: [Int] = []

        for (idx, node) in children.enumerated() {
            guard let el = node as? XMLElement else { continue }
            if isWordElement(el, localName: "pPr") {
                continue
            }
            let local = el.localName ?? el.name ?? ""
            if stripMediaAndBookmarks && (local == "bookmarkStart" || local == "bookmarkEnd") {
                indicesToRemove.append(idx)
                continue
            }

            if containsPreservedMedia(el) {
                if !stripMediaAndBookmarks {
                    // Preserve embedded <w:drawing> / <w:pict> run while stripping any sibling <w:t> inside that same run
                    removeDirectTextNodes(from: el)
                } else {
                    indicesToRemove.append(idx)
                }
                continue
            }

            if isWordElement(el, localName: "r")
                || isWordElement(el, localName: "hyperlink")
                || isWordElement(el, localName: "ins")
                || isWordElement(el, localName: "smartTag")
                || isWordElement(el, localName: "fldSimple") {
                if insertionIndex == nil {
                    insertionIndex = idx
                }
                indicesToRemove.append(idx)
            }
        }

        // Compute target insertion index after removals before insertionIndex
        let rawInsertion = insertionIndex ?? children.count
        let removedBeforeInsertion = indicesToRemove.filter { $0 < rawInsertion }.count
        for idx in indicesToRemove.reversed() {
            paragraph.removeChild(at: idx)
        }

        let synthesizedRun = buildTranslatedRun(
            text: text,
            prefix: prefix,
            dominantRPr: dominantRPr,
            secondaryColorHex: secondaryColorHex
        )
        let finalIndex = min(max(0, rawInsertion - removedBeforeInsertion), paragraph.childCount)
        paragraph.insertChild(synthesizedRun, at: finalIndex)
    }

    private static func containsPreservedMedia(_ element: XMLElement) -> Bool {
        let local = element.localName ?? element.name ?? ""
        if local == "drawing" || local == "pict" || local == "AlternateContent" || local == "object" || local == "oMath" || local == "oMathPara" {
            return true
        }
        guard let children = element.children else { return false }
        for case let child as XMLElement in children {
            if containsPreservedMedia(child) {
                return true
            }
        }
        return false
    }

    private static func removeDirectTextNodes(from element: XMLElement) {
        guard let children = element.children else { return }
        for index in children.indices.reversed() {
            guard let child = children[index] as? XMLElement else { continue }
            if isWordElement(child, localName: "t") {
                element.removeChild(at: index)
            } else if isWordElement(child, localName: "r") {
                removeDirectTextNodes(from: child)
            }
        }
    }

    private static func buildTranslatedRun(
        text: String,
        prefix: String,
        dominantRPr: XMLElement?,
        secondaryColorHex: String?
    ) -> XMLElement {
        let run = XMLElement(name: qualifiedName("r", prefix: prefix))
        if let clonedRPr = dominantRPr?.copy() as? XMLElement {
            if let secondaryColorHex {
                setRunColor(secondaryColorHex, on: clonedRPr, prefix: prefix)
            }
            run.addChild(clonedRPr)
        } else if let secondaryColorHex {
            let rPr = XMLElement(name: qualifiedName("rPr", prefix: prefix))
            setRunColor(secondaryColorHex, on: rPr, prefix: prefix)
            run.addChild(rPr)
        }

        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        for (lineIdx, line) in lines.enumerated() {
            if lineIdx > 0 {
                run.addChild(XMLElement(name: qualifiedName("br", prefix: prefix)))
            }
            let tNode = XMLElement(name: qualifiedName("t", prefix: prefix), stringValue: line)
            if let spaceAttr = XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as? XMLNode {
                tNode.addAttribute(spaceAttr)
            }
            run.addChild(tNode)
        }
        return run
    }

    private static func setRunColor(_ hex: String, on rPr: XMLElement, prefix: String) {
        if let children = rPr.children {
            for idx in children.indices.reversed() {
                if let child = children[idx] as? XMLElement, isWordElement(child, localName: "color") {
                    rPr.removeChild(at: idx)
                }
            }
        }
        let colorEl = XMLElement(name: qualifiedName("color", prefix: prefix))
        let attrName = qualifiedName("val", prefix: prefix)
        if let attr = XMLNode.attribute(withName: attrName, stringValue: hex) as? XMLNode {
            colorEl.addAttribute(attr)
        }
        rPr.addChild(colorEl)
    }

    private static func firstWordChild(in parent: XMLElement, localName: String) -> XMLElement? {
        guard let children = parent.children else { return nil }
        for case let child as XMLElement in children where isWordElement(child, localName: localName) {
            return child
        }
        return nil
    }

    private static func wordAttribute(in element: XMLElement, localName: String) -> String? {
        if let attr = element.attribute(forName: "w:\(localName)")?.stringValue {
            return attr
        }
        if let attr = element.attribute(forLocalName: localName, uri: wordMLNamespace)?.stringValue {
            return attr
        }
        return element.attribute(forName: localName)?.stringValue
    }

    private static func qualifiedName(_ local: String, prefix: String) -> String {
        prefix.isEmpty ? local : "\(prefix):\(local)"
    }

    private static func synthesizedParagraphXML(
        text: String,
        isHeading: Bool,
        headingLevel: Int,
        isSecondary: Bool
    ) -> String {
        var pPrContent = ""
        if isHeading {
            let styleID = headingLevel <= 1 ? "Heading1" : "Heading2"
            pPrContent += "<w:pStyle w:val=\"\(styleID)\"/>"
        }
        if isSecondary {
            pPrContent += "<w:ind w:left=\"160\"/>"
            pPrContent += "<w:spacing w:before=\"0\" w:after=\"200\" w:line=\"320\" w:lineRule=\"auto\"/>"
        }

        let pPrXML = pPrContent.isEmpty ? "" : "<w:pPr>\(pPrContent)</w:pPr>"
        let rPrXML = isSecondary
            ? "<w:rPr><w:sz w:val=\"21\"/><w:szCs w:val=\"21\"/><w:color w:val=\"\(secondaryBilingualSlateHex)\"/></w:rPr>"
            : ""

        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var runBody = ""
        for (idx, line) in lines.enumerated() {
            if idx > 0 { runBody += "<w:br/>" }
            runBody += "<w:t xml:space=\"preserve\">\(xmlEscaped(line))</w:t>"
        }

        return "    <w:p>\(pPrXML)<w:r>\(rPrXML)\(runBody)</w:r></w:p>\n"
    }

    private static func xmlEscaped(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            case "\t", "\n", "\r":
                out.unicodeScalars.append(scalar)
            default:
                if scalar.value >= 0x20 {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }
}

// MARK: - Little-Endian Binary Helpers

private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1])
        return b0 | (b1 << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1])
        let b2 = UInt32(self[startIndex + offset + 2])
        let b3 = UInt32(self[startIndex + offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    mutating func appendUInt16LE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
