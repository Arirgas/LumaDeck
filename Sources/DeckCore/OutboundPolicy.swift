import LumaLanguage
import Foundation

/// One instance per period of network availability. A retired instance
/// stays closed even if the user later enables external access again.
public final class OutboundPolicy: @unchecked Sendable {
    private let lock = NSLock()
    private var closed: Bool
    private var cancellations = [UUID: @Sendable () -> Void]()

    public init(offline: Bool = true) { closed = offline }

    public static func offlineMode(saved: Bool?, accessories: [Accessory]) -> Bool {
        saved ?? !accessories.contains { item in
            item.enabled && (!item.localOnly(reading: false) || (item.canRead && !item.localOnly(reading: true)))
        }
    }

    public func revoke() {
        let stops = lock.withLock {
            closed = true
            let values = Array(cancellations.values)
            cancellations.removeAll()
            return values
        }
        for cancel in stops { cancel() }
    }

    public func withExternalAccess<Result: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Result
    ) async throws -> Result {
        try Task.checkCancellation()
        let id = UUID()
        let job = try lock.withLock {
            guard !closed else {
                throw DisplayError(
                    L10n.text(
                        "Автономный режим. Внешние подключения и сценарии отключены.",
                        "Offline mode is on. External connections and scripts are disabled."))
            }
            let job = Task {
                try Task.checkCancellation()
                let result = try await operation()
                try Task.checkCancellation()
                return result
            }
            cancellations[id] = { job.cancel() }
            return job
        }
        defer { lock.withLock { cancellations[id] = nil } }
        return try await withTaskCancellationHandler {
            let value = try await job.value
            try Task.checkCancellation()
            guard lock.withLock({ !closed }) else { throw CancellationError() }
            return value
        } onCancel: {
            job.cancel()
        }
    }

    /// The launch itself must not race a change of policy after reading the file.
    func launch(_ process: Process) throws {
        try lock.withLock {
            guard !closed else { throw CancellationError() }
            try Task.checkCancellation()
            try process.run()
        }
    }

    /// No DNS, host aliases, credentials or redirection. Pin "localhost" to
    /// numeric loopback, ignoring host-file mappings and DNS search domains.
    static func loopback(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            ["http", "https"].contains(parts.scheme?.lowercased()), parts.user == nil,
            parts.password == nil, parts.fragment == nil, let host = parts.percentEncodedHost?.lowercased(),
            ["127.0.0.1", "localhost", "[::1]"].contains(host)
        else { return nil }
        if host == "localhost" { parts.host = "127.0.0.1" }
        return parts.url
    }
}
