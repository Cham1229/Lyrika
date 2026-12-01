import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Read-only access to the same policy for the main app and its extensions.
public struct ConfigRepository: Sendable {
    private let bundledPolicy: LyricsRemoteConfig
    fileprivate let cache: ConfigFileCache?
    fileprivate let validator: ConfigValidator

    /// Pass the resolved App Group directory to share the cache with other processes.
    /// With no shared directory, the repository uses the bundled policy.
    public init(appVersion: String, appGroupDirectory: URL? = nil) throws {
        guard let url = Bundle.module.url(forResource: "lyrics-config.v1", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let validator = try ConfigValidator(appVersion: appVersion)
        bundledPolicy = try validator.decode(Data(contentsOf: url), bundled: true)
        self.validator = validator
        cache = appGroupDirectory.map { ConfigFileCache(directory: $0) }
    }

    /// Capture once at the start of each search and hold the result for that search.
    public func snapshot() -> LyricsRemoteConfig {
        guard let cache, let data = try? cache.read(),
              let policy = try? validator.decode(data) else {
            return bundledPolicy
        }
        return policy.addingDefaultAliases(bundledPolicy.singerAliases)
    }
}

/// The main app creates one refresher for its shared configuration directory.
public actor ConfigRefresher {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let repository: ConfigRepository
    private let transport: Transport
    private var isRefreshing = false

    public init(repository: ConfigRepository, transport: Transport? = nil) {
        self.repository = repository
        self.transport = transport ?? { request in try await Self.session.data(for: request) }
    }

    /// Publish the policy at the end of a successful refresh.
    public func refresh(from url: URL) async throws {
        guard url.isHTTPS else { throw RefreshError.insecureURL }
        guard let cache = repository.cache else { throw RefreshError.missingCacheDirectory }
        guard !isRefreshing else { throw RefreshError.refreshInProgress }
        isRefreshing = true
        defer { isRefreshing = false }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else {
            throw RefreshError.invalidResponse
        }
        guard response.url?.isHTTPS == true else { throw RefreshError.insecureURL }
        guard response.statusCode == 200 else { throw RefreshError.unexpectedStatus(response.statusCode) }
        _ = try repository.validator.decode(data)
        try cache.replace(with: data)
    }

    public enum RefreshError: Error, Equatable, Sendable {
        case insecureURL
        case missingCacheDirectory
        case refreshInProgress
        case invalidResponse
        case unexpectedStatus(Int)
    }

    private static let session = URLSession(
        configuration: .ephemeral,
        delegate: HTTPSRedirectDelegate(),
        delegateQueue: nil
    )
}

private final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(request.url?.isHTTPS == true ? request : nil)
    }
}

extension URL {
    fileprivate var isHTTPS: Bool {
        scheme?.lowercased() == "https" && host?.isEmpty == false
    }
}

private struct ConfigFileCache: Sendable {
    private let url: URL

    init(directory: URL) {
        url = directory.appendingPathComponent("config", isDirectory: true)
            .appendingPathComponent("remote-config-v1.json")
    }

    func read() throws -> Data {
        #if canImport(Darwin)
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) {
            file in result = Result { try Data(contentsOf: file) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
        #else
        return try Data(contentsOf: url)
        #endif
    }

    func replace(with data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if canImport(Darwin)
        var result: Result<Void, Error> = .failure(CocoaError(.fileWriteUnknown))
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) {
            file in result = Result { try data.write(to: file, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
