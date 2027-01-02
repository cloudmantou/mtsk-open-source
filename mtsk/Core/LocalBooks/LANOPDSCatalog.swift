//
//  LANOPDSCatalog.swift
//  mtsk
//
//  纯 Foundation 的 OPDS 1.2 目录、OpenSearch 与下载响应头构造器（只读共享，不读写阅读进度）。
//

import Foundation

enum LANOPDSCatalog {
    static let navigationLinkMIME = "application/atom+xml;profile=opds-catalog;kind=navigation"
    static let acquisitionLinkMIME = "application/atom+xml;profile=opds-catalog;kind=acquisition"
    static let openSearchMIME = "application/opensearchdescription+xml"

    enum Format: String, CaseIterable, Equatable, Sendable {
        case epub
        case txt
        case pdf

        var fileExtension: String { rawValue }

        /// KOReader 等 OPDS 客户端按精确字符串匹配链接类型；TXT 必须不带 charset 参数。
        var opdsLinkMIME: String {
            switch self {
            case .epub: return "application/epub+zip"
            case .txt: return "text/plain"
            case .pdf: return "application/pdf"
            }
        }

        var downloadContentType: String {
            switch self {
            case .epub: return "application/epub+zip"
            case .txt: return "text/plain; charset=utf-8"
            case .pdf: return "application/pdf"
            }
        }

        static func format(forExtension ext: String) -> Format? {
            Format(rawValue: ext.lowercased())
        }
    }

    struct Shelf: Equatable, Sendable {
        let id: String
        let slug: String
        let name: String
        let bookCount: Int

        init(id: String, slug: String, name: String, bookCount: Int) {
            self.id = id
            self.slug = slug
            self.name = name
            self.bookCount = max(0, bookCount)
        }
    }

    struct BookEntry: Equatable, Sendable {
        let publicID: String
        let title: String
        let author: String
        let format: Format
        let updatedAt: Date
        let summary: String?
        let hasCover: Bool
        let coverMIME: String?
        let fileSizeBytes: Int64?

        init(
            publicID: String,
            title: String,
            author: String,
            format: Format,
            updatedAt: Date,
            summary: String? = nil,
            hasCover: Bool = false,
            coverMIME: String? = nil,
            fileSizeBytes: Int64? = nil
        ) {
            self.publicID = publicID
            self.title = title
            self.author = author
            self.format = format
            self.updatedAt = updatedAt
            self.summary = summary
            self.hasCover = hasCover
            self.coverMIME = coverMIME
            self.fileSizeBytes = fileSizeBytes
        }
    }

    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)
    private static let rfc5987Punctuation: Set<UInt8> = Set("!#$&+-.^_`|~".utf8)
    private static let rfc3986Punctuation: Set<UInt8> = Set("-._~".utf8)

    /// XML 1.0 Char 规则；保留 0x09、0x0A、0x0D、BMP 合法区段与非 BMP 字符。
    static func xmlCharacters(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter { scalar in
            let code = scalar.value
            return code == 0x09 || code == 0x0A || code == 0x0D
                || (0x20...0xD7FF).contains(code)
                || (0xE000...0xFFFD).contains(code)
                || (0x10000...0x10FFFF).contains(code)
        }))
    }

    static func escapeXML(_ value: String) -> String {
        xmlCharacters(value)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    static func safeFileName(_ value: String, fallback: String = "reader-export") -> String {
        let stripped = String(String.UnicodeScalarView(value.unicodeScalars.filter { scalar in
            let code = scalar.value
            return code >= 0x20 && code != 0x7F
        }))
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let replaced = stripped.components(separatedBy: invalid).joined(separator: "-")
        let trimmed = trimDotsAndWhitespace(replaced)
        guard !trimmed.isEmpty else { return fallback }
        let truncated = trimDotsAndWhitespace(String(trimmed.prefix(80)))
        return truncated.isEmpty ? fallback : truncated
    }

    private static func trimDotsAndWhitespace(_ value: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        return value.trimmingCharacters(in: trimSet)
    }

    static func contentDisposition(title: String, fileExtension: String) -> String {
        let ext = String(String.UnicodeScalarView(fileExtension.lowercased().unicodeScalars.filter { scalar in
            scalar.value < 0x80 && isASCIIAlphaNumeric(UInt8(scalar.value))
        }))
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        let base = safeFileName(title, fallback: "book")

        let asciiFiltered = String(String.UnicodeScalarView(base.unicodeScalars.filter { scalar in
            let code = scalar.value
            guard (0x20...0x7E).contains(code) else { return false }
            return code != 0x22 && code != 0x5C && code != 0x3B && code != 0x2F
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        let hasASCIIAlphaNumeric = asciiFiltered.utf8.contains { isASCIIAlphaNumeric($0) }
        let asciiBase = hasASCIIAlphaNumeric ? asciiFiltered : "book"

        let encodedUTF8 = percentEncode(base + suffix) { byte in
            isASCIIAlphaNumeric(byte) || rfc5987Punctuation.contains(byte)
        }
        return "attachment; filename=\"\(asciiBase)\(suffix)\"; filename*=UTF-8''\(encodedUTF8)"
    }

    static func shelfSlug(for shelfID: String) -> String {
        if shelfID == "primary" {
            return "primary"
        }
        if shelfID.hasPrefix("custom:") {
            let suffix = shelfID.dropFirst("custom:".count)
            let isSafe = !suffix.isEmpty && suffix.utf8.allSatisfy { byte in
                isASCIIAlphaNumeric(byte) || byte == 0x2D || byte == 0x5F
            }
            if isSafe {
                return "custom-\(suffix)"
            }
        }
        let encoded = Data(shelfID.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "s-\(encoded)"
    }

    static func percentEncodeQueryValue(_ value: String) -> String {
        percentEncode(value) { byte in
            isASCIIAlphaNumeric(byte) || rfc3986Punctuation.contains(byte)
        }
    }

    static func formatRFC3339(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        if let utc = TimeZone(secondsFromGMT: 0) {
            calendar.timeZone = utc
        }
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = zeroPad(components.year ?? 1970, width: 4)
        let month = zeroPad(components.month ?? 1, width: 2)
        let day = zeroPad(components.day ?? 1, width: 2)
        let hour = zeroPad(components.hour ?? 0, width: 2)
        let minute = zeroPad(components.minute ?? 0, width: 2)
        let second = zeroPad(components.second ?? 0, width: 2)
        return "\(year)-\(month)-\(day)T\(hour):\(minute):\(second)Z"
    }

    static func navigationFeed(shelves: [Shelf], totalBookCount: Int, updatedAt: Date) -> String {
        let timestamp = formatRFC3339(updatedAt)
        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<feed xmlns="http://www.w3.org/2005/Atom" xmlns:opds="http://opds-spec.org/2010/catalog">"#,
            "  <id>urn:mtsk:opds:root</id>",
            "  <title>红笺墨语 · 局域网书库</title>",
            "  <updated>\(timestamp)</updated>",
            "  <author><name>红笺墨语</name></author>",
            #"  <link rel="self" href="/opds" type="\#(escapeXML(navigationLinkMIME))"/>"#,
            #"  <link rel="start" href="/opds" type="\#(escapeXML(navigationLinkMIME))"/>"#,
            #"  <link rel="search" href="/opds/opensearch.xml" type="\#(escapeXML(openSearchMIME))"/>"#,
            "  <entry>",
            "    <id>urn:mtsk:opds:all</id>",
            "    <title>全部书籍</title>",
            "    <updated>\(timestamp)</updated>",
            #"    <content type="text">共 \#(max(0, totalBookCount)) 本</content>"#,
            #"    <link rel="subsection" href="/opds/all" type="\#(escapeXML(acquisitionLinkMIME))"/>"#,
            "  </entry>"
        ]
        for shelf in shelves {
            let safeSlug = escapeXML(shelf.slug)
            let safeName = escapeXML(cleanOrFallback(shelf.name, fallback: "未命名书架"))
            lines.append(contentsOf: [
                "  <entry>",
                "    <id>urn:mtsk:opds:shelf:\(safeSlug)</id>",
                "    <title>\(safeName)</title>",
                "    <updated>\(timestamp)</updated>",
                #"    <content type="text">共 \#(max(0, shelf.bookCount)) 本</content>"#,
                #"    <link rel="subsection" href="/opds/shelf/\#(safeSlug)" type="\#(escapeXML(acquisitionLinkMIME))"/>"#,
                "  </entry>"
            ])
        }
        lines.append("</feed>")
        return lines.joined(separator: "\n")
    }

    static func acquisitionFeed(
        id: String,
        title: String,
        selfHref: String,
        entries: [BookEntry],
        updatedAt: Date
    ) -> String {
        let timestamp = formatRFC3339(updatedAt)
        let displayTitle = cleanOrFallback(title, fallback: "书架")
        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opds="http://opds-spec.org/2010/catalog">"#,
            "  <id>\(escapeXML(id))</id>",
            "  <title>\(escapeXML(displayTitle))</title>",
            "  <updated>\(timestamp)</updated>",
            "  <author><name>红笺墨语</name></author>",
            #"  <link rel="self" href="\#(escapeXML(selfHref))" type="\#(escapeXML(acquisitionLinkMIME))"/>"#,
            #"  <link rel="start" href="/opds" type="\#(escapeXML(navigationLinkMIME))"/>"#,
            #"  <link rel="up" href="/opds" type="\#(escapeXML(navigationLinkMIME))"/>"#,
            #"  <link rel="search" href="/opds/opensearch.xml" type="\#(escapeXML(openSearchMIME))"/>"#
        ]
        for entry in entries {
            let encodedID = escapeXML(percentEncodeQueryValue(entry.publicID))
            let displayTitle = escapeXML(cleanOrFallback(entry.title, fallback: "未命名书籍"))
            let entryUpdated = formatRFC3339(entry.updatedAt)
            lines.append(contentsOf: [
                "  <entry>",
                "    <id>urn:mtsk:book:\(escapeXML(entry.publicID))</id>",
                "    <title>\(displayTitle)</title>",
                "    <updated>\(entryUpdated)</updated>"
            ])
            let cleanedAuthor = xmlCharacters(entry.author).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedAuthor.isEmpty {
                lines.append("    <author><name>\(escapeXML(cleanedAuthor))</name></author>")
            }
            if let summary = entry.summary {
                let cleanedSummary = xmlCharacters(summary).trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanedSummary.isEmpty {
                    lines.append(#"    <summary type="text">\#(escapeXML(cleanedSummary))</summary>"#)
                }
            }
            if entry.hasCover {
                let coverTypeAttr: String
                if let mime = entry.coverMIME?.trimmingCharacters(in: .whitespacesAndNewlines), !mime.isEmpty {
                    coverTypeAttr = #" type="\#(escapeXML(mime))""#
                } else {
                    coverTypeAttr = ""
                }
                lines.append(#"    <link rel="http://opds-spec.org/image" href="/api/v1/cover/\#(encodedID)"\#(coverTypeAttr)/>"#)
                lines.append(#"    <link rel="http://opds-spec.org/image/thumbnail" href="/api/v1/cover/\#(encodedID)"\#(coverTypeAttr)/>"#)
            }
            let lengthAttr: String
            if let size = entry.fileSizeBytes, size > 0 {
                lengthAttr = #" length="\#(size)""#
            } else {
                lengthAttr = ""
            }
            lines.append(#"    <link rel="http://opds-spec.org/acquisition" href="/opds/download/\#(encodedID).\#(entry.format.fileExtension)" type="\#(escapeXML(entry.format.opdsLinkMIME))"\#(lengthAttr)/>"#)
            lines.append("  </entry>")
        }
        lines.append("</feed>")
        return lines.joined(separator: "\n")
    }

    static func openSearchDescription() -> String {
        [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">"#,
            "  <ShortName>红笺墨语</ShortName>",
            "  <Description>搜索共享书架中的书名或作者</Description>",
            "  <InputEncoding>UTF-8</InputEncoding>",
            "  <OutputEncoding>UTF-8</OutputEncoding>",
            #"  <Url type="\#(escapeXML(acquisitionLinkMIME))" template="/opds/search?q={searchTerms}"/>"#,
            "</OpenSearchDescription>"
        ].joined(separator: "\n")
    }

    private static func cleanOrFallback(_ value: String, fallback: String) -> String {
        let cleaned = xmlCharacters(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
    }

    private static func isASCIIAlphaNumeric(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private static func percentEncode(_ value: String, isUnreserved: (UInt8) -> Bool) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            if isUnreserved(byte) {
                bytes.append(byte)
            } else {
                bytes.append(0x25) // '%'
                bytes.append(hexDigits[Int(byte >> 4)])
                bytes.append(hexDigits[Int(byte & 0x0F)])
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func zeroPad(_ value: Int, width: Int) -> String {
        let digits = String(max(0, value))
        guard digits.count < width else { return digits }
        return String(repeating: "0", count: width - digits.count) + digits
    }
}
