import Foundation

/// Pure decisions behind reo's sync and model hints, kept free of app types so
/// `make test-logic` can compile and check exactly the code the app ships.
enum ReoLogic {
    enum SyncAction: Equatable { case none, pull, push }

    /// Newer file from another Mac wins; otherwise push when local content changed since the last sync.
    static func syncAction(
        remoteDate: Date?, lastSeenRemoteDate: Date?, localHash: String, lastSyncedHash: String?
    ) -> SyncAction {
        if let remoteDate, lastSeenRemoteDate.map({ remoteDate > $0 }) ?? true { return .pull }
        return localHash == lastSyncedHash ? .none : .push
    }

    /// First run only records a baseline; later runs report model files not seen before.
    static func newModels(remote: [String], known: [String]?) -> (new: [String], known: [String]) {
        let models = remote.filter { $0.hasSuffix(".bin") }
        guard let known else { return ([], models.sorted()) }
        let seen = Set(known)
        let new = models.filter { !seen.contains($0) }.sorted()
        return (new, Array(seen.union(models)).sorted())
    }
}
