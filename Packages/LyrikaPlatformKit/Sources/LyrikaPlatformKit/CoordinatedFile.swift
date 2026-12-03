import Foundation

package enum CoordinatedFile {
    package enum Access { case read, replace, delete }

    #if !canImport(Darwin)
    private static let testProcessLock = NSLock()
    #endif

    package static func access<T>(_ url: URL, as access: Access, _ work: (URL) throws -> T) throws -> T {
        #if canImport(Darwin)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        switch access {
        case .read:
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
                result = Result { try work(file) }
            }
        case .replace:
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { file in
                result = Result { try work(file) }
            }
        case .delete:
            coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { file in
                result = Result { try work(file) }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
        #else
        try testProcessLock.withLock { try work(url) }
        #endif
    }
}
