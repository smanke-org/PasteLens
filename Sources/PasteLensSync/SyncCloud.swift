import CloudKit
import Foundation

/// One page of what changed in the sync zone.
public struct SyncCloudChanges {
    public var changed: [CKRecord]
    public var deleted: [CKRecord.ID]
    /// Pass this back to continue from here.
    public var token: Data?
    public var moreComing: Bool

    public init(changed: [CKRecord], deleted: [CKRecord.ID], token: Data?, moreComing: Bool) {
        self.changed = changed
        self.deleted = deleted
        self.token = token
        self.moreComing = moreComing
    }
}

/// The part of CloudKit that sync uses. The app talks to iCloud through `CloudKitSync`; tests
/// use an in-memory stand-in, so two devices can be synced without an account.
public protocol SyncCloud: Sendable {
    func accountStatus() async throws -> CKAccountStatus
    func createZone(_ id: CKRecordZone.ID) async throws
    func deleteZone(_ id: CKRecordZone.ID) async throws
    func subscribe(to zone: CKRecordZone.ID, id: String) async throws
    /// `desiredKeys` nil brings everything, asset files included.
    func changes(in zone: CKRecordZone.ID, since token: Data?, desiredKeys: [String]?) async throws -> SyncCloudChanges
    func record(for id: CKRecord.ID) async throws -> CKRecord
    func records(for ids: [CKRecord.ID]) async throws -> [CKRecord.ID: Result<CKRecord, Error>]
    func modify(saving: [CKRecord], deleting: [CKRecord.ID], savePolicy: CKModifyRecordsOperation.RecordSavePolicy,
                atomically: Bool) async throws -> (saved: [CKRecord.ID: Result<CKRecord, Error>], deleted: [CKRecord.ID: Result<Void, Error>])
}

/// iCloud, through the user's private database.
public final class CloudKitSync: SyncCloud, @unchecked Sendable {
    // Made on first use: a build without the iCloud entitlement would otherwise stop at launch.
    private var made: CKContainer?
    private let lock = NSLock()
    private var container: CKContainer {
        lock.withLock {
            if let made { return made }
            let container = CKContainer(identifier: identifier)
            made = container
            return container
        }
    }
    private var database: CKDatabase { container.privateCloudDatabase }
    private let identifier: String

    public init(container identifier: String) { self.identifier = identifier }

    public func accountStatus() async throws -> CKAccountStatus { try await container.accountStatus() }

    public func createZone(_ id: CKRecordZone.ID) async throws {
        _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: id)], deleting: [])
    }

    public func deleteZone(_ id: CKRecordZone.ID) async throws { _ = try await database.deleteRecordZone(withID: id) }

    public func subscribe(to zone: CKRecordZone.ID, id: String) async throws {
        let subscription = CKRecordZoneSubscription(zoneID: zone, subscriptionID: id)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        _ = try await database.modifySubscriptions(saving: [subscription], deleting: [])
    }

    public func changes(in zone: CKRecordZone.ID, since token: Data?, desiredKeys: [String]?) async throws -> SyncCloudChanges {
        let since = token.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        let page = try await database.recordZoneChanges(inZoneWith: zone, since: since, desiredKeys: desiredKeys)
        return SyncCloudChanges(changed: page.modificationResultsByID.values.compactMap { try? $0.get().record },
                                deleted: page.deletions.map(\.recordID),
                                token: try? NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true),
                                moreComing: page.moreComing)
    }

    public func record(for id: CKRecord.ID) async throws -> CKRecord { try await database.record(for: id) }

    public func records(for ids: [CKRecord.ID]) async throws -> [CKRecord.ID: Result<CKRecord, Error>] {
        try await database.records(for: ids)
    }

    public func modify(saving: [CKRecord], deleting: [CKRecord.ID], savePolicy: CKModifyRecordsOperation.RecordSavePolicy,
                       atomically: Bool) async throws -> (saved: [CKRecord.ID: Result<CKRecord, Error>], deleted: [CKRecord.ID: Result<Void, Error>]) {
        let (saved, deleted) = try await database.modifyRecords(saving: saving, deleting: deleting, savePolicy: savePolicy, atomically: atomically)
        return (saved, deleted)
    }
}
