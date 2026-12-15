import Compression
import CryptoKit
import Foundation
import MapKit

/// Only public map data goes into this cache. The signed app supplies each
/// expected SHA-256 and uncompressed length, even for downloaded tiles.
struct StreetTile: Sendable {
    let id: Int
    let digest: String
    let size: Int
    let bundled: Bool

    static let folder = URL.cachesDirectory.appending(path: "StreetTiles-v1", directoryHint: .isDirectory)
    // NSCache is thread safe. MapKit may ask several workers for the same tile.
    private nonisolated(unsafe) static let memory: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    func cached() -> Data? {
        if let data = Self.memory.object(forKey: digest as NSString) { return data as Data }
        guard !bundled, let packed = try? Data(contentsOf: Self.folder.appending(path: digest)) else { return nil }
        return try? decode(packed)
    }

    static func key(_ bytes: UnsafeRawBufferPointer) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var text = [UInt8]()
        text.reserveCapacity(2 * bytes.count)
        for byte in bytes {
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 15)])
        }
        return String(decoding: text, as: UTF8.self)
    }

    func decode(_ packed: Data) throws -> Data {
        guard size > 0, size <= 8 * 1024 * 1024, !packed.isEmpty else { throw CityRiskMap.LoadError.invalid }
        var result = Data(count: size + 1)
        let count = result.withUnsafeMutableBytes { output in
            packed.withUnsafeBytes { input in
                compression_decode_buffer(output.baseAddress!.assumingMemoryBound(to: UInt8.self), size + 1,
                                          input.baseAddress!.assumingMemoryBound(to: UInt8.self), packed.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard count == size else { throw CityRiskMap.LoadError.invalid }
        result.removeLast()
        guard SHA256.hash(data: result).withUnsafeBytes(Self.key) == digest else { throw CityRiskMap.LoadError.invalid }
        Self.memory.setObject(result as NSData, forKey: digest as NSString, cost: size)
        return result
    }

    /// Bounds, three byte counts and a 16-byte stable block ID are followed by
    /// geometry, history masks and details. Skip offscreen blocks without decoding.
    func read(_ data: Data, in rect: MKMapRect?,
              row: (UnsafeRawBufferPointer, UnsafeRawBufferPointer,
                    UnsafeRawBufferPointer, UnsafeRawBufferPointer) throws -> Void) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var i = 0
            func field(_ offset: Int) -> Int {
                Int(bytes.loadUnaligned(fromByteOffset: i + offset, as: UInt32.self))
            }
            func slice(_ range: Range<Int>) -> UnsafeRawBufferPointer {
                UnsafeRawBufferPointer(rebasing: bytes[range])
            }
            while i < bytes.count {
                guard i + 44 <= bytes.count else { throw CityRiskMap.LoadError.invalid }
                let lines = i + 44
                let slots = lines + field(16)
                let info = slots + field(20)
                let end = info + field(24)
                guard end <= bytes.count, (info - slots).isMultiple(of: 9) else { throw CityRiskMap.LoadError.invalid }
                defer { i = end }
                if let rect, Double(field(0)) > rect.maxX || Double(field(4)) < rect.minX ||
                    Double(field(8)) > rect.maxY || Double(field(12)) < rect.minY { continue }
                try row(slice(i + 28..<lines), slice(lines..<slots), slice(slots..<info), slice(info..<end))
            }
        }
    }
}

/// The renderer never waits for a network request. Coalesce camera, search and
/// saved-parking requests by content hash and atomically publish verified tiles.
actor StreetDownloads {
    static let shared = StreetDownloads()
    typealias Fetch = @Sendable (String) async throws -> Data
    private let fetch: Fetch
    private var verified = Set<String>()
    private var pending = [String: Task<Void, Error>]()

    init(fetch: @escaping Fetch = { try await MobileAPI.shared.mapTile($0) }) {
        self.fetch = fetch
    }

    func prepare(code: String, rect: MKMapRect? = nil, street: String? = nil,
                 onBatch: (@MainActor @Sendable () -> Void)? = nil) async throws {
        guard StreetIndex.Coverage.all.contains(where: { $0.code == code && !$0.bundled }) else { return }
        let tiles = try StreetIndex().tiles(code: code, in: rect, street: street)
        try await load(tiles, onBatch: onBatch)
    }

    func prepare(around coordinate: CLLocationCoordinate2D, radius: Double = 600) async throws {
        let rect = StreetIndex.region(at: coordinate, radius: radius)
        guard let area = StreetIndex.Coverage.visible(in: rect) else { return }
        try await prepare(code: area.code, rect: rect)
    }

    func load(_ tiles: [StreetTile], onBatch: (@MainActor @Sendable () -> Void)? = nil) async throws {
        var missing = [StreetTile]()
        for tile in tiles where !tile.bundled {
            try Task.checkCancellation()
            // Don't inflate a whole city's cache on every camera update.
            if verified.contains(tile.digest),
               FileManager.default.fileExists(atPath: StreetTile.folder.appending(path: tile.digest).path) { continue }
            if tile.cached() == nil { missing.append(tile) }
            else { verified.insert(tile.digest) }
        }
        guard !missing.isEmpty else { return }
        try FileManager.default.createDirectory(at: StreetTile.folder, withIntermediateDirectories: true)
        defer { trimCache() }
        for start in stride(from: 0, to: missing.count, by: 4) {
            try Task.checkCancellation()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for tile in missing[start...].prefix(4) {
                    group.addTask { try await self.download(tile) }
                }
                try await group.waitForAll()
            }
            await onBatch?()
        }
    }

    private func download(_ tile: StreetTile) async throws {
        if let existing = pending[tile.digest] { return try await existing.value }
        guard tile.cached() == nil else { return }
        let job = Task.detached(priority: .utility) { [fetch] in
            let packed = try await fetch(tile.digest)
            _ = try tile.decode(packed)
            try packed.write(to: StreetTile.folder.appending(path: tile.digest), options: .atomic)
        }
        pending[tile.digest] = job
        defer { pending[tile.digest] = nil }
        try await job.value
        verified.insert(tile.digest)
    }

    /// Bound disk usage across app revisions. Never touch account or parking files.
    private func trimCache() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: StreetTile.folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return }
        let entries = files.compactMap { url -> (URL, Int, Date)? in
            guard url.lastPathComponent.count == 64, let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentAccessDate ?? .distantPast)
        }
        var total = 0
        for (url, size, _) in entries.sorted(by: { $0.2 > $1.2 }) {
            total += size
            if total > 48 * 1024 * 1024 { try? FileManager.default.removeItem(at: url) }
        }
    }
}
