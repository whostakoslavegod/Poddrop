import Foundation
import ImageIO
#if PODDROP_LEGACY
enum TouchCovers {}
#else
import UniformTypeIdentifiers

/// Collect the visible rows into a single read-only session. Each instance lives
/// for one snapshot, so cached IDs are never reused across players or reloads.
actor TouchCovers {
    typealias Read = @Sendable ([UInt32]) throws -> Data
    private let read: Read
    private let cache = NSCache<NSNumber, CGImage>()
    private var missing = Set<UInt32>()
    private typealias Waiter = CheckedContinuation<CGImage?, Never>
    private var pending = [UInt32: [UUID: Waiter]]()
    private var loading = false

    init(read: @escaping Read) {
        self.read = read
        cache.countLimit = 200
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    static func usb(_ connection: TouchUSB.Connection) -> TouchCovers {
        TouchCovers { ids in
            guard TouchUSB.connected() == [connection] else { throw CancellationError() }
            let bytes = try TouchMedia.read(["thumbs"] + ids.map { String($0) })
            guard TouchUSB.connected() == [connection] else { throw CancellationError() }
            return bytes
        }
    }

    func image(_ id: UInt32) async -> CGImage? {
        guard id != 0, !Task.isCancelled, !missing.contains(id) else { return nil }
        let key = NSNumber(value: id)
        if let hit = cache.object(forKey: key) { return hit }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                pending[id, default: [:]][token] = waiter
                if !loading {
                    loading = true
                    Task { await loadBatches() }
                }
            }
        } onCancel: {
            Task { await self.cancel(id, token) }
        }
    }

    private func cancel(_ id: UInt32, _ token: UUID) {
        pending[id]?.removeValue(forKey: token)?.resume(returning: nil)
        if pending[id]?.isEmpty == true { pending[id] = nil }
    }

    private func loadBatches() async {
        defer { loading = false }
        // Give SwiftUI time to request adjacent rows. Canceled rows do not start a read.
        try? await Task.sleep(nanoseconds: 35_000_000)
        while !pending.isEmpty {
            let batch = Array(pending.keys.prefix(32))
            let images = await Task.detached(priority: .userInitiated) { [read] in
                guard let bytes = try? read(batch) else { return [UInt32: CGImage]() }
                return Self.decode(bytes, requested: Set(batch))
            }.value
            for id in batch {
                let image = images[id]
                if let image {
                    cache.setObject(image, forKey: NSNumber(value: id), cost: image.bytesPerRow * image.height)
                } else {
                    missing.insert(id)
                }
                // Deliver directly, even when a large request exceeds the NSCache limit.
                if let waiters = pending.removeValue(forKey: id) {
                    for waiter in waiters.values { waiter.resume(returning: image) }
                }
            }
        }
    }

}
#endif

extension TouchCovers {
    /// The helper emits only complete records: a little-endian ID, byte count and JPEG.
    static func decode(_ data: Data, requested: Set<UInt32>) -> [UInt32: CGImage] {
        var images = [UInt32: CGImage]()
        var remaining = requested
        var offset = 0
        func word() -> UInt32 {
            defer { offset += 4 }
            return data.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
        }
        while offset < data.count {
            guard data.count - offset >= 8 else { return [:] }
            let id = word()
            let size = Int(word())
            guard id != 0, remaining.remove(id) != nil, (3...262144).contains(size), size <= data.count - offset
            else { return [:] }
            let bytes = data.subdata(in: offset..<offset + size)
            offset += size
            guard bytes.starts(with: [0xff, 0xd8, 0xff]),
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  CGImageSourceGetType(source) as String? == "public.jpeg",
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int, (1...320).contains(width),
                  let height = info[kCGImagePropertyPixelHeight] as? Int, (1...320).contains(height),
                  CGImageSourceGetStatus(source) == .statusComplete else { continue }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceShouldCacheImmediately: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 128]
            images[id] = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        return images
    }
}
