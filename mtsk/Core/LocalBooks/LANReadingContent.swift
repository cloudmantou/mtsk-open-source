import Foundation
import CryptoKit

enum LANReadingError: Error, Equatable {
    case conflict, expired, missing, invalid, unavailable, uncached
}

/// Shared with the book worker so queued writes can be cancelled at commit time.
final class LANReadPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    var active: Bool {
        lock.lock(); defer { lock.unlock() }
        return valid
    }
    func revoke() {
        lock.lock(); defer { lock.unlock() }
        valid = false
    }
    /// Serializes commit against revoke. The guarded operation must stay synchronous.
    func withActive<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        guard valid else { throw LANReadingError.expired }
        return try body()
    }
}

struct LANReadingContent: Sendable {
    let projection: ReaderContentFilter.FilteredTextResult
    let revision: String
    /// Local native coordinates refer to text before filtering; online locators already address displayed text.
    let usesSourceCoordinates: Bool
    var text: String { projection.text }

    static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    static func urlSafe(_ value: String) -> String {
        value.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init(projection: ReaderContentFilter.FilteredTextResult, identity: String, usesSourceCoordinates: Bool = true) {
        self.projection = projection
        self.usesSourceCoordinates = usesSourceCoordinates
        revision = Self.digest(identity + "\n" + projection.text)
    }

    init(text: String, identity: String) {
        self.init(projection: ReaderContentFilter.FilteredTextResult(text: text, anchors: [:]), identity: identity,
                  usesSourceCoordinates: false)
    }

    /// Browser and NSString both address UTF-16 code units. A split surrogate is not a valid anchor.
    private func validated(_ offset: Int) throws -> Int {
        guard offset >= 0, offset <= projection.text.utf16.count,
              String.Index(utf16Offset: offset, in: projection.text).samePosition(in: projection.text.unicodeScalars) != nil else {
            throw LANReadingError.invalid
        }
        return offset
    }

    func nativeOffset(forDisplayOffset offset: Int) throws -> Int {
        let offset = try validated(offset)
        return usesSourceCoordinates ? projection.sourceOffset(forDisplayOffset: offset) : offset
    }

    func displayOffset(forNativeOffset offset: Int) throws -> Int {
        guard offset >= 0 else { throw LANReadingError.invalid }
        if !usesSourceCoordinates { return offset }
        return projection.displayOffset(forSourceOffset: offset)
    }

    func progressFraction(forDisplayOffset offset: Int) -> Double {
        let length = projection.text.utf16.count
        guard length > 0 else { return 0 }
        return min(max(Double(offset) / Double(length), 0), 1)
    }

    /// 将 0...1 章内比例吸附到合法 Unicode 标量边界上的 UTF-16 展示偏移（不切分代理对）。
    func snappedDisplayOffset(forFraction fraction: Double) -> Int {
        let clamped = min(max(fraction, 0), 1)
        let total = projection.text.utf16.count
        guard total > 0, clamped > 0 else { return 0 }
        var candidate = min(total, max(0, Int((Double(total) * clamped).rounded())))
        while candidate > 0,
              String.Index(utf16Offset: candidate, in: projection.text).samePosition(in: projection.text.unicodeScalars) == nil {
            candidate -= 1
        }
        return candidate
    }
}

actor LANPublication {
    let reader: LocalBookPublicationReader
    let book: LocalBook
    private var cached: [Int: LANReadingContent] = [:]
    private var recent: [Int] = []

    init(book: LocalBook, root: URL) {
        self.book = book
        reader = LocalBookPublicationReader(book: book, directoryURL: root.appendingPathComponent(book.id, isDirectory: true))
    }

    func content(at index: Int) async throws -> LANReadingContent {
        guard book.chapters.indices.contains(index) else { throw LANReadingError.invalid }
        if let hit = cached[index] { return hit }
        let mode = book.fanjianMode ?? UserDefaults.standard.integer(forKey: "fanjianZi")
        let transform = ReadAloudTextTransform(rawValue: mode) ?? .original
        let chapter = try await reader.chapter(at: index, transform: transform)
        let scope = ReaderFilterBookScope(sourceID: "local", context: ["bookName": book.title, "author": book.author, "bookUrl": book.id])
        let filter = ReaderContentFilterSnapshot.shared.snapshot
        let title = ReadAloudTextConverter.convert(book.chapters[index].title, mode: transform)
        let result = LocalBookFilteredContentResolver.resolve(text: chapter.text, anchors: chapter.anchors,
            filter: filter.filter.forBook(scope), allowsFilter: true, deduplicatingLeadingTitle: title)
        guard !result.text.isEmpty, result.text.utf8.count <= 4 * 1024 * 1024 else { throw LANReadingError.unavailable }
        let value = LANReadingContent(projection: result,
            identity: "\(book.id)|\(book.importedAt.timeIntervalSince1970)|\(index)|\(chapter.path)|\(mode)|\(filter.revision)")
        cached[index] = value
        recent.append(index)
        if recent.count > 4 { cached.removeValue(forKey: recent.removeFirst()) }
        return value
    }
}
