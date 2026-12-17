import Foundation
import MinpodKit

enum ShuffleStatsTests {
    private struct Failure: Error { let line: Int }
    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure(line:line) }
    }

    private static func reject<T>(_ operation: () throws -> T, line: Int = #line) throws {
        do { _ = try operation() }
        catch is PodError { return }
        throw Failure(line:line)
    }

    static func run() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:work) }
        let original = try ITunesDB.read(from:Fixture.make(at:work))
        let edited = try ITunesDB.parse(Data(original.serialize()))
        let tracks = edited.trackChunks
        let added = tracks[1].deepCopy()
        // The local number of track 102 is reused, its persistent ID isn't.
        added.setU32(at:16,102)
        added.setU64(at:0x70,104)
        // Remove 102, swap the surviving slots, append a different song.
        edited.trackListHeader?.children = [tracks[2],tracks[0],added]
        for body in [PlayerLook.Body.shuffle1,.shuffle2,.shuffle3,.shuffle4] {
            let old = body == .shuffle1 || body == .shuffle2
            let width = old ? 3 : 4
            let length = old ? 18 : 32
            var header = Data(repeating:0,count:width*2)
            header[0] = 3
            header[width] = 99
            func entry(_ tag: UInt8, _ extra: Int = 0) -> Data {
                var row = Data(repeating:0,count:length+extra)
                row[0] = UInt8(row.count)
                row[old ? 12 : 8] = tag
                row[row.count-1] = tag
                return row
            }
            let source = header + entry(1) + entry(2) + entry(3,width)
            try ShuffleStats.validate(source,db:original,body:body)
            let result = try ShuffleStats.update(source,original:original,edited:edited,body:body)
            var fresh = entry(0)
            if old { fresh.replaceSubrange(3..<6,with:[255,255,255]) }
            try check(result == header + entry(3,width) + entry(1) + fresh)
            try ShuffleStats.validate(result,db:edited,body:body)
            let empty = try ShuffleStats.update(Data(),original:original,edited:edited,body:body)
            try check(empty.isEmpty)
            for broken in [Data([1]),source.dropLast(),source+Data([0])] {
                try reject { try ShuffleStats.validate(broken,db:original,body:body) }
            }
            var damaged = source
            damaged[0] = 2
            try reject { try ShuffleStats.validate(damaged,db:original,body:body) }
            damaged = source
            damaged[header.count] = UInt8(length-1)
            try reject { try ShuffleStats.validate(damaged,db:original,body:body) }
            try reject { try ShuffleStats.validate(source,db:original,body:old ? .shuffle3 : .shuffle2) }
            try reject { try ShuffleStats.validate(source,db:original,body:.classic) }
            let deleted = try ITunesDB.parse(Data(original.serialize()))
            deleted.trackListHeader?.children.removeAll()
            let cleared = try ShuffleStats.update(source,original:original,edited:deleted,body:body)
            header[0] = 0
            try check(cleared == header)
            let refilled = try ShuffleStats.update(cleared,original:deleted,edited:edited,body:body)
            header[0] = 3
            try check(refilled == header + fresh + fresh + fresh)
        }

        let order = Data([0,0,0, 2,0,0, 1,0,0])
        var state = Data([17,0,0, 0,0,0, 0,0,0, 1,0,0, 4,5,6, 9,8,7, 1,0,0])
        let moved = try ShuffleStats.playback(order:order,state:state,original:original,edited:edited,body:.shuffle1)
        try check(moved.order == Data([1,0,0, 0,0,0, 2,0,0]))
        state[6] = 1
        try check(moved.state == state)
        let reset = try ShuffleStats.playback(order:order,state:state,original:original,edited:edited,body:.shuffle2)
        state.replaceSubrange(12..<15,with:[0,0,0])
        try check(reset.state == state)
        for malformed in [Data([0]),Data([0,0,0, 1,0,0]),Data(repeating:0,count:9),Data(repeating:255,count:9)] {
            try reject { try ShuffleStats.playback(order:malformed,state:state,original:original,edited:edited,body:.shuffle2) }
        }
        let unchanged = try ShuffleStats.playback(order:nil,state:state,original:original,edited:edited,body:.shuffle4)
        try check(unchanged.order == nil && unchanged.state == state)
        added.setU32(at:16,103)
        try reject { try ShuffleStats.update(Data(),original:original,edited:edited,body:.shuffle3) }
        print("PASS  Shuffle 1–4 play history, preserved fields, order, resume and malformed sidecars")
    }
}
