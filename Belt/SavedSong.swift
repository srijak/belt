import AVFoundation
import BeltCore

/// A song learned on this phone: melody, voice and backing in one folder.
struct SavedSong {
    let id: String
    let title: String
    let artist: String
    let added: Date
    let quality: MelodyExtractor.Quality
    let track: MelodyTrack

    var vocal: URL { Self.folder(id).appending(path: "vocal.m4a") }
    var backing: URL { Self.folder(id).appending(path: "backing.m4a") }

    private struct Card: Codable {
        let title: String
        let artist: String
        let added: Date
        let quality: MelodyExtractor.Quality
        let track: MelodyTrack
    }

    private static var root: URL { URL.documentsDirectory.appending(path: "Mine") }
    private static func folder(_ id: String) -> URL { root.appending(path: id) }

    static func all() -> [SavedSong] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return ids.compactMap { id in
            // song.json is written last, so a half-saved song is never listed.
            guard let d = try? Data(contentsOf: folder(id).appending(path: "song.json")),
                  let c = try? JSONDecoder().decode(Card.self, from: d) else { return nil }
            return SavedSong(id: id, title: c.title, artist: c.artist, added: c.added, quality: c.quality, track: c.track)
        }
        .sorted { $0.added > $1.added }
    }

    static func save(title: String, artist: String, melody: MelodyExtractor.Result,
                     vocal: [[Float]], backing: [[Float]]) throws -> String {
        let id = UUID().uuidString
        let dir = folder(id)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try AudioFiles.write(vocal, to: dir.appending(path: "vocal.m4a"), sampleRate: Separator.sampleRate)
            try AudioFiles.write(backing, to: dir.appending(path: "backing.m4a"), sampleRate: Separator.sampleRate)
            let card = Card(title: title, artist: artist, added: Date(), quality: melody.quality,
                            track: MelodyTrack(title: title, artist: artist, notes: melody.notes))
            try JSONEncoder().encode(card).write(to: dir.appending(path: "song.json"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return id
    }

    static func delete(id: String) {
        try? FileManager.default.removeItem(at: folder(id))
    }
}

enum AudioFiles {
    /// Whole file as 44.1 kHz stereo. Mono becomes two equal channels.
    static func read(_ url: URL, maxSeconds: Double) throws -> (left: [Float], right: [Float]) {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            throw Failure(message: "Belt can't read that file. Songs from Apple Music are copy-protected; MP3, M4A and WAV files you own will work.")
        }
        let inFormat = file.processingFormat
        guard Double(file.length) / inFormat.sampleRate <= maxSeconds else {
            throw Failure(message: "That's over \(Int(maxSeconds / 60)) minutes long. Trim it to one song first.")
        }
        guard let outFormat = AVAudioFormat(standardFormatWithSampleRate: Separator.sampleRate, channels: 2),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 32_768),
              let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 65_536)
        else { throw Failure(message: "Belt can't convert that file's audio format.") }

        // Be explicit: by default mono can land in one ear and surround can
        // lose the centre channel, which is where the singer is.
        if inFormat.channelCount == 1 { converter.channelMap = [0, 0] }
        if inFormat.channelCount > 2 { converter.downmix = true }

        var left: [Float] = [], right: [Float] = []
        var readError: Error?
        while true {
            try Task.checkCancellation()
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
                guard file.framePosition < file.length else { outStatus.pointee = .endOfStream; return nil }
                do { try file.read(into: input) } catch { readError = error; outStatus.pointee = .endOfStream; return nil }
                outStatus.pointee = .haveData
                return input
            }
            if let e = readError ?? conversionError { throw e }
            if let ch = output.floatChannelData, output.frameLength > 0 {
                let n = Int(output.frameLength)
                left += UnsafeBufferPointer(start: ch[0], count: n)
                right += UnsafeBufferPointer(start: ch[1], count: n)
            }
            if status == .endOfStream || status == .error || output.frameLength == 0 { break }
        }
        guard left.count > Int(Separator.sampleRate * 5) else { throw Failure(message: "That's too short to be a song.") }
        return (left, right)
    }

    static func write(_ channels: [[Float]], to url: URL, sampleRate: Double, compressed: Bool = true) throws {
        let count = channels[0].count
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels.count]
        if compressed {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = 64_000 * channels.count
        } else {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
        }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let block = 65_536
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels.count)),
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)),
              let data = b.floatChannelData else { throw Failure(message: "Couldn't save the audio.") }
        var i = 0
        while i < count {
            let n = min(block, count - i)
            for (c, x) in channels.enumerated() {
                x.withUnsafeBufferPointer { data[c].update(from: $0.baseAddress! + i, count: n) }
            }
            b.frameLength = AVAudioFrameCount(n)
            try file.write(from: b)
            i += n
        }
    }
}
