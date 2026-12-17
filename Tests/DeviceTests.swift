import Foundation

@main
enum DeviceTests {
    private static func sample(in root: URL) throws -> URL {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let tool = candidates.first(where: FileManager.default.isExecutableFile) else {
            throw PodError("Install ffmpeg to generate the test sources")
        }
        let mp3 = root.appendingPathComponent("01 Track.mp3")
        let cover = root.appendingPathComponent("cover.png")
        let job = Process()
        job.executableURL = URL(fileURLWithPath: tool)
        job.arguments = [
            "-nostdin", "-v", "error", "-n",
            "-f", "lavfi", "-i", "sine=f=440:r=44100:d=1.5",
            "-f", "lavfi", "-i", "color=c=red:size=128x128",
            "-map", "0:a", "-ac", "2", "-c:a", "libmp3lame",
            "-metadata", "artist=Guest", "-metadata", "title=Sidecar", "-metadata", "album=Echo", mp3.path,
            "-map", "1:v", "-frames:v", "1", cover.path
        ]
        try job.run()
        job.waitUntilExit()
        guard job.terminationStatus == 0 else { throw PodError("Failed to generate the MP3 and cover") }
        return mp3
    }

    static func main() async {
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-Models-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }
            let mp3 = try sample(in: root)
            try await OldCatalogTests.run(sample:mp3)
            try await NanoSQLiteTests.run()
            try ShuffleTests.run()
            try ShuffleStatsTests.run()
            try OnTheGoTests.run()
            try await DeviceWriteTests.run(root, mp3: mp3)
        } catch {
            print("FAIL  \(error)")
            exit(1)
        }
    }
}
