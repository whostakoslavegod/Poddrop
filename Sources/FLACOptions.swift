import AVFoundation
import Foundation

struct FLACOptions: Equatable, Sendable {
    enum Format: String, CaseIterable, Sendable {
        case aac = "AAC"
        case mp3 = "MP3"
        case alac = "ALAC"
        var ext: String { self == .mp3 ? "mp3" : "m4a" }
        var codec: AudioFormatID {
            switch self {
            case .aac: kAudioFormatMPEG4AAC
            case .mp3: kAudioFormatMPEGLayer3
            case .alac: kAudioFormatAppleLossless
            }
        }
    }
    static let rates = [128, 192, 256, 320]
    let format: Format
    let bitrate: Int

    init(format: Format = .aac, bitrate: Int? = nil) {
        self.format = format
        if let bitrate, Self.rates.contains(bitrate) {
            self.bitrate = bitrate
        } else {
            self.bitrate = format == .mp3 ? 320 : 256
        }
    }

    static func saved(_ format: Format? = nil, in defaults: UserDefaults = .standard) -> Self {
        let selection = format ?? Format(rawValue: defaults.string(forKey: "flacFormat") ?? "") ?? .aac
        return Self(format: selection, bitrate: defaults.integer(forKey: "flacRate." + selection.rawValue))
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(format.rawValue, forKey: "flacFormat")
        if format != .alac { defaults.set(bitrate, forKey: "flacRate." + format.rawValue) }
    }

    private func run(_ tool: URL, _ args: [String]) async throws {
        try Task.checkCancellation()
        let job = Process()
        job.executableURL = tool
        job.arguments = args
        job.standardInput = FileHandle.nullDevice
        job.standardOutput = FileHandle.nullDevice
        job.standardError = FileHandle.nullDevice
        try job.run()
        do {
            while job.isRunning {
                #if PODDROP_LEGACY
                try legacyPause(0.05)
                #else
                try await Task.sleep(for: .milliseconds(50))
                #endif
            }
            try Task.checkCancellation()
        } catch {
            if job.isRunning { job.terminate() }
            job.waitUntilExit()
            throw error
        }
        guard job.terminationReason == .exit, job.terminationStatus == 0 else {
            throw PodError(tr("не удалось преобразовать в \(format.rawValue)", "could not convert to \(format.rawValue)"))
        }
    }

    func convert(_ url: URL, to output: URL, sampleRate: UInt32) async throws {
        let converter = URL(fileURLWithPath: "/usr/bin/afconvert")
        switch format {
        case .aac:
            try await run(converter, ["-f", "m4af", "-d", "aac@44100", "-b", String(bitrate * 1000),
                                      "-c", "2", url.path, output.path])
        case .alac:
            // Apple Lossless flag 1 encodes 16-bit samples. Preserve the two standard
            // CD and video clocks, mapping higher rates into the corresponding family.
            let rate = sampleRate > 0 && sampleRate.isMultiple(of: 48_000) ? 48_000 : 44_100
            try await run(converter, ["-f", "m4af", "-d", "alac@\(rate)/1", "-c", "2", url.path, output.path])
        case .mp3:
            guard let lame = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("lame"),
                  FileManager.default.isExecutableFile(atPath: lame.path) else {
                throw PodError(tr("не найден кодировщик MP3. Переустановите Poddrop", "MP3 encoder missing. Reinstall Poddrop"))
            }
            let pcm = output.deletingPathExtension().appendingPathExtension("wav")
            defer { try? FileManager.default.removeItem(at: pcm) }
            try await run(converter, ["-f", "WAVE", "-d", "LEI16@44100", "-c", "2", url.path, pcm.path])
            try await run(lame, ["--silent", "--cbr", "-b", String(bitrate), pcm.path, output.path])
        }
        // Verify the actual stream rather than assuming a successful exit means
        // the intended codec is present in the M4A or MP3 container.
        let asset = AVURLAsset(url: output)
        guard let audio = try await Self.stream(in: asset),
              audio.mFormatID == format.codec, audio.mChannelsPerFrame == 2,
              audio.mSampleRate == 44100 || audio.mSampleRate == 48000 else {
            throw PodError(tr("не удалось проверить формат \(format.rawValue)", "could not verify the \(format.rawValue) stream"))
        }
    }

    static func stream(in asset: AVAsset) async throws -> AudioStreamBasicDescription? {
        #if PODDROP_LEGACY
        guard let track = asset.tracks(withMediaType: .audio).first,
              let description = (track.formatDescriptions as? [CMAudioFormatDescription])?.first else { return nil }
        #else
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let description = try await track.load(.formatDescriptions).first else { return nil }
        #endif
        return CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
    }
}
