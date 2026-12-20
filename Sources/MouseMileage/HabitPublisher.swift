import CloudKit
import CryptoKit
import Foundation
import IOKit
import SystemConfiguration

/// Publishes M3 Tracker's daily counts for HabitLens (the iPhone and Mac heat-map widget).
///
/// The shared HabitPublisher sends one app's counts; M3 Tracker sends three (distance,
/// clicks and keystrokes), each as its own record, so this copy takes several apps.
/// HabitRecord.swift stays identical to HabitLens's.
///
/// It writes one CloudKit record per series for this Mac, at most once a minute, and only
/// numbers and the Mac's name. It does nothing unless the build is signed with the HabitLens
/// container, and nothing while the "habitLens.publish" default is false (Settings toggle).
@MainActor
final class HabitPublisher {
    static let shared = HabitPublisher()

    static let enabledKey = "habitLens.publish"
    static var defaults: UserDefaults = .standard

    private var sources: [(app: String, counts: () -> [String: Int])] = []
    private var pending: Task<Void, Never>?
    private var lastSent: [String: [String: Int]] = [:]
    private var zoneReady = false
    private var timer: Timer?

    private init() {}

    /// Whether counts are published: on by default once the container is provisioned.
    var isEnabled: Bool {
        get { Self.defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            Self.defaults.set(newValue, forKey: Self.enabledKey)
            if newValue { schedule(after: 1) } else { Task { await removeRecords() } }
        }
    }

    /// Whether this build can reach the HabitLens container at all.
    static let isProvisioned: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil),
              let ids = value as? [String] else { return false }
        return ids.contains(HabitRecord.containerID)
    }()

    var isActive: Bool { Self.isProvisioned && isEnabled && !sources.isEmpty }

    func start(_ sources: [(app: String, counts: () -> [String: Int])]) {
        self.sources = sources
        schedule(after: 10)
        // Distance grows without a click or keystroke, and a failed send needs another try.
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            MainActor.assumeIsolated { HabitPublisher.shared.schedule(after: 1) }
        }
    }

    /// Call after counts change; publishes within a minute, even during a busy stretch.
    func countsDidChange() {
        schedule(after: 60)
    }

    private func schedule(after seconds: Double) {
        guard isActive, pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            await self?.publish()
            self?.pending = nil
        }
    }

    private var database: CKDatabase { CKContainer(identifier: HabitRecord.containerID).privateCloudDatabase }

    private func publish() async {
        guard isActive else { return }
        var records: [CKRecord] = []
        var sent: [String: [String: Int]] = [:]
        for source in sources {
            let days = HabitRecord.trimmed(source.counts())
            guard days != lastSent[source.app] else { continue }
            let record = CKRecord(recordType: HabitRecord.recordType,
                                  recordID: HabitRecord.recordID(app: source.app, deviceID: Self.deviceID))
            do {
                try HabitRecord.fill(record, app: source.app, deviceID: Self.deviceID, deviceName: Self.deviceName, days: days)
                records.append(record)
                sent[source.app] = days
            } catch {
                NSLog("HabitPublisher: couldn't encode \(source.app): \(error.localizedDescription)")
            }
        }
        Self.note("publishing \(records.count) of \(sources.count) series")
        guard !records.isEmpty else { return }
        do {
            try await ensureZone()
            // One writer per record, so overwriting whatever is there is always right.
            let results = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys).saveResults
            for (id, result) in results {
                switch result {
                case .success: Self.note("saved \(id.recordName)"); lastSent[String(id.recordName.prefix { $0 != "_" })] = sent[String(id.recordName.prefix { $0 != "_" })]
                case .failure(let error): Self.note("couldn't save \(id.recordName): \(error)")
                }
            }
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            zoneReady = false
            NSLog("HabitPublisher: zone missing, will recreate next time")
        } catch {
            Self.note("couldn't publish: \(error)")
        }
    }

    private func ensureZone() async throws {
        guard !zoneReady else { return }
        _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: HabitRecord.zoneID)], deleting: [])
        zoneReady = true
    }

    /// Turning publishing off removes this Mac's records, so HabitLens stops counting them.
    private func removeRecords() async {
        guard Self.isProvisioned, !sources.isEmpty else { return }
        lastSent = [:]
        let ids = sources.map { HabitRecord.recordID(app: $0.app, deviceID: Self.deviceID) }
        _ = try? await database.modifyRecords(saving: [], deleting: ids)
    }

    /// HabitLens's publish results, in ~/Library/Logs/M3 Tracker HabitLens.log (os_log hides them).
    static func note(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/M3 Tracker HabitLens.log")
        let text = "\(Date().formatted(date: .abbreviated, time: .standard)) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(Data(text.utf8)); try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    // MARK: - This Mac

    /// The same ID in every app on this Mac, so HabitLens can combine them per Mac, and not
    /// the hardware UUID itself.
    static let deviceID: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let uuid = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String ?? Host.current().name ?? "unknown"
        let digest = SHA256.hash(data: Data("HabitLens:\(uuid)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }()

    static var deviceName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac"
    }
}
