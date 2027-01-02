import Foundation
import XCTest
@testable import mtsk

final class LANOPDSCatalogTests: XCTestCase {
    func testXMLCharactersAndEscapeXMLSanitizeControlCharsAndEntities() {
        let raw = "A\u{0000}\u{0008}\u{000B}\u{000C}\u{001F}\t\n\r😀\u{FFFE}\u{FFFF}<&>\"'"
        let cleaned = LANOPDSCatalog.xmlCharacters(raw)
        XCTAssertEqual(cleaned, "A\t\n\r😀<&>\"'")

        let escaped = LANOPDSCatalog.escapeXML(raw)
        XCTAssertEqual(escaped, "A\t\n\r😀&lt;&amp;&gt;&quot;&apos;")
        XCTAssertFalse(escaped.unicodeScalars.contains { $0.value == 0x00 || $0.value == 0x08 || $0.value == 0x0B || $0.value == 0x0C || $0.value == 0x1F })
        XCTAssertFalse(escaped.unicodeScalars.contains { $0.value == 0xFFFE || $0.value == 0xFFFF })
    }

    func testFormatAndMIMEMappingsMatchKOReaderContract() {
        XCTAssertEqual(LANOPDSCatalog.Format.epub.fileExtension, "epub")
        XCTAssertEqual(LANOPDSCatalog.Format.epub.opdsLinkMIME, "application/epub+zip")
        XCTAssertEqual(LANOPDSCatalog.Format.epub.downloadContentType, "application/epub+zip")

        XCTAssertEqual(LANOPDSCatalog.Format.txt.fileExtension, "txt")
        XCTAssertEqual(LANOPDSCatalog.Format.txt.opdsLinkMIME, "text/plain")
        XCTAssertEqual(LANOPDSCatalog.Format.txt.downloadContentType, "text/plain; charset=utf-8")

        XCTAssertEqual(LANOPDSCatalog.Format.pdf.fileExtension, "pdf")
        XCTAssertEqual(LANOPDSCatalog.Format.pdf.opdsLinkMIME, "application/pdf")
        XCTAssertEqual(LANOPDSCatalog.Format.pdf.downloadContentType, "application/pdf")

        for format in LANOPDSCatalog.Format.allCases {
            XCTAssertNotEqual(format.opdsLinkMIME, "application/octet-stream")
            XCTAssertNotEqual(format.downloadContentType, "application/octet-stream")
        }

        XCTAssertEqual(LANOPDSCatalog.Format.format(forExtension: "EPUB"), .epub)
        XCTAssertEqual(LANOPDSCatalog.Format.format(forExtension: "Txt"), .txt)
        XCTAssertEqual(LANOPDSCatalog.Format.format(forExtension: "pDf"), .pdf)
        XCTAssertNil(LANOPDSCatalog.Format.format(forExtension: "mobi"))
        XCTAssertNil(LANOPDSCatalog.Format.format(forExtension: ""))
        XCTAssertNil(LANOPDSCatalog.Format.format(forExtension: ".epub"))
    }

    func testSafeFileNameStripsControlsInvalidCharsLeadingAndTrailingDotsAndTruncates() {
        XCTAssertEqual(LANOPDSCatalog.safeFileName("  ..a\r\nb\0\u{007F}/\\?%*|\"<>:c..  "), "ab----------c")
        XCTAssertEqual(LANOPDSCatalog.safeFileName("书名 Vol.1 ... . "), "书名 Vol.1")
        XCTAssertEqual(LANOPDSCatalog.safeFileName("   ...   "), "reader-export")
        XCTAssertEqual(LANOPDSCatalog.safeFileName("", fallback: "book"), "book")

        let longTitle = String(repeating: "书", count: 120)
        XCTAssertEqual(LANOPDSCatalog.safeFileName(longTitle).count, 80)

        let truncatedTrailingDot = String(repeating: "a", count: 78) + ". .b"
        XCTAssertEqual(LANOPDSCatalog.safeFileName(truncatedTrailingDot), String(repeating: "a", count: 78))
    }

    func testContentDispositionEncodesChineseAndBlocksHeaderInjection() {
        let chinese = LANOPDSCatalog.contentDisposition(title: "红笺墨语", fileExtension: "epub")
        XCTAssertEqual(
            chinese,
            "attachment; filename=\"book.epub\"; filename*=UTF-8''%E7%BA%A2%E7%AC%BA%E5%A2%A8%E8%AF%AD.epub"
        )

        let injected = LANOPDSCatalog.contentDisposition(
            title: "Evil\r\nSet-Cookie: a=b\";\\/\0name",
            fileExtension: "TXT\r\nX-Test:1"
        )
        XCTAssertFalse(injected.contains("\r"))
        XCTAssertFalse(injected.contains("\n"))
        XCTAssertFalse(injected.contains("\0"))
        XCTAssertEqual(injected.filter { $0 == "\"" }.count, 2)
        XCTAssertTrue(injected.hasPrefix("attachment; filename=\""))
        XCTAssertTrue(injected.contains("; filename*=UTF-8''"))
        XCTAssertTrue(injected.contains(".txtxtest1"))

        let punctuationOnly = LANOPDSCatalog.contentDisposition(title: "---", fileExtension: "pdf")
        XCTAssertTrue(punctuationOnly.hasPrefix("attachment; filename=\"book.pdf\";"))

        let attrChars = LANOPDSCatalog.contentDisposition(title: "A!#$&+-.^_`~ ();'", fileExtension: "txt")
        XCTAssertEqual(
            attrChars,
            "attachment; filename=\"A!#$&+-.^_`~ ()'.txt\"; filename*=UTF-8''A!#$&+-.^_`~%20%28%29%3B%27.txt"
        )

        let sanitizedPipeAndPercent = LANOPDSCatalog.contentDisposition(title: "A|B%C", fileExtension: "txt")
        XCTAssertEqual(
            sanitizedPipeAndPercent,
            "attachment; filename=\"A-B-C.txt\"; filename*=UTF-8''A-B-C.txt"
        )
    }

    func testShelfSlugAndPercentEncodeQueryValue() {
        XCTAssertEqual(LANOPDSCatalog.shelfSlug(for: "primary"), "primary")
        XCTAssertEqual(LANOPDSCatalog.shelfSlug(for: "custom:sci_fi-01"), "custom-sci_fi-01")

        let emptyCustom = LANOPDSCatalog.shelfSlug(for: "custom:")
        XCTAssertTrue(emptyCustom.hasPrefix("s-"))
        XCTAssertFalse(emptyCustom.contains("="))
        XCTAssertFalse(emptyCustom.contains("+"))
        XCTAssertFalse(emptyCustom.contains("/"))

        let unicodeShelf = LANOPDSCatalog.shelfSlug(for: "custom:书架+a/b=c")
        XCTAssertTrue(unicodeShelf.hasPrefix("s-"))
        XCTAssertFalse(unicodeShelf.contains("="))
        XCTAssertFalse(unicodeShelf.contains("+"))
        XCTAssertFalse(unicodeShelf.contains("/"))

        XCTAssertEqual(LANOPDSCatalog.percentEncodeQueryValue("AZaz09-._~"), "AZaz09-._~")
        XCTAssertEqual(LANOPDSCatalog.percentEncodeQueryValue("红笺 & +"), "%E7%BA%A2%E7%AC%BA%20%26%20%2B")
    }

    func testFormatRFC3339OutputsUTC() {
        XCTAssertEqual(LANOPDSCatalog.formatRFC3339(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00Z")
        // 2026-05-10T08:05:09Z
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 5, day: 10, hour: 8, minute: 5, second: 9))!
        XCTAssertEqual(LANOPDSCatalog.formatRFC3339(date), "2026-05-10T08:05:09Z")
    }

    func testNavigationFeedContainsRootAllAndShelves() {
        let updated = Date(timeIntervalSince1970: 1_700_000_000)
        let shelves = [
            LANOPDSCatalog.Shelf(id: "primary", slug: "primary", name: "默认书架", bookCount: 3),
            LANOPDSCatalog.Shelf(id: "custom:fav", slug: "custom-fav", name: "珍藏<&>", bookCount: 1)
        ]
        let xml = LANOPDSCatalog.navigationFeed(shelves: shelves, totalBookCount: 4, updatedAt: updated)

        XCTAssertTrue(xml.contains(#"xmlns="http://www.w3.org/2005/Atom""#))
        XCTAssertTrue(xml.contains(#"xmlns:opds="http://opds-spec.org/2010/catalog""#))
        XCTAssertTrue(xml.contains("<id>urn:mtsk:opds:root</id>"))
        XCTAssertTrue(xml.contains("<title>红笺墨语 · 局域网书库</title>"))
        XCTAssertTrue(xml.contains("<author><name>红笺墨语</name></author>"))
        XCTAssertTrue(xml.contains(#"<link rel="self" href="/opds" type="application/atom+xml;profile=opds-catalog;kind=navigation"/>"#))
        XCTAssertTrue(xml.contains(#"<link rel="start" href="/opds" type="application/atom+xml;profile=opds-catalog;kind=navigation"/>"#))
        XCTAssertTrue(xml.contains(#"<link rel="search" href="/opds/opensearch.xml" type="application/opensearchdescription+xml"/>"#))

        let allRange = xml.range(of: #"href="/opds/all""#)
        let primaryRange = xml.range(of: #"href="/opds/shelf/primary""#)
        let customRange = xml.range(of: #"href="/opds/shelf/custom-fav""#)
        XCTAssertNotNil(allRange)
        XCTAssertNotNil(primaryRange)
        XCTAssertNotNil(customRange)
        if let allRange, let primaryRange, let customRange {
            XCTAssertLessThan(allRange.lowerBound, primaryRange.lowerBound)
            XCTAssertLessThan(primaryRange.lowerBound, customRange.lowerBound)
        }
        XCTAssertTrue(xml.contains("<title>全部书籍</title>"))
        XCTAssertTrue(xml.contains("<title>珍藏&lt;&amp;&gt;</title>"))
        XCTAssertTrue(xml.contains(#"rel="subsection" href="/opds/all" type="application/atom+xml;profile=opds-catalog;kind=acquisition""#))
        XCTAssertTrue(xml.contains(#"rel="subsection" href="/opds/shelf/custom-fav" type="application/atom+xml;profile=opds-catalog;kind=acquisition""#))
        XCTAssertTrue(xml.hasSuffix("</feed>"))

        let negativeShelf = LANOPDSCatalog.Shelf(id: "custom:neg", slug: "custom-neg", name: "  \u{0000} ", bookCount: -5)
        XCTAssertEqual(negativeShelf.bookCount, 0)
        let clampedXML = LANOPDSCatalog.navigationFeed(shelves: [negativeShelf], totalBookCount: -9, updatedAt: updated)
        XCTAssertTrue(clampedXML.contains(#"<content type="text">共 0 本</content>"#))
        XCTAssertFalse(clampedXML.contains("共 -"))
        XCTAssertTrue(clampedXML.contains("<title>未命名书架</title>"))
    }

    func testAcquisitionFeedCoversWithAndWithoutCoverAndLength() {
        let updated = Date(timeIntervalSince1970: 1_700_000_000)
        let withCover = LANOPDSCatalog.BookEntry(
            publicID: "book-1",
            title: "红笺<传>\u{000B}",
            author: "张三",
            format: .txt,
            updatedAt: updated,
            summary: "简介 & 备注",
            hasCover: true,
            coverMIME: "image/jpeg",
            fileSizeBytes: 2048
        )
        let withoutCover = LANOPDSCatalog.BookEntry(
            publicID: "book-2",
            title: "  \u{0008} ",
            author: "",
            format: .pdf,
            updatedAt: updated,
            summary: nil,
            hasCover: false,
            coverMIME: nil,
            fileSizeBytes: 0
        )

        let xml = LANOPDSCatalog.acquisitionFeed(
            id: "urn:mtsk:opds:all",
            title: "全部书籍",
            selfHref: "/opds/all",
            entries: [withCover, withoutCover],
            updatedAt: updated
        )

        XCTAssertTrue(xml.contains(#"xmlns:dc="http://purl.org/dc/elements/1.1/""#))
        XCTAssertTrue(xml.contains(#"<link rel="up" href="/opds" type="application/atom+xml;profile=opds-catalog;kind=navigation"/>"#))
        XCTAssertTrue(xml.contains("<id>urn:mtsk:book:book-1</id>"))
        XCTAssertTrue(xml.contains("<title>红笺&lt;传&gt;</title>"))
        XCTAssertTrue(xml.contains("<author><name>张三</name></author>"))
        XCTAssertTrue(xml.contains(#"<summary type="text">简介 &amp; 备注</summary>"#))
        XCTAssertTrue(xml.contains(#"<link rel="http://opds-spec.org/image" href="/api/v1/cover/book-1" type="image/jpeg"/>"#))
        XCTAssertTrue(xml.contains(#"<link rel="http://opds-spec.org/image/thumbnail" href="/api/v1/cover/book-1" type="image/jpeg"/>"#))
        XCTAssertTrue(xml.contains(#"<link rel="http://opds-spec.org/acquisition" href="/opds/download/book-1.txt" type="text/plain" length="2048"/>"#))
        XCTAssertTrue(xml.contains(#"length="2048""#))
        XCTAssertFalse(xml.contains("text/plain; charset"))

        let blankFeedTitleXML = LANOPDSCatalog.acquisitionFeed(
            id: "urn:mtsk:opds:empty",
            title: "  \u{0000} ",
            selfHref: "/opds/empty",
            entries: [],
            updatedAt: updated
        )
        XCTAssertTrue(blankFeedTitleXML.contains("<title>书架</title>"))

        XCTAssertTrue(xml.contains("<id>urn:mtsk:book:book-2</id>"))
        XCTAssertTrue(xml.contains("<title>未命名书籍</title>"))
        XCTAssertFalse(xml.contains("/api/v1/cover/book-2"))
        XCTAssertTrue(xml.contains(#"<link rel="http://opds-spec.org/acquisition" href="/opds/download/book-2.pdf" type="application/pdf"/>"#))
        XCTAssertFalse(xml.contains(#"length="0""#))
        XCTAssertFalse(xml.unicodeScalars.contains { $0.value == 0x0B || $0.value == 0x08 })
    }

    func testOpenSearchDescriptionMatchesContract() {
        let xml = LANOPDSCatalog.openSearchDescription()
        XCTAssertTrue(xml.contains(#"xmlns="http://a9.com/-/spec/opensearch/1.1/""#))
        XCTAssertTrue(xml.contains("<ShortName>红笺墨语</ShortName>"))
        XCTAssertTrue(xml.contains("<Description>搜索共享书架中的书名或作者</Description>"))
        XCTAssertTrue(xml.contains("<InputEncoding>UTF-8</InputEncoding>"))
        XCTAssertTrue(xml.contains("<OutputEncoding>UTF-8</OutputEncoding>"))
        XCTAssertTrue(xml.contains(#"<Url type="application/atom+xml;profile=opds-catalog;kind=acquisition" template="/opds/search?q={searchTerms}"/>"#))
        XCTAssertTrue(xml.hasSuffix("</OpenSearchDescription>"))
    }
}
