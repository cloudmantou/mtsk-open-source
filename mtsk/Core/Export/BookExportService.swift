//
//  BookExportService.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum ReaderExportFormat: String, CaseIterable, Identifiable {
    case txt
    case epub

    var id: String { rawValue }

    var title: String {
        switch self {
        case .txt:
            return "TXT"
        case .epub:
            return "EPUB"
        }
    }

    var fileExtension: String {
        switch self {
        case .txt:
            return "txt"
        case .epub:
            return "epub"
        }
    }

    var contentType: UTType {
        switch self {
        case .txt:
            return .plainText
        case .epub:
            return UTType(filenameExtension: "epub") ?? .data
        }
    }
}

struct ReaderExportDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [.plainText, UTType(filenameExtension: "epub") ?? .data]
    }

    let data: Data
    let suggestedFilename: String
    let contentType: UTType

    init(data: Data, suggestedFilename: String, contentType: UTType) {
        self.data = data
        self.suggestedFilename = suggestedFilename
        self.contentType = contentType
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw ReaderError.storageFailure("导出文件为空。")
        }
        self.data = data
        self.suggestedFilename = configuration.file.filename ?? "reader-export.txt"
        self.contentType = Self.readableContentTypes.first ?? .data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BookExportChapter: Hashable, Sendable {
    let title: String
    let content: String
}

struct BookExportArchiveEntry: Hashable {
    let filename: String
    let data: Data
}

enum BookExportService {
    /// 笔记按传入顺序导出。空列表由阅读页面提示，不创建空文件。
    static func makeAnnotationDocument(
        bookTitle: String,
        author: String?,
        entries: [BookAnnotationEntry],
        generatedAt: Date = Date()
    ) -> ReaderExportDocument? {
        guard !entries.isEmpty else { return nil }
        let markdown = BookAnnotationExportFormatter.markdown(
            bookTitle: bookTitle, author: author, entries: entries, generatedAt: generatedAt
        )
        return ReaderExportDocument(
            data: Data(markdown.utf8),
            suggestedFilename: BookAnnotationExportFormatter.suggestedFilename(bookTitle: bookTitle),
            contentType: UTType(filenameExtension: "md") ?? .plainText
        )
    }

    static func makeDocument(
        format: ReaderExportFormat,
        bookTitle: String,
        author: String?,
        chapterTitle: String,
        content: String,
        coverData: Data? = nil,
        coverMediaType: String? = nil
    ) -> ReaderExportDocument {
        makeDocument(
            format: format,
            bookTitle: bookTitle,
            author: author,
            chapters: [
                BookExportChapter(title: chapterTitle, content: content)
            ],
            coverData: coverData,
            coverMediaType: coverMediaType
        )
    }

    static func makeDocument(
        format: ReaderExportFormat,
        bookTitle: String,
        author: String?,
        chapters: [BookExportChapter],
        coverData: Data? = nil,
        coverMediaType: String? = nil
    ) -> ReaderExportDocument {
        let title = cleanTitle(bookTitle, fallback: "未命名书籍")
        let exportChapters = chapters.isEmpty
            ? [BookExportChapter(title: "未命名章节", content: "")]
            : chapters
        let baseName = safeFileName(title)
        let data: Data

        switch format {
        case .txt:
            data = makeTXT(bookTitle: title, author: author, chapters: exportChapters)
        case .epub:
            data = makeEPUB(
                bookTitle: title,
                author: author,
                chapters: exportChapters,
                coverData: coverData,
                coverMediaType: coverMediaType
            )
        }

        return ReaderExportDocument(
            data: data,
            suggestedFilename: "\(baseName).\(format.fileExtension)",
            contentType: format.contentType
        )
    }

    static func makeArchive(
        entries: [BookExportArchiveEntry],
        suggestedFilename: String
    ) -> ReaderExportDocument {
        var usedNames = Set<String>()
        let zipEntries = entries.enumerated().map { index, entry in
            let fileName = uniqueArchiveName(
                preferredName: entry.filename,
                fallbackName: "book-\(index + 1).txt",
                usedNames: &usedNames
            )
            return StoredZip.Entry(name: fileName, data: entry.data)
        }
        return ReaderExportDocument(
            data: StoredZip.make(entries: zipEntries),
            suggestedFilename: safeFileName(suggestedFilename.replacingOccurrences(of: ".zip", with: "")) + ".zip",
            contentType: UTType(filenameExtension: "zip") ?? .data
        )
    }

    /// 流式生成 EPUB 2.0 至磁盘；0 个有效章节时不创建目标文件并直接返回 0。
    @discardableResult
    static func writeStreamingEPUB(
        to destinationURL: URL,
        bookTitle: String,
        author: String?,
        chapterCount: Int,
        coverData: Data? = nil,
        chapterProvider: (Int) async throws -> BookExportChapter?
    ) async throws -> Int {
        try Task.checkCancellation()
        guard chapterCount > 0 else { return 0 }

        let title = cleanTitle(bookTitle, fallback: "未命名书籍")
        let packageID = UUID().uuidString
        var writer: StoredZipWriter?
        var createdDestination = false
        var cover: (data: Data, mediaType: String, fileExtension: String)?
        var chapterTitles: [String] = []

        do {
            for index in 0..<chapterCount {
                try Task.checkCancellation()
                guard let chapter = try await chapterProvider(index) else { continue }
                try Task.checkCancellation()

                let chapterTitle = cleanTitle(chapter.title, fallback: "未命名章节")
                let chapterNumber = chapterTitles.count + 1
                if writer == nil {
                    cover = normalizedCover(coverData)
                    let parentDirectory = destinationURL.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(at: destinationURL)
                    createdDestination = true
                    writer = try StoredZipWriter(url: destinationURL)
                    try writer?.add(name: "mimetype", data: Data("application/epub+zip".utf8))
                    try writer?.add(name: "META-INF/container.xml", data: Data(makeEPUBContainerXML().utf8))
                    if let cover {
                        try writer?.add(name: "OEBPS/cover.\(cover.fileExtension)", data: cover.data)
                    }
                }

                try autoreleasepool {
                    let xhtml = makeEPUBChapterXHTML(title: chapterTitle, content: chapter.content)
                    try writer?.add(name: "OEBPS/chapter\(chapterNumber).xhtml", data: Data(xhtml.utf8))
                }
                chapterTitles.append(chapterTitle)
            }

            guard !chapterTitles.isEmpty, writer != nil else {
                writer = nil
                if createdDestination {
                    try? FileManager.default.removeItem(at: destinationURL)
                }
                return 0
            }
            try Task.checkCancellation()
            let opf = makeEPUBPackageOPF(
                packageID: packageID,
                title: title,
                author: author,
                chapterCount: chapterTitles.count,
                cover: cover
            )
            let ncx = makeEPUBTocNCX(
                packageID: packageID,
                title: title,
                chapterTitles: chapterTitles
            )
            try writer?.add(name: "OEBPS/content.opf", data: Data(opf.utf8))
            try writer?.add(name: "OEBPS/toc.ncx", data: Data(ncx.utf8))
            try writer?.finish()
            writer = nil
            return chapterTitles.count
        } catch {
            writer = nil
            if createdDestination {
                try? FileManager.default.removeItem(at: destinationURL)
            }
            throw error
        }
    }

    private static func makeTXT(
        bookTitle: String,
        author: String?,
        chapters: [BookExportChapter]
    ) -> Data {
        var lines = [bookTitle]
        if let author = author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            lines.append("作者：\(author)")
        }
        lines.append("")
        for chapter in chapters {
            lines.append(cleanTitle(chapter.title, fallback: "未命名章节"))
            lines.append("")
            lines.append(chapter.content)
            lines.append("")
        }
        return lines.joined(separator: "\n").data(using: .utf8) ?? Data()
    }

    private static func makeEPUB(
        bookTitle: String,
        author: String?,
        chapters: [BookExportChapter],
        coverData: Data?,
        coverMediaType: String?
    ) -> Data {
        let packageID = UUID().uuidString
        // 使用实际图片格式，错误页或伪造的 Content-Type 不能进入 EPUB 清单。
        let cover = normalizedCover(coverData)
        let chapterTitles = chapters.map { cleanTitle($0.title, fallback: "未命名章节") }

        var entries = [
            StoredZip.Entry(name: "mimetype", data: Data("application/epub+zip".utf8)),
            StoredZip.Entry(
                name: "META-INF/container.xml",
                data: Data(makeEPUBContainerXML().utf8)
            ),
            StoredZip.Entry(
                name: "OEBPS/content.opf",
                data: Data(makeEPUBPackageOPF(
                    packageID: packageID,
                    title: bookTitle,
                    author: author,
                    chapterCount: chapters.count,
                    cover: cover
                ).utf8)
            ),
            StoredZip.Entry(
                name: "OEBPS/toc.ncx",
                data: Data(makeEPUBTocNCX(
                    packageID: packageID,
                    title: bookTitle,
                    chapterTitles: chapterTitles
                ).utf8)
            )
        ]
        if let cover {
            entries.append(
                StoredZip.Entry(
                    name: "OEBPS/cover.\(cover.fileExtension)",
                    data: cover.data
                )
            )
        }
        for (index, chapter) in chapters.enumerated() {
            entries.append(
                StoredZip.Entry(
                    name: "OEBPS/chapter\(index + 1).xhtml",
                    data: Data(makeEPUBChapterXHTML(
                        title: chapterTitles[index],
                        content: chapter.content
                    ).utf8)
                )
            )
        }
        return StoredZip.make(entries: entries)
    }

    private static func makeEPUBContainerXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
    }

    private static func makeEPUBPackageOPF(
        packageID: String,
        title: String,
        author: String?,
        chapterCount: Int,
        cover: (data: Data, mediaType: String, fileExtension: String)?
    ) -> String {
        let safeTitle = escapeXML(title)
        let safeAuthor = escapeXML(author?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "未知作者")
        let coverManifest = cover.map {
            #"    <item id="cover-image" href="cover.\#($0.fileExtension)" media-type="\#($0.mediaType)"/>"#
        } ?? ""
        let coverMeta = cover == nil
            ? ""
            : #"    <meta name="cover" content="cover-image"/>"#
        let manifestItems = (0..<max(0, chapterCount))
            .map { index in
                #"    <item id="chapter\#(index + 1)" href="chapter\#(index + 1).xhtml" media-type="application/xhtml+xml"/>"#
            }
            .joined(separator: "\n")
        let spineItems = (0..<max(0, chapterCount))
            .map { #"    <itemref idref="chapter\#($0 + 1)"/>"# }
            .joined(separator: "\n")

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" unique-identifier="book-id" version="2.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="book-id">urn:uuid:\(packageID)</dc:identifier>
            <dc:title>\(safeTitle)</dc:title>
            <dc:creator>\(safeAuthor)</dc:creator>
            <dc:language>zh-CN</dc:language>
        \(coverMeta)
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        \(coverManifest)
        \(manifestItems)
          </manifest>
          <spine toc="ncx">
        \(spineItems)
          </spine>
        </package>
        """
    }

    private static func makeEPUBTocNCX(
        packageID: String,
        title: String,
        chapterTitles: [String]
    ) -> String {
        let safeTitle = escapeXML(title)
        let navPoints = chapterTitles.enumerated()
            .map { index, chapterTitle in
                let safeChapter = escapeXML(chapterTitle)
                return """
                    <navPoint id="chapter\(index + 1)" playOrder="\(index + 1)">
                      <navLabel><text>\(safeChapter)</text></navLabel>
                      <content src="chapter\(index + 1).xhtml"/>
                    </navPoint>
                """
            }
            .joined(separator: "\n")

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head><meta name="dtb:uid" content="urn:uuid:\(packageID)"/></head>
          <docTitle><text>\(safeTitle)</text></docTitle>
          <navMap>
        \(navPoints)
          </navMap>
        </ncx>
        """
    }

    private static func makeEPUBChapterXHTML(title: String, content: String) -> String {
        let safeChapter = escapeXML(title)
        let paragraphs = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "<p>\(escapeXML($0))</p>" }
            .joined(separator: "\n")

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN">
          <head>
            <title>\(safeChapter)</title>
            <meta http-equiv="Content-Type" content="text/html; charset=utf-8"/>
            <style type="text/css">body { line-height: 1.8; } p { margin: 0 0 1em; text-indent: 2em; }</style>
          </head>
          <body>
            <h1>\(safeChapter)</h1>
            \(paragraphs)
          </body>
        </html>
        """
    }

    private static func cleanTitle(_ value: String, fallback: String) -> String {
        let trimmed = LANOPDSCatalog.xmlCharacters(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func safeFileName(_ value: String) -> String {
        LANOPDSCatalog.safeFileName(value)
    }

    private static func uniqueArchiveName(
        preferredName: String,
        fallbackName: String,
        usedNames: inout Set<String>
    ) -> String {
        let trimmed = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? fallbackName : trimmed
        let parts = candidate.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let base: String
        let ext: String
        if parts.count > 1, let last = parts.last, !last.isEmpty {
            ext = last
            base = parts.dropLast().joined(separator: ".").nonEmpty ?? "book"
        } else {
            base = candidate.nonEmpty ?? "book"
            ext = "txt"
        }
        let safeBase = safeFileName(base)
        var name = "\(safeBase).\(ext)"
        var suffix = 2
        while usedNames.contains(name) {
            name = "\(safeBase)-\(suffix).\(ext)"
            suffix += 1
        }
        usedNames.insert(name)
        return name
    }

    private static func escapeXML(_ value: String) -> String {
        LANOPDSCatalog.escapeXML(value)
    }

    private static func normalizedCover(_ data: Data?) -> (data: Data, mediaType: String, fileExtension: String)? {
        guard let data, !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let type = CGImageSourceGetType(source) as String? else { return nil }
        switch type {
        case UTType.png.identifier: return (data, "image/png", "png")
        case UTType.jpeg.identifier: return (data, "image/jpeg", "jpg")
        case UTType.gif.identifier: return (data, "image/gif", "gif")
        default:
            // EPUB 2 的非核心图片格式先转成 PNG，保留可解码的 WebP/HEIF 封面。
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return (output as Data, "image/png", "png")
        }
    }
}

private enum StoredZip {
    struct Entry {
        let name: String
        let data: Data
    }

    private struct CentralDirectoryEntry {
        let nameData: Data
        let crc: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
        let flags: UInt16
    }

    static func make(entries: [Entry]) -> Data {
        var output = Data()
        var centralEntries: [CentralDirectoryEntry] = []
        var centralDirectoryBytes: Int64 = 0
        let maxArchiveBytes = LocalBookArchive.maximumArchiveBytes

        for entry in entries {
            guard centralEntries.count < Int(UInt16.max) else { break }
            let nameData = Data(entry.name.utf8)
            guard nameData.count <= Int(UInt16.max),
                  Int64(entry.data.count) <= Int64(UInt32.max) else {
                continue
            }
            let localEntryBytes = Int64(30 + nameData.count + entry.data.count)
            let centralEntryBytes = Int64(46 + nameData.count)
            let projectedTotal = Int64(output.count) + localEntryBytes + centralDirectoryBytes + centralEntryBytes + 22
            guard projectedTotal <= Int64(UInt32.max),
                  projectedTotal < maxArchiveBytes else {
                break
            }

            let crc = StreamingCRC32.checksum(entry.data)
            let offset = UInt32(output.count)
            let flags: UInt16 = nameData.contains(where: { $0 >= 0x80 }) ? 0x0800 : 0

            output.appendUInt32LE(0x04034b50)
            output.appendUInt16LE(20)
            output.appendUInt16LE(flags)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt32LE(crc)
            output.appendUInt32LE(UInt32(entry.data.count))
            output.appendUInt32LE(UInt32(entry.data.count))
            output.appendUInt16LE(UInt16(nameData.count))
            output.appendUInt16LE(0)
            output.append(nameData)
            output.append(entry.data)

            centralEntries.append(CentralDirectoryEntry(
                nameData: nameData,
                crc: crc,
                size: UInt32(entry.data.count),
                localHeaderOffset: offset,
                flags: flags
            ))
            centralDirectoryBytes += centralEntryBytes
        }

        let centralDirectoryOffset = UInt32(output.count)
        for entry in centralEntries {
            output.appendUInt32LE(0x02014b50)
            output.appendUInt16LE(20)
            output.appendUInt16LE(20)
            output.appendUInt16LE(entry.flags)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt32LE(entry.crc)
            output.appendUInt32LE(entry.size)
            output.appendUInt32LE(entry.size)
            output.appendUInt16LE(UInt16(entry.nameData.count))
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt32LE(0)
            output.appendUInt32LE(entry.localHeaderOffset)
            output.append(entry.nameData)
        }

        let centralDirectorySize = UInt32(output.count) - centralDirectoryOffset
        output.appendUInt32LE(0x06054b50)
        output.appendUInt16LE(0)
        output.appendUInt16LE(0)
        output.appendUInt16LE(UInt16(centralEntries.count))
        output.appendUInt16LE(UInt16(centralEntries.count))
        output.appendUInt32LE(centralDirectorySize)
        output.appendUInt32LE(centralDirectoryOffset)
        output.appendUInt16LE(0)
        return output
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xff))
        append(UInt8((value >> 8) & 0xff))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xff))
        append(UInt8((value >> 8) & 0xff))
        append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 24) & 0xff))
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
