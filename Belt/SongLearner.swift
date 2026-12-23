import AVFoundation
import Observation
import UIKit
import BeltCore

/// Turns a recording of a full song into something Belt can grade:
/// split off the voice, write down its melody, keep the rest as backing.
@MainActor
@Observable
final class SongLearner {
    enum Step: Equatable {
        case idle, model, reading, splitting(Double), melody, saving
    }

    private(set) var step = Step.idle
    nonisolated static let longest = 480.0

    /// Returns the new song's id. Throws CancellationError if cancelled.
    func learn(_ url: URL, title: String, artist: String) async throws -> String {
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            step = .idle
        }
        step = .model
        try await VoiceModel.fetchIfNeeded()
        step = .reading

        let report: @Sendable (Step) -> Void = { [weak self] s in Task { @MainActor [weak self] in
            // Reports arrive late; don't let one undo the reset above.
            if self?.step != .idle { self?.step = s }
        } }
        let work = Task.detached(priority: .userInitiated) { () throws -> String in
            var (left, right) = try AudioFiles.read(url, maxSeconds: Self.longest)
            report(.splitting(0))
            let voice: (left: [Float], right: [Float]) = try {
                // Scoped so the network's memory goes before the next step.
                let network = try VoiceModel.load()
                return try Separator().vocals(left: left, right: right, network: network) { p in
                    try Task.checkCancellation()
                    report(.splitting(p))
                }
            }()

            report(.melody)
            var mono = voice.left
            for i in mono.indices { mono[i] = (mono[i] + voice.right[i]) / 2 }
            guard MelodyExtractor.hasVoice(mono, mixLeft: left, mixRight: right) else {
                throw Failure(message: "There's no singing in that, only instruments.")
            }
            let melody = try MelodyExtractor.extract(voice: mono, sampleRate: Separator.sampleRate) { _ in
                try Task.checkCancellation()
            }
            guard melody.quality != .none else {
                throw Failure(message: "Belt couldn't find a sung melody in that. Rap won't work, and a live or noisy recording may not.")
            }

            report(.saving)
            // The backing is whatever the voice wasn't.
            for i in left.indices { left[i] -= voice.left[i]; right[i] -= voice.right[i] }
            Self.level(&mono, to: 0.9)
            Self.level(&left, &right, to: 0.7)
            return try SavedSong.save(title: title, artist: artist, melody: melody,
                                      vocal: [mono], backing: [left, right])
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private nonisolated static func level(_ x: inout [Float], to peak: Float) {
        var none: [Float] = []
        level(&x, &none, to: peak)
    }

    private nonisolated static func level(_ x: inout [Float], _ y: inout [Float], to peak: Float) {
        var top: Float = 0
        for v in x { top = max(top, abs(v)) }
        for v in y { top = max(top, abs(v)) }
        guard top > 1e-4 else { return }
        let g = peak / top
        for i in x.indices { x[i] *= g }
        for i in y.indices { y[i] *= g }
    }

    /// Title and artist from the file's tags, or its name.
    nonisolated static func describe(_ url: URL) async -> (title: String, artist: String) {
        var title = url.deletingPathExtension().lastPathComponent, artist = ""
        let items = (try? await AVURLAsset(url: url).load(.commonMetadata)) ?? []
        for i in items {
            guard let v = try? await i.load(.stringValue), !v.isEmpty else { continue }
            if i.commonKey == .commonKeyTitle { title = v }
            if i.commonKey == .commonKeyArtist { artist = v }
        }
        return (title, artist)
    }
}

/// Records a song playing nearby.
@MainActor
@Observable
final class RoomListener {
    private(set) var isListening = false
    @ObservationIgnored private var recorder: AVAudioRecorder?
    let url = FileManager.default.temporaryDirectory.appending(path: "take-room.wav")

    var seconds: Double { recorder?.currentTime ?? 0 }

    /// 0...1 for a meter.
    var level: Double {
        guard let r = recorder else { return 0 }
        r.updateMeters()
        return min(1, max(0, (Double(r.averagePower(forChannel: 0)) + 55) / 45))
    }

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw Failure(message: "Belt can't hear the room. Turn on Microphone for Belt in Settings.")
        }
        let session = AVAudioSession.sharedInstance()
        // .measurement: voice processing would strip out the very music we
        // want. .mixWithOthers: if the song is playing on this phone, don't
        // stop it.
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)
        let r = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Separator.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ])
        r.isMeteringEnabled = true
        guard r.record(forDuration: SongLearner.longest) else { throw Failure(message: "Recording wouldn't start. Try again.") }
        recorder = r
        isListening = true
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// True if it stopped by itself: a phone call, or the time limit.
    var stoppedEarly: Bool { isListening && recorder?.isRecording == false }

    func stop() {
        recorder?.stop()
        recorder = nil
        guard isListening else { return }
        isListening = false
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
