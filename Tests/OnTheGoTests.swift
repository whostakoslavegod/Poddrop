import Foundation
import MinpodKit

enum OnTheGoTests {
    private struct Failure: Error { let line: Int }
    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure(line:line) }
    }

    static func run() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:work) }
        let original = try ITunesDB.read(from:Fixture.make(at:work))
        original.trackChunks[0].setU32(at:0xD0,2) // A movie is still an MHIT slot.
        let edited = try ITunesDB.parse(Data(original.serialize()))
        let tracks = edited.trackChunks
        let added = tracks[1].deepCopy()
        added.setU64(at:0x70,104) // Reuse the deleted local ID without inheriting its membership.
        edited.trackListHeader?.children = [tracks[2],added,tracks[0]]
        let blank = try ITunesDB.parse(Data(original.serialize()))
        blank.trackListHeader?.children.removeAll()

        func remap(_ bytes: Data, to target: ITunesDB) throws -> Data {
            try OnTheGo.update(bytes,original:original,edited:target)
        }
        func reject(_ bytes: Data, line: Int = #line) throws {
            do { _ = try remap(bytes,to:edited) }
            catch is PodError { return }
            throw Failure(line:line)
        }
        let empty = try remap(Data(),to:edited)
        try check(empty.isEmpty)
        for reversed in [false,true] {
            for extended in [false,true] {
                func file(_ entries: [(UInt32,UInt8)]) -> Data {
                    var data = Data((reversed ? "ophm" : "mhpo").utf8)
                    func append(_ value: UInt32) {
                        let number = reversed ? value.bigEndian : value.littleEndian
                        withUnsafeBytes(of:number) { data.append(contentsOf:$0) }
                    }
                    append(extended ? 24 : 20)
                    append(extended ? 8 : 4)
                    append(UInt32(entries.count))
                    append(0x12345678)
                    if extended { append(0xA1B2C3D4) }
                    for (slot,tag) in entries {
                        append(slot)
                        if extended { data.append(contentsOf:[tag,0,1,2]) }
                    }
                    return data
                }
                let source = file([(2,1),(0,2),(2,3),(1,4)])
                let same = try remap(source,to:original)
                try check(same == source)
                let output = try remap(source,to:edited)
                try check(output == file([(0,1),(2,2),(0,3)]))
                let cleared = try remap(source,to:blank)
                try check(cleared == file([]))
                try reject(file([(0,1),(3,2)]))
                try reject(source.dropLast())
                try reject(source+Data([0]))
                try reject(Data(source.prefix(16)))
                for pos in [0,4,8,12] {
                    var invalid = source
                    invalid.replaceSubrange(pos..<(pos+4),with:[0,0,0,0])
                    try reject(invalid)
                    invalid.replaceSubrange(pos..<(pos+4),with:[255,255,255,255])
                    try reject(invalid)
                }
            }
        }
        print("PASS  On-The-Go playlist positions, repeated tracks, byte order, extensions and invalid files")
    }
}
