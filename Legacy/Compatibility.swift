#if PODDROP_LEGACY
import CommonCrypto
import Darwin
import Foundation

/// Keep the same fingerprints for the database, backups and thumbnail slots as on newer Macs.
struct SHA256 {
    private var context = CC_SHA256_CTX()

    init() { CC_SHA256_Init(&context) }

    mutating func update(data: Data) {
        data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var consumed = 0
            while consumed < bytes.count {
                let count = min(bytes.count - consumed, Int(CC_LONG.max))
                CC_SHA256_Update(&context, start.advanced(by: consumed), CC_LONG(count))
                consumed += count
            }
        }
    }

    func finalize() -> [UInt8] {
        var copy = context
        var result = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&result, &copy)
        return result
    }

    static func hash(data: Data) -> [UInt8] {
        var hash = SHA256()
        hash.update(data: data)
        return hash.finalize()
    }
}

/// Mojave's pre-Catalina FileHandle read/write methods can raise NSException.
/// Keep file ownership with Foundation and propagate POSIX failures as Swift errors.
extension FileHandle {
    private func checkedIO<T: SignedInteger>(_ operation: () -> T) throws -> T {
        while true {
            let result = operation()
            if result >= 0 { return result }
            let code = errno
            if code != EINTR { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
    }

    func pdRead(upToCount limit: Int) throws -> Data? {
        guard limit >= 0 else { throw POSIXError(.EINVAL) }
        if limit == 0 { return Data() }
        var data = Data(count: limit)
        let count = try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int in
            var total = 0
            while total < limit {
                let n = try checkedIO { Darwin.read(fileDescriptor, bytes.baseAddress!.advanced(by: total), limit - total) }
                if n == 0 { break }
                total += n
            }
            return total
        }
        if count == 0 { return nil }
        data.count = count
        return data
    }

    func pdWrite(contentsOf data: Data) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var written = 0
            while written < bytes.count {
                let n = try checkedIO { Darwin.write(fileDescriptor, bytes.baseAddress!.advanced(by: written), bytes.count - written) }
                guard n > 0 else { throw POSIXError(.EIO) }
                written += n
            }
        }
    }

    func pdOffset() throws -> UInt64 {
        UInt64(try checkedIO { Darwin.lseek(fileDescriptor, 0, SEEK_CUR) })
    }

    func pdSeek(toOffset offset: UInt64) throws {
        guard let position = off_t(exactly: offset) else { throw POSIXError(.EOVERFLOW) }
        _ = try checkedIO { Darwin.lseek(fileDescriptor, position, SEEK_SET) }
    }

    func pdSeekToEnd() throws -> UInt64 {
        UInt64(try checkedIO { Darwin.lseek(fileDescriptor, 0, SEEK_END) })
    }

    func pdTruncate(atOffset offset: UInt64) throws {
        guard let length = off_t(exactly: offset) else { throw POSIXError(.EOVERFLOW) }
        _ = try checkedIO { Darwin.ftruncate(fileDescriptor, length) }
    }

    func pdSynchronize() throws {
        _ = try checkedIO { Darwin.fsync(fileDescriptor) }
    }

    // Foundation still owns its descriptor. Closing it through Darwin would cause a double close.
    func pdClose() throws { closeFile() }
}
#endif
