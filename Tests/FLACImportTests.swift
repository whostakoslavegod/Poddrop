import AVFoundation
import Foundation
import MinpodKit

enum FLACImportTests {
    /// Seeded stereo noise exercises the AAC encoder's target rate even on a short clip.
    /// ffmpeg is only used to build the tagged test input, never to read or encode the result.
    private static func makeSource(at url: URL) throws {
        let job = Process()
        guard let tool = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: FileManager.default.isExecutableFile)
        else { throw PodError("ffmpeg required to generate the FLAC test fixture") }
        job.executableURL = URL(fileURLWithPath: tool)
        job.arguments = [
            "-v", "error", "-nostdin", "-n", "-f", "lavfi", "-i",
            "anoisesrc=c=pink:r=44100:d=2.98:s=57[a];anoisesrc=c=pink:r=44100:d=2.98:s=32[b];[a][b]amerge=inputs=2,aformat=sample_fmts=s16",
            "-f", "lavfi", "-i", "color=c=0x5C9967:s=128x128:d=0.1:r=1",
            "-map", "0:a:0", "-map", "1:v:0", "-ac", "2", "-c:a", "flac", "-c:v", "png",
            "-disposition:v", "attached_pic", "-metadata:s:v", "comment=Cover (front)",
            "-metadata", "title=Снег", "-metadata", "artist=Лето", "-metadata", "album_artist=Карты",
            "-metadata", "album=Дорога", "-metadata", "genre=Альт", "-metadata", "date=2001-02-03",
            "-metadata", "track=08", "-metadata", "TRACKTOTAL=11", url.path
        ]
        try job.run()
        job.waitUntilExit()
        try Integration.check(job.terminationStatus == 0, "generate tagged FLAC")
    }

    private static func pcm(_ url: URL) throws -> Data {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw PodError.file }
        try file.read(into: buffer)
        let samples = buffer.audioBufferList.pointee.mBuffers
        guard let data = samples.mData else { throw PodError.file }
        return Data(bytes: data, count: Int(samples.mDataByteSize))
    }

    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-FLAC-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let device = try Fixture.make(at: root.appendingPathComponent("Classic"))
        let store = PodStore(device, storage: root.appendingPathComponent("Mac"))
        let before = try store.currentBytes()
        let artDirectory = device.controlDir.appendingPathComponent("Artwork")
        let index = artDirectory.appendingPathComponent("ArtworkDB")
        let source = root.appendingPathComponent("01 Test.flac")
        try makeSource(at: source)
        let sourceBytes = try Data(contentsOf: source)
        let samples = try pcm(source)
        let metadata = await AudioMetadata.read(url: source)
        guard let cover = metadata.artworkData, ClassicArtwork.canDecode(cover) else { throw PodError("FLAC cover") }
        try Integration.check(FLACOptions() == FLACOptions(format: .aac, bitrate: 256), "default AAC 256")

        let initial = try store.load()
        let cancelled = Task {
            try await store.add([source], to: initial) { text in
                if text.contains(source.lastPathComponent) { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancelled.value
            throw PodError("FLAC import ignored cancellation")
        } catch is CancellationError {}
        try Integration.check(try store.currentBytes() == before && !fm.fileExists(atPath: index.path), "cancelled FLAC import")

        let rates = [128, 192, 256, 320]
        let cases = rates.map { FLACOptions(format: .aac, bitrate: $0) }
            + rates.map { FLACOptions(format: .mp3, bitrate: $0) } + [FLACOptions(format: .alac)]
        for options in cases {
            let library = try store.load()
            let report: Report
            if options == FLACOptions() {
                report = try await store.add([source], to: library) { _ in }
            } else {
                report = try await store.add([source], to: library, flac: options) { _ in }
            }
            try Integration.check(report.details.isEmpty, "FLAC import: " + report.details.joined())
            let added = try store.load()
            guard added.songs.count == initial.songs.count + 1,
                  let song = added.songs.first(where: { $0.title == "Снег" }),
                  let track = try store.editable(added).trackChunks.first(where: { $0.u32(at: 16) == song.id }),
                  let type = track.children.first(where: { $0.u32(at: 12) == MHODType.filetype.rawValue })
            else { throw PodError("FLAC track missing in iTunesDB") }
            try Integration.check(song.artist == "Лето" && song.albumArtist == "Карты" && song.album == "Дорога"
                && song.genre == "Альт" && song.year == 2001 && song.trackNumber == 8 && track.u32(at: 0x30) == 11,
                "FLAC Vorbis comments in iTunesDB")

            let url = try store.songURL(song.ipodPath)
            let asset = AVURLAsset(url: url)
            guard let audio = try await asset.loadTracks(withMediaType: .audio).first,
                  let format = try await audio.load(.formatDescriptions).first,
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
            else { throw PodError("unreadable FLAC conversion") }
            let rate = Int(try await audio.load(.estimatedDataRate) / 1000)
            let kind = String(bytes: type.trailing.dropFirst(16), encoding: .utf16LittleEndian)
            let decoded = try pcm(url)
            try Integration.check(stream.mSampleRate == 44100 && stream.mChannelsPerFrame == 2
                && decoded.count > 500_000 && decoded.contains { $0 != 0 }, "stereo audio after conversion")
            try Integration.check(track.u32(at: 0x38) == rate && track.u32(at: 0x3c) == 44100 << 16
                && song.sizeBytes == (try Data(contentsOf: url)).count && (2950...3100).contains(song.lengthMS),
                "converted audio properties in iTunesDB")
            let mp3 = options.format == .mp3
            try Integration.check(url.pathExtension == (mp3 ? "mp3" : "m4a")
                && track.u32(at: 0x18) == (mp3 ? 0x4D503320 : 0x4D344120), "MP3 / M4A container in iTunesDB")
            switch options.format {
            case .aac:
                try Integration.check(stream.mFormatID == kAudioFormatMPEG4AAC && kind == "AAC audio file"
                    && abs(rate - options.bitrate) < 32, "AAC target \(options.bitrate), measured \(rate)")
            case .mp3:
                try Integration.check(stream.mFormatID == kAudioFormatMPEGLayer3 && kind == "MPEG audio file"
                    && rate == options.bitrate, "MP3 CBR \(options.bitrate), measured \(rate)")
            case .alac:
                try Integration.check(stream.mFormatID == kAudioFormatAppleLossless && kind == "Apple Lossless audio file"
                    && decoded == samples, "bit-exact ALAC")
            }

            let images = try ClassicArtwork.records(in: Data(contentsOf: index))
            guard images.count == 1, let image = images.first else { throw PodError("FLAC artwork missing") }
            try Integration.check(song.artworkID != 0 && image.imageID == song.artworkID && image.originalSize == cover.count
                && Set(image.thumbnails.map(\.formatID)) == [1055,1060,1061], "FLAC cover in ArtworkDB")
            let slots = image.thumbnails.map { artDirectory.appendingPathComponent($0.file) }
            for (file, thumb) in zip(slots, image.thumbnails) {
                try Integration.check(try Data(contentsOf: file).count == thumb.size, "FLAC artwork thumbnail")
            }

            let other = FLACOptions(format: mp3 ? .alac : .mp3)
            let duplicate = try await store.add([source], to: added, flac: other) { _ in }
            try Integration.check(try store.load().fingerprint == added.fingerprint && duplicate.details.isEmpty,
                                  "no FLAC duplicate when changing codec")
            _ = try store.undo(added) { _ in }
            try Integration.check(try store.currentBytes() == before && (slots + [url, index]).allSatisfy { !fm.fileExists(atPath: $0.path) },
                                  "FLAC undo clears audio and artwork")
            try Integration.check(try Data(contentsOf: source) == sourceBytes, "original FLAC unchanged")
        }
        print("PASS · FLAC to AAC and MP3 at 128/192/256/320, ALAC PCM, tags, covers, duplicates, cancellation and undo")
    }
}
