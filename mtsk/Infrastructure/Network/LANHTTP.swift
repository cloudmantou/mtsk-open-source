import Foundation

/// Same-origin reading routes are isolated from the disk-backed upload routes.
struct LANHTTP: Sendable {
    struct Request: Sendable {
        let method: String
        let route: String
        let queryItems: [String: String]
        let body: Data
        let userAgent: String

        init(
            method: String = "GET",
            route: String,
            queryItems: [String: String] = [:],
            body: Data = Data(),
            userAgent: String = ""
        ) {
            self.method = method
            self.route = route
            self.queryItems = queryItems
            self.body = body
            self.userAgent = userAgent
        }
    }

    struct Response: Sendable {
        enum Payload: Sendable {
            case data(Data)
            case file(url: URL, byteCount: Int64, deleteWhenDone: Bool)
        }

        let status: Int
        let mime: String
        let payload: Payload
        let extraHeaders: [(String, String)]

        var body: Data {
            switch payload {
            case .data(let data):
                return data
            case .file(let url, _, _):
                return (try? Data(contentsOf: url)) ?? Data()
            }
        }

        var contentLength: Int64 {
            switch payload {
            case .data(let data):
                return Int64(data.count)
            case .file(_, let count, _):
                return max(0, count)
            }
        }

        init(_ text: String, mime: String, status: Int = 200, extraHeaders: [(String, String)] = []) {
            self.init(Data(text.utf8), mime: mime + "; charset=utf-8", status: status, extraHeaders: extraHeaders)
        }

        init(_ object: [String: Any], status: Int = 200, extraHeaders: [(String, String)] = []) {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
            self.init(data, mime: "application/json; charset=utf-8", status: status, extraHeaders: extraHeaders)
        }

        init(_ data: Data, mime: String, status: Int = 200, extraHeaders: [(String, String)] = []) {
            self.status = status
            self.mime = mime
            self.payload = .data(data)
            self.extraHeaders = extraHeaders
        }

        init(
            fileURL: URL,
            byteCount: Int64,
            mime: String,
            status: Int = 200,
            deleteWhenDone: Bool = false,
            extraHeaders: [(String, String)] = []
        ) {
            self.status = status
            self.mime = mime
            self.payload = .file(url: fileURL, byteCount: max(0, byteCount), deleteWhenDone: deleteWhenDone)
            self.extraHeaders = extraHeaders
        }

        static func plainText(_ text: String, status: Int = 200, extraHeaders: [(String, String)] = []) -> Self {
            Self(text, mime: "text/plain", status: status, extraHeaders: extraHeaders)
        }

        static func problem(_ code: Int, _ message: String, code errorCode: String? = nil) -> Self {
            var payload = ["error": message]
            if let errorCode { payload["code"] = errorCode }
            return Self(payload, status: code)
        }
    }

    let handle: @Sendable (Request) async -> Response
    static let maxBody = 8192
    // img-src 允许 'self'：封面与漫画页图片来自同源受控接口，不出站；blob/data 供既有对象 URL 流程。
    static let securityHeaders = "Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self'; img-src 'self' blob: data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"

    static let koreaderPluginPath = "/koreader/hjmy.koplugin.zip"

    static func isAllowedKOReaderClientHeader(_ rawValue: String?) -> Bool {
        guard let raw = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.utf8.count <= 64 else {
            return false
        }
        let lower = raw.lowercased()
        guard lower == "koreader" || lower.hasPrefix("koreader/") else {
            return false
        }
        return raw.unicodeScalars.allSatisfy { scalar in
            let code = scalar.value
            return (0x30...0x39).contains(code)
                || (0x41...0x5A).contains(code)
                || (0x61...0x7A).contains(code)
                || code == 0x2F || code == 0x2E || code == 0x2D || code == 0x5F
        }
    }

    static func validate(method: String, path: String, headers: [String: String], authority: String) -> Response? {
        guard headers["host"] == authority, headers["transfer-encoding"] == nil else {
            return .problem(403, "请使用手机上显示的地址。")
        }
        if (method == "GET" || method == "HEAD"),
           (path == "/opds" || path.hasPrefix("/opds/") || path == koreaderPluginPath) {
            return nil
        }
        if method == "GET", ["/", "/reader.css", "/reader.js"].contains(path)
            || path.hasPrefix("/api/v1/cover/") || path.hasPrefix("/api/v1/comic/page/") { return nil }
        guard method == "POST", path.hasPrefix("/api/") else { return .problem(404, "页面不存在。") }
        let isSameOriginBrowser = headers["origin"] == "http://" + authority
        let isNativeKOReaderClient = headers["origin"] == nil && isAllowedKOReaderClientHeader(headers["x-hjmy-client"])
        guard (isSameOriginBrowser || isNativeKOReaderClient),
              headers["content-type"]?.lowercased().split(separator: ";").first == "application/json",
              let length = headers["content-length"].flatMap(Int.init), length > 0 else {
            return .problem(403, "请从阅读页面重新连接。")
        }
        return length <= maxBody ? nil : .problem(413, "请求过大。")
    }
}
