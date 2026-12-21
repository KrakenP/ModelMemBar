import Foundation

public struct HTTPResponseData: Sendable, Equatable {
    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

public protocol LoopbackHTTPClient: Sendable {
    func get(url: URL, timeout: TimeInterval) async -> HTTPResponseData?
    func postJSON(url: URL, body: Data, timeout: TimeInterval) async throws -> HTTPResponseData
}

public enum LoopbackClientError: Error, LocalizedError, Sendable {
    case nonLoopbackHostRejected(String)
    case invalidResponse
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .nonLoopbackHostRejected(let host):
            return "出于本地安全限制，拒绝访问非回环地址：\(host)"
        case .invalidResponse:
            return "本地服务返回了无效响应"
        case .httpStatus(let code):
            return "本地服务返回 HTTP \(code)"
        }
    }
}

/// Strictly loopback-only (`127.0.0.1`, `localhost`, `::1`) URLSession wrapper.
public final class URLSessionLoopbackHTTPClient: LoopbackHTTPClient, @unchecked Sendable {
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: config)
    }

    public static func isLoopbackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased()
        else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    public func get(url: URL, timeout: TimeInterval = 0.35) async -> HTTPResponseData? {
        guard Self.isLoopbackURL(url) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("application/json, text/plain", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            return HTTPResponseData(statusCode: http.statusCode, body: data)
        } catch {
            return nil
        }
    }

    public func postJSON(url: URL, body: Data, timeout: TimeInterval = 3.0) async throws -> HTTPResponseData {
        guard Self.isLoopbackURL(url) else {
            throw LoopbackClientError.nonLoopbackHostRejected(url.host ?? url.absoluteString)
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LoopbackClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LoopbackClientError.httpStatus(http.statusCode)
        }
        return HTTPResponseData(statusCode: http.statusCode, body: data)
    }
}
