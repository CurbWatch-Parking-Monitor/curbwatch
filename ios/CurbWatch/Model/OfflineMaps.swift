import MapKit
import CryptoKit
import BackgroundTasks
import Foundation
import Network
import Observation

struct MapRelease: Codable, Sendable, Identifiable {
    struct Header: Codable, Sendable {
        let version: Int
        let city, timeZone, coverageStart, coverageEnd, attribution: String
        let weeks: Int
        let categories: [String]
        let citywide: RiskSnapshot.Citywide?
        let insights: RiskSnapshot.Insights?
        let legacyKeys: [String]?
    }
    struct Part: Codable, Sendable {
        let hash: String
        let length, size: Int
        let streets: [String]
        let bounds: [Double]
    }
    let code, revision: String
    let header: Header
    let files: [Part]
    var saved: Date?
    var id: String { code }
}

private struct MapCollection: Codable, Sendable {
    var cities: [String: MapRelease] = [:]
    var checked: Date?
    var requested = false
}

/// Private to one keychain session. Only the small active index is replaced
/// when an entire city has passed verification. A failed transfer is resumable.
actor MapStorage {
    private let folder: URL
    private let key: SymmetricKey

    typealias Fetch = @Sendable (String) async throws -> Data
    private let fetch: Fetch
    private var pending: [String: Task<Data, Error>] = [:]
    private var closed = false
    private let cache: URL

    init(token: String, fetch: @escaping Fetch) {
        self.fetch = fetch
        key = SymmetricKey(data: SHA256.hash(data: Data(("maps:" + token).utf8)))
        let scope = SHA256.hash(data: Data(("directory:" + token).utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
        cache = URL.cachesDirectory.appending(path: "MapPreview/" + scope)
        folder = URL.applicationSupportDirectory.appending(path: "Maps/" + scope)
    }

    func fileNames() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    func close() {
        closed = true
        for request in pending.values { request.cancel() }
        try? clear()
    }

    func clear() throws {
        for directory in [folder, cache] where FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func save(_ data: Data, as name: String, temporary: Bool = false) throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        var directory = temporary ? cache : folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let compressed = try (data as NSData).compressed(using: .lzfse) as Data
        let sealed = try AES.GCM.seal(compressed, using: key, authenticating: Data(name.utf8))
        guard let bytes = sealed.combined else { throw CityRiskMap.LoadError.invalid }
        try bytes.write(to: directory.appending(path: name), options: [.atomic, .completeFileProtection])
    }

    private nonisolated func read(_ name: String, temporary: Bool = false) throws -> Data {
        let bytes = try Data(contentsOf: (temporary ? cache : folder).appending(path: name))
        let box = try AES.GCM.SealedBox(combined: bytes)
        let data = try AES.GCM.open(box, using: key, authenticating: Data(name.utf8))
        return try (data as NSData).decompressed(using: .lzfse) as Data
    }

    fileprivate func current() throws -> MapCollection {
        // Previous versions cached unencrypted tiles outside the session folder.
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "StreetTiles-v1"))
        return try JSONDecoder().decode(MapCollection.self, from: read("active"))
    }

    fileprivate func commit(_ state: MapCollection) throws {
        try save(JSONEncoder().encode(state), as: "active")
    }

    func clean(keeping files: Set<String>) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
            where name != "active" && !files.contains(name) {
            try FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    func catalog() async throws -> [MapRelease] {
        struct Catalog: Decodable { let version: Int; let cities: [MapRelease] }
        let bytes = try await fetch("maps/catalog/")
        let value = try JSONDecoder().decode(Catalog.self, from: bytes)
        guard !closed, value.version == 1, !value.cities.isEmpty,
              Set(value.cities.map(\.code)).count == value.cities.count,
              value.cities.allSatisfy({ city in
                  guard !city.code.isEmpty, !city.revision.isEmpty, !city.files.isEmpty,
                        (1...4).contains(city.header.version), (0...52).contains(city.header.weeks),
                        (city.header.version == 1) == (city.header.weeks > 0),
                        TimeZone(identifier: city.header.timeZone) != nil else { return false }
                  return city.files.allSatisfy { part in
                      let box = part.bounds
                      return part.size > 0 && part.hash.utf8.count == 64 && part.hash.allSatisfy(\.isHexDigit)
                          && (1...8_388_608).contains(part.length) && box.count == 4
                          && -180 <= box[0] && box[0] <= box[2] && box[2] <= 180
                          && -85 <= box[1] && box[1] <= box[3] && box[3] <= 85
                  }
              }) else { throw CityRiskMap.LoadError.invalid }
        let active = Set(value.cities.flatMap { $0.files.map(\.hash) })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []
            where !active.contains(name) {
            try? FileManager.default.removeItem(at: cache.appending(path: name))
        }
        return value.cities
    }

    // MapKit reads verified, atomically replaced files on its rendering workers.
    nonisolated func cached(_ file: MapRelease.Part) throws -> Data {
        if let saved = try? read(file.hash) { return saved }
        return try read(file.hash, temporary: true)
    }

    func part(_ file: MapRelease.Part, install: Bool) async throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if let saved = try? read(file.hash), saved.count == file.length { return }
        if let preview = try? read(file.hash, temporary: true), preview.count == file.length {
            if install { try save(preview, as: file.hash) }
            return
        }
        let bytes: Data
        if let job = pending[file.hash] {
            bytes = try await job.value
        } else {
            let job = Task { [fetch] in
                let data = try await fetch("maps/files/" + file.hash + "/")
                guard data.count == file.length,
                      SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == file.hash
                else { throw CityRiskMap.LoadError.invalid }
                _ = try JSONDecoder().decode([RiskSnapshot.Street].self, from: data)
                return data
            }
            pending[file.hash] = job
            defer { pending[file.hash] = nil }
            bytes = try await job.value
        }
        try save(bytes, as: file.hash, temporary: !install)
    }

    func prepare(_ parts: [MapRelease.Part], install: Bool,
                 progress: @MainActor @Sendable (Int) -> Void = { _ in }) async throws {
        // A pan should not enumerate every saved city or decrypt the same files twice.
        let files = install ? parts : parts.filter { part in
            !FileManager.default.fileExists(atPath: folder.appending(path: part.hash).path) &&
            !FileManager.default.fileExists(atPath: cache.appending(path: part.hash).path)
        }
        // A missing preview tile should not strand independent streets. A saved
        // revision still requires every file before it can be published.
        var firstFailure: (any Error)?
        for start in stride(from: 0, to: files.count, by: 4) {
            try Task.checkCancellation()
            let batch = files[start...].prefix(4)
            let failures = await withTaskGroup(of: (any Error)?.self) { group in
                for part in batch {
                    group.addTask {
                        do { try await self.part(part, install: install); return nil }
                        catch { return error }
                    }
                }
                var failures = [any Error]()
                for await error in group {
                    if let error { failures.append(error) }
                }
                return failures
            }
            try Task.checkCancellation()
            if let error = failures.first, install || (failures.count == batch.count && failures.allSatisfy(OfflineMaps.canRetry)) {
                throw error
            }
            for error in failures {
                if error is CancellationError { throw error }
                if let failure = error as? MobileAPI.Failure, [401, 403, 429].contains(failure.status) { throw error }
                if let failure = error as? URLError,
                   [.notConnectedToInternet, .userAuthenticationRequired, .cannotFindHost, .cannotConnectToHost].contains(failure.code) {
                    throw error
                }
                if firstFailure == nil { firstFailure = error }
            }
            if failures.count < batch.count { await progress(min(files.count, start + 4)) }
        }
        if let firstFailure { throw firstFailure }
    }
}

@MainActor @Observable
final class OfflineMaps {
    static let syracuse = "us-ny-syracuse"
    static let refreshID = "com.curbwatch.app.refresh-maps"
    private var state = MapCollection()
    private var storage: MapStorage?
    private var restoring: Task<MapCollection?, Never>?
    private(set) var index: StreetIndex?
    private(set) var cities: [MapRelease] = []
    private(set) var busy = false
    private(set) var status = ""
    private(set) var connected = true
    private var constrained = false
    private let monitor = NWPathMonitor()
    private var started = false
    private var catalogDate: Date?
    var requested: Bool { state.requested }
    var checked: Date? { state.checked }
    var installed: [String: MapRelease] { state.cities }
    var remaining: Int64 {
        let saved = Set(installed.values.flatMap { $0.files.map(\.hash) })
        return cities.flatMap(\.files).filter { !saved.contains($0.hash) }.reduce(Int64(0)) { $0 + Int64($1.size) }
    }

    init(index: StreetIndex? = nil) { self.index = index }
    deinit { monitor.cancel() }

    func restore(_ disk: MapStorage) async {
        if storage !== disk {
            storage = disk
            restoring = Task { try? await disk.current() }
        }
        guard let task = restoring else { return }
        let local = await task.value
        guard storage === disk, restoring != nil else { return }
        restoring = nil
        state = local ?? MapCollection()
        cities = installed.values.sorted { $0.header.city < $1.header.city }
        catalogDate = checked
        publish(disk)
        if !started {
            started = true
            monitor.pathUpdateHandler = { [weak self] path in
                let available = path.status == .satisfied
                let restricted = path.isConstrained
                Task { @MainActor in
                    guard let self else { return }
                    let retry = available && (!self.connected || (self.constrained && !restricted))
                    self.constrained = restricted
                    self.connected = available
                    if retry { await self.sync(reconnect: true) }
                }
            }
            monitor.start(queue: DispatchQueue(label: "CurbWatch.MapUpdates"))
        }
    }

    private func publish(_ disk: MapStorage) {
        let releases = cities.map { installed[$0.code] ?? $0 }
        if releases.isEmpty { index = nil; return }
        if let index, releases.count == index.releases.count,
           releases.allSatisfy({ index.releases[$0.code]?.revision == $0.revision }) { return }
        index = StreetIndex(cities: releases) { try disk.cached($0) }
    }

    func open() async throws {
        guard index == nil else { return }
        guard let disk = AccountSession.shared.mapStorage else { throw CancellationError() }
        await restore(disk)
        if index == nil {
            let catalog = try await disk.catalog()
            guard storage === disk else { throw CancellationError() }
            cities = catalog
            catalogDate = .now
            publish(disk)
        }
    }

    private func schedule() {
        guard requested, AccountSession.shared.signedIn else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 21600)
        try? BGTaskScheduler.shared.submit(request)
    }

    func refresh() async {
        let account = AccountSession.shared
        if account.needsRestore { await account.resume() }
        guard let disk = account.mapStorage else { return }
        await restore(disk)
        await sync()
    }

    func sync(manual: Bool = false, reconnect: Bool = false) async {
        guard let disk = storage, !busy else { return }
        guard manual || (connected && !constrained && !ProcessInfo.processInfo.isLowPowerModeEnabled &&
            (reconnect || Date.now.timeIntervalSince(catalogDate ?? .distantPast) > 21600))
        else { schedule(); return }
        busy = true
        defer { busy = false; schedule() }
        do {
            if manual {
                state.requested = true
                state.checked = nil
                try await disk.commit(state)
            }
            let catalog = try await disk.catalog()
            guard storage === disk else { return }
            cities = catalog
            if !requested {
                catalogDate = .now
                publish(disk)
                return
            }
            let existing = await disk.fileNames()
            for var city in catalog.sorted(by: { $0.code == Self.syracuse && $1.code != Self.syracuse }) {
                let code = city.code
                let name = city.header.city
                let count = city.files.count
                let missing = manual ? city.files : city.files.filter { !existing.contains($0.hash) }
                try await disk.prepare(missing, install: true) { [weak self] n in
                    self?.status = "\(name) · \(count - missing.count + n) of \(count)"
                }
                try Task.checkCancellation()
                if installed[code]?.revision == city.revision { continue }
                city.saved = .now
                var next = state
                next.cities[code] = city
                try await disk.commit(next)
                state = next
                publish(disk)
            }
            state.cities = installed.filter { code, _ in catalog.contains { $0.code == code } }
            state.checked = .now
            try await disk.commit(state)
            catalogDate = checked
            publish(disk)
            try await disk.clean(keeping: Set(installed.values.flatMap { $0.files.map(\.hash) }))
            status = "All maps up to date."
        } catch {
            catalogDate = nil
            status = (error as? CocoaError)?.code == .fileWriteOutOfSpace
                ? "Free some storage and try again." : "Update interrupted. Saved cities remain available. Retry when connected."
        }
    }

    func remove() async {
        guard let storage, !busy else { return }
        do {
            try await storage.clear()
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
            state = MapCollection()
            publish(storage)
            status = "Downloads removed."
        } catch { status = "Unable to remove downloads. Try again." }
    }

    nonisolated static func canRetry(_ error: any Error) -> Bool {
        if let http = error as? MobileAPI.Failure {
            return http.retryAfter == nil && [500, 502, 503, 504].contains(http.status)
        }
        guard let url = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(url.code)
    }

    func prepare(code: String, rect: MKMapRect? = nil, street: String? = nil,
                 onBatch: @escaping @MainActor @Sendable () -> Void = {}) async throws {
        guard let index else { throw CityRiskMap.LoadError.missing }
        let parts = try index.tiles(code: code, in: rect, street: street)
        try await storage?.prepare(parts, install: false) { _ in onBatch() }
    }

    func prepare(around coordinate: CLLocationCoordinate2D, radius: Double = 600) async throws {
        let rect = StreetIndex.region(at: coordinate, radius: radius)
        guard let area = index?.visible(in: rect) else { return }
        try await prepare(code: area.code, rect: rect)
    }
}
