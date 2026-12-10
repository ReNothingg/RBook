import Foundation
import WebKit

nonisolated struct ReflowResourcePayload: Sendable {
    var status: Int
    var mimeType: String
    var encoding: String?
    var data: Data
    var headers: [String: String]
}

nonisolated enum ReflowResourceLoader {
    static let scheme = "rbook-book"
    static let host = "doc"
    static let htmlFallbackQuery = "rb-html"

    static let contentSecurityPolicy = "img-src 'self' rbook-book: data: blob:; font-src 'self' rbook-book: data:; media-src 'self' rbook-book: data: blob:; style-src 'self' rbook-book: data: 'unsafe-inline'; connect-src 'none'; frame-src 'self' rbook-book:; object-src 'none'; form-action 'none'"

    static let viewportMeta = Data("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0, minimum-scale=1.0, maximum-scale=1.0, user-scalable=no\"/>".utf8)

    static func url(forPath path: String, forceHTML: Bool = false) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        let encoded = path.split(separator: "/", omittingEmptySubsequences: false).map { part in
            String(part).addingPercentEncoding(withAllowedCharacters: .rbookPathComponentAllowed) ?? String(part)
        }.joined(separator: "/")
        components.percentEncodedPath = "/" + encoded
        if forceHTML { components.percentEncodedQuery = htmlFallbackQuery + "=1" }
        return components.url
    }

    static func path(from url: URL) -> String {
        var raw = url.path(percentEncoded: false)
        if raw.hasPrefix("/") { raw.removeFirst() }
        return raw
    }

    static func rawPath(from url: URL) -> String {
        var raw = url.path(percentEncoded: true)
        if raw.hasPrefix("/") { raw.removeFirst() }
        return raw
    }

    @concurrent static func load(url: URL, resources: any ResourceProvider, rangeHeader: String?) async -> ReflowResourcePayload {
        loadSync(url: url, resources: resources, rangeHeader: rangeHeader)
    }

    static func loadSync(url: URL, resources: any ResourceProvider, rangeHeader: String?) -> ReflowResourcePayload {
        let forceHTML = url.query?.contains(htmlFallbackQuery) ?? false
        let decoded = path(from: url)
        var resolvedPath = decoded
        var data = resources.data(at: decoded)
        if data == nil {
            let raw = rawPath(from: url)
            if raw != decoded {
                data = resources.data(at: raw)
                if data != nil { resolvedPath = raw }
            }
        }
        if data == nil {
            let normalized = ZipPath.normalize(decoded)
            if normalized != decoded {
                data = resources.data(at: normalized)
                if data != nil { resolvedPath = normalized }
            }
        }
        guard var body = data else {
            return notFound(path: decoded)
        }
        var mime = resources.mimeType(at: resolvedPath)
        if mime == "application/octet-stream" {
            mime = sniff(body, path: resolvedPath)
        }
        let isDocument = mime == "text/html" || mime == "application/xhtml+xml" || (mime == "application/xml" && looksLikeHTML(body))
        if isDocument && mime == "application/xml" { mime = "application/xhtml+xml" }
        if forceHTML && isDocument { mime = "text/html" }
        var headers: [String: String] = [
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff"
        ]
        var encoding: String?
        if isDocument {
            headers["Content-Security-Policy"] = contentSecurityPolicy
            let hasBOM = ReflowTextExtractor.hasByteOrderMark(body)
            let declared = ReflowTextExtractor.declaredCharset(in: body)
            if !hasBOM && declared == nil { encoding = "utf-8" }
            if !isUTF16(body) {
                body = injectViewport(into: body, html: mime == "text/html")
            }
        } else if mime.hasPrefix("text/") || mime == "application/javascript" || mime.hasSuffix("+xml") {
            if !ReflowTextExtractor.hasByteOrderMark(body) && ReflowTextExtractor.declaredCharset(in: body) == nil { encoding = "utf-8" }
        }
        if let rangeHeader, let range = parseRange(rangeHeader, length: body.count) {
            let slice = body.subdata(in: range)
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(body.count)"
            headers["Accept-Ranges"] = "bytes"
            return ReflowResourcePayload(status: 206, mimeType: mime, encoding: encoding, data: slice, headers: headers)
        }
        if mime.hasPrefix("audio/") || mime.hasPrefix("video/") { headers["Accept-Ranges"] = "bytes" }
        return ReflowResourcePayload(status: 200, mimeType: mime, encoding: encoding, data: body, headers: headers)
    }

    static func notFound(path: String) -> ReflowResourcePayload {
        let ext = (path as NSString).pathExtension.lowercased()
        if ["html", "htm", "xhtml", "xml", ""].contains(ext) {
            let message = HTMLTextExtractor.escapeHTML(String(localized: "This part of the book could not be loaded."))
            let html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"/><meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\"/></head><body><p style=\"text-align:center;opacity:0.6;margin-top:30vh\">\(message)</p></body></html>"
            return ReflowResourcePayload(status: 200, mimeType: "text/html", encoding: "utf-8", data: Data(html.utf8), headers: ["Content-Security-Policy": contentSecurityPolicy])
        }
        return ReflowResourcePayload(status: 404, mimeType: "text/plain", encoding: "utf-8", data: Data(), headers: [:])
    }

    static func sniff(_ data: Data, path: String) -> String {
        let head = String(decoding: data.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if head.hasPrefix("<?xml") {
            if head.contains("<svg") { return "image/svg+xml" }
            return "application/xhtml+xml"
        }
        if head.hasPrefix("<!doctype html") || head.hasPrefix("<html") || head.contains("<body") || head.contains("<head") { return "text/html" }
        if head.hasPrefix("<svg") { return "image/svg+xml" }
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if bytes.count >= 12, bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46, bytes[8] == 0x57, bytes[9] == 0x45 { return "image/webp" }
        if bytes.starts(with: [0x77, 0x4F, 0x46, 0x32]) { return "font/woff2" }
        if bytes.starts(with: [0x77, 0x4F, 0x46, 0x46]) { return "font/woff" }
        if bytes.starts(with: [0x4F, 0x54, 0x54, 0x4F]) { return "font/otf" }
        if bytes.starts(with: [0x00, 0x01, 0x00, 0x00]) { return "font/ttf" }
        return "application/octet-stream"
    }

    static func looksLikeHTML(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        return head.contains("<html") || head.contains("xhtml")
    }

    static func isUTF16(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        let a = data[data.startIndex], b = data[data.startIndex + 1]
        return (a == 0xFF && b == 0xFE) || (a == 0xFE && b == 0xFF) || a == 0 || b == 0
    }

    static func injectViewport(into data: Data, html: Bool) -> Data {
        let limit = min(data.count, 262_144)
        let window = data.prefix(limit)
        var result = data
        let bomLength = data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        let doctype = findCaseInsensitive(window.prefix(4096), "<!doctype")
        if let close = findCaseInsensitive(window, "</head") {
            result.insert(contentsOf: viewportMeta, at: close)
        } else if let open = findCaseInsensitive(window, "<head"), let end = window[open...].firstIndex(of: UInt8(ascii: ">")) {
            result.insert(contentsOf: viewportMeta, at: end + 1)
        } else if let open = findCaseInsensitive(window, "<html"), let end = window[open...].firstIndex(of: UInt8(ascii: ">")) {
            var block = Data("<head>".utf8)
            block.append(viewportMeta)
            block.append(contentsOf: Data("</head>".utf8))
            result.insert(contentsOf: block, at: end + 1)
        } else if html {
            if let doctype, let end = window[doctype...].firstIndex(of: UInt8(ascii: ">")) {
                result.insert(contentsOf: viewportMeta, at: end + 1)
            } else {
                result.insert(contentsOf: viewportMeta, at: result.startIndex + bomLength)
            }
        }
        if html && doctype == nil {
            result.insert(contentsOf: Data("<!DOCTYPE html>\n".utf8), at: result.startIndex + bomLength)
        }
        return result
    }

    static func findCaseInsensitive(_ data: Data, _ pattern: String) -> Int? {
        let p = Array(pattern.lowercased().utf8)
        guard let first = p.first, data.count >= p.count else { return nil }
        let base = data.startIndex
        let last = data.count - p.count
        var i = 0
        while i <= last {
            var c = data[base + i]
            if c >= 0x41 && c <= 0x5A { c += 32 }
            if c == first {
                var ok = true
                for k in 1..<p.count {
                    var d = data[base + i + k]
                    if d >= 0x41 && d <= 0x5A { d += 32 }
                    if d != p[k] {
                        ok = false
                        break
                    }
                }
                if ok { return base + i }
            }
            i += 1
        }
        return nil
    }

    static func parseRange(_ header: String, length: Int) -> Range<Int>? {
        guard length > 0 else { return nil }
        let h = header.lowercased().trimmingCharacters(in: .whitespaces)
        guard h.hasPrefix("bytes=") else { return nil }
        let spec = h.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty, let suffix = Int(parts[1]), suffix > 0 {
            return max(0, length - suffix)..<length
        }
        guard let start = Int(parts[0]), start >= 0, start < length else { return nil }
        let end = Int(parts[1]).map { min($0, length - 1) } ?? (length - 1)
        guard end >= start else { return nil }
        return start..<(end + 1)
    }
}

extension CharacterSet {
    nonisolated static let rbookPathComponentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#%;")
        return set
    }()
}

final class ReflowSchemeHandler: NSObject, WKURLSchemeHandler {
    private struct Request {
        let task: any WKURLSchemeTask
        let token: UUID
        var work: Task<Void, Never>?
    }

    private let resources: any ResourceProvider
    private var active: [ObjectIdentifier: Request] = [:]

    init(resources: any ResourceProvider) {
        self.resources = resources
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let key = ObjectIdentifier(urlSchemeTask)
        let token = UUID()
        active[key] = Request(task: urlSchemeTask, token: token)
        let range = urlSchemeTask.request.value(forHTTPHeaderField: "Range")
        let provider = resources
        active[key]?.work = Task { [weak self] in
            let payload = await ReflowResourceLoader.load(url: url, resources: provider, rangeHeader: range)
            guard !Task.isCancelled else { return }
            self?.complete(key, token: token, url: url, payload: payload)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        active.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.work?.cancel()
    }

    private func complete(_ key: ObjectIdentifier, token: UUID, url: URL, payload: ReflowResourcePayload) {
        guard let request = active[key], request.token == token else { return }
        let task = request.task
        var headers = payload.headers
        var contentType = payload.mimeType
        if let encoding = payload.encoding { contentType += "; charset=\(encoding)" }
        headers["Content-Type"] = contentType
        headers["Content-Length"] = String(payload.data.count)
        guard let response = HTTPURLResponse(url: url, statusCode: payload.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            active[key] = nil
            task.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        task.didReceive(response)
        guard active[key]?.token == token else { return }
        if !payload.data.isEmpty { task.didReceive(payload.data) }
        guard active[key]?.token == token else { return }
        active[key] = nil
        task.didFinish()
    }
}
