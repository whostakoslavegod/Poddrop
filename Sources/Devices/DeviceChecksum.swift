import CommonCrypto
import Foundation
import MinpodKit
import PodHashAB
import zlib

/// iTunes catalog formats used by the stock firmware. A writer must reproduce
/// the existing device's checksum before it is allowed to change a catalog.
enum DeviceChecksum: Equatable {
    case unsigned
    case hash58(String)
    case hash72(iv:[UInt8], salt:[UInt8])
    case hashAB(guid:[UInt8], nonce:[UInt8])

    static var mismatch: PodError {
        PodError(tr("Не удалось подтвердить подпись медиатеки этого iPod. Запись отключена.",
                    "Couldn’t verify this iPod’s library signature. Editing is disabled."))
    }

    static func sha1(_ bytes: [UInt8]) -> [UInt8] {
        var result = [UInt8](repeating:0,count:20)
        _ = CC_SHA1(bytes,CC_LONG(bytes.count),&result)
        return result
    }

    // Hash72 format documented in libgpod/src/itdb_hash72.c. CommonCrypto
    // provides the standard CBC operation. No parameters are written to iPod.
    private static func aes(_ bytes:[UInt8], iv:[UInt8], decrypt:Bool = false) throws -> [UInt8] {
        guard bytes.count == 32, iv.count == 16 else { throw mismatch }
        let key:[UInt8] = [0x61,0x8c,0xa1,0x0d,0xc7,0xf5,0x7f,0xd3,0xb4,0x72,0x3e,0x08,0x15,0x74,0x63,0xd7]
        var result = [UInt8](repeating:0,count:32)
        var length = 0
        guard CCCrypt(CCOperation(decrypt ? kCCDecrypt : kCCEncrypt),CCAlgorithm(kCCAlgorithmAES),0,
                      key,key.count,iv,bytes,bytes.count,&result,32,&length) == kCCSuccess,
              length == 32 else { throw mismatch }
        return result
    }

    private static func signatureRange(ab:Bool) -> Range<Int> {
        ab ? 0xab..<0xe4 : 0x72..<0xa0
    }

    static func catalogDigest(_ bytes:[UInt8], ab:Bool) throws -> [UInt8] {
        let slot = signatureRange(ab:ab)
        guard bytes.count >= slot.upperBound else { throw mismatch }
        var copy = bytes
        for range in [0x18..<0x20,0x58..<0x6c,ab ? 0x72..<0xa0 : 0x32..<0x46,slot] {
            for i in range { copy[i] = 0 }
        }
        return sha1(copy)
    }

    static func verified(_ bytes:[UInt8], ab:Bool, guid:[UInt8]) throws -> Self {
        let digest = try catalogDigest(bytes,ab:ab)
        return try verifiedSignature(Array(bytes[signatureRange(ab:ab)]),digest:digest,ab:ab,guid:guid)
    }

    static func verifiedSignature(_ stored:[UInt8], digest:[UInt8], ab:Bool, guid:[UInt8]) throws -> Self {
        guard digest.count == 20 else { throw mismatch }
        let writer: Self
        if ab {
            guard guid.count == 8, stored.count == 57, stored.starts(with:[3,0]) else { throw mismatch }
            // The public nonce occupies 23 interleaved positions in the
            // on-disk signature. See permutation_56 in Vendor/HashAB.
            let positions = [21,11,27,10,35,6,2,4,8,39,51,25,3,41,26,43,14,44,32,7,17,0,54]
            writer = .hashAB(guid:guid,nonce:positions.map { stored[$0+2] })
        } else {
            guard stored.count == 46, stored.starts(with:[1,0]) else { throw mismatch }
            let salt = Array(stored[2..<14])
            let plain = try aes(Array(stored.dropFirst(14)),iv:[UInt8](repeating:0,count:16),decrypt:true)
            guard plain.suffix(16).elementsEqual(digest.suffix(4) + salt) else { throw mismatch }
            let iv = zip(plain.prefix(16),digest.prefix(16)).map { $0 ^ $1 }
            writer = .hash72(iv:iv,salt:salt)
        }
        guard try writer.signature(digest) == stored else { throw mismatch }
        return writer
    }

    func signature(_ digest:[UInt8]) throws -> [UInt8] {
        guard digest.count == 20 else { throw Self.mismatch }
        switch self {
        case let .hash72(iv,salt):
            guard salt.count == 12 else { throw Self.mismatch }
            return try [1,0] + salt + Self.aes(digest + salt,iv:iv)
        case let .hashAB(guid,nonce):
            guard guid.count == 8, nonce.count == 23 else { throw Self.mismatch }
            var output = [UInt8](repeating:0,count:57)
            calcHashAB(&output,digest,guid,nonce)
            guard output.starts(with:[3,0]) else { throw Self.mismatch }
            return output
        default: throw Self.mismatch
        }
    }

    func sign(_ bytes:inout [UInt8]) throws {
        switch self {
        case .unsigned: return
        case let .hash58(guid): try Hash58.writeHash(into:&bytes,firewireGUID:guid)
        case .hash72, .hashAB:
            let ab = self.isAB
            let digest = try Self.catalogDigest(bytes,ab:ab)
            bytes.replaceSubrange(Self.signatureRange(ab:ab),with:try signature(digest))
        }
    }

    private var isAB: Bool { if case .hashAB = self { return true }; return false }

    /// The firmware checks 1 KiB blocks of Locations.itdb and a signature of
    /// the digest list. Other SQLite tables must be validated independently.
    static func bookPayload(_ locations:Data) throws -> [UInt8] {
        guard !locations.isEmpty, locations.count.isMultiple(of:1024) else { throw mismatch }
        var pages = [UInt8]()
        pages.reserveCapacity(locations.count / 1024 * 20)
        try locations.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
            guard let start = bytes.baseAddress else { throw mismatch }
            var result = [UInt8](repeating:0,count:20)
            for offset in stride(from:0,to:bytes.count,by:1024) {
                _ = CC_SHA1(start.advanced(by:offset),1024,&result)
                pages += result
            }
        }
        return sha1(pages) + pages
    }

    func book(_ locations:Data) throws -> Data {
        let payload = try Self.bookPayload(locations)
        return try Data(signature(Array(payload.prefix(20))) + payload)
    }

    static func pack(_ expanded:[UInt8], header:Int) throws -> [UInt8] {
        guard header > 0xa8, header < expanded.count, expanded.count <= 128*1024*1024 else { throw PodError.invalid }
        var length = compressBound(uLong(expanded.count-header))
        var bytes = [UInt8](repeating:0,count:Int(length))
        let status = expanded.withUnsafeBufferPointer { input in
            compress2(&bytes,&length,input.baseAddress!.advanced(by:header),uLong(input.count-header),Z_DEFAULT_COMPRESSION)
        }
        guard status == Z_OK, header + Int(length) <= 64*1024*1024 else { throw PodError.invalid }
        var packed = Array(expanded.prefix(header)) + bytes.prefix(Int(length))
        packed[0xa8] = 1
        let total = UInt32(packed.count)
        for i in 0..<4 { packed[8+i] = UInt8(truncatingIfNeeded:total >> (8*i)) }
        return Array(packed)
    }
}
