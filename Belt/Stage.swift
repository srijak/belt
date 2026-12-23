import AVFoundation
import Observation
import UIKit
import BeltCore

/// What to sing: a song, a key and a stretch of it.
struct RunPlan {
    let song: PlayableSong
    let transpose: Int
    /// Notes that will be graded.
    let notes: Range<Int>
    let guideMelody: Bool

    let track: MelodyTrack
    let from: Double
    let to: Double

    init(song: PlayableSong, transpose: Int = 0, notes: Range<Int>, guideMelody: Bool = false,
         runIn: Double = 6) {
        self.song = song
        self.transpose = song.canTranspose ? transpose : 0
        self.notes = notes
        self.guideMelody = guideMelody
        track = song.track.transposed(song.canTranspose ? transpose : 0)
        from = max(0, track.notes[notes.lowerBound].start - runIn)
        to = track.notes[notes.upperBound - 1].end + 0.5
    }

    var isShort: Bool { notes.count < track.notes.count }
}

struct Take: Identifiable {
    let id = UUID()
    let plan: RunPlan
    let singer: String
    let card: ScoreCard
    let frames: [PitchFrame]
    let audio: URL?
    /// Song time of the first sample in `audio`.
    let audioStart: Double
    /// Backing in the mic, dB relative to the voice.
    let leak: Double?
    let date = Date()

    var reliable: Bool { (leak ?? -100) < Bleed.unreliableAbove }
    var coach: Coach { Coach(track: plan.track, card: card) }
}

/// Plays the backing, listens to the singer, and keeps both on one clock.
///
/// Everything is timed against the audio hardware's host clock. A sample
/// captured at host time h was sung to the backing sample that LEFT the
/// speaker then, so song time = h - inputLatency - (start + outputLatency).
@MainActor
@Observable
final class Stage {
    enum Output { case speaker, wired, bluetooth }

    private(set) var output: Output = .speaker
    private(set) var isRunning = false

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var players: [AVAudioPlayerNode] = []
    @ObservationIgnored private var zeroHost: Double?
    @ObservationIgnored private var problem: String?
    /// How the mic was opened, for error messages and the console.
    @ObservationIgnored private var micSetup = ""

    /// On speaker, Apple's voice processing cancels the backing. If it ever
    /// leaves the mic silent, Belt switches to the raw mic and remembers.
    private static var usesVoiceProcessing: Bool {
        get { !UserDefaults.standard.bool(forKey: "mic.raw") }
        set { UserDefaults.standard.set(!newValue, forKey: "mic.raw") }
    }
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Song time the singer is hearing right now.
    var now: Double? {
        zeroHost.map { AVAudioTime.seconds(forHostTime: mach_absolute_time()) - $0 }
    }

    /// Recent pitch, for drawing.
    func recentFrames(since t: Double) -> [PitchFrame] { recorder?.frames(since: t) ?? [] }
    var level: Double { recorder?.level ?? 0 }

    // MARK: Running

    /// Plays and records the plan to its end, then grades it.
    /// Throws CancellationError if the task is cancelled.
    func perform(_ plan: RunPlan, singer: String) async throws -> Take {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw Failure(message: "Belt can't hear you. Turn on Microphone for Belt in Settings.")
        }
        let recorder = Recorder()
        try await run(plan, recorder: recorder)
        let r = recorder.finish()
        guard !r.frames.isEmpty else { throw Failure(message: "No sound came from the microphone. Try again.") }

        let accompanied = plan.song.hasBacking || plan.guideMelody
        let scorer = Scorer(keyPolicy: accompanied ? .octaveOnly : .anyKey,
                            trustClock: accompanied && output != .bluetooth)
        let track = plan.track, notes = plan.notes, onSpeaker = output == .speaker
        let (card, leak) = await Task.detached(priority: .userInitiated) {
            (scorer.grade(track: track, frames: r.frames, range: notes),
             accompanied && onSpeaker ? Bleed.level(frames: r.frames, track: track, range: notes) : nil)
        }.value
        return Take(plan: plan, singer: singer, card: card, frames: r.frames,
                    audio: r.url, audioStart: r.start, leak: leak)
    }

    /// Plays the stretch with the melody on top. No microphone.
    func demonstrate(_ plan: RunPlan) async throws {
        try await run(plan, recorder: nil)
    }

    private func run(_ plan: RunPlan, recorder: Recorder?) async throws {
        stop()
        problem = nil
        do {
            try await start(plan, recorder: recorder)
            let firstNote = plan.track.notes[plan.notes.lowerBound].start
            while let t = now, t < plan.to {
                try await Task.sleep(for: .milliseconds(40))
                if let problem { throw Failure(message: problem) }
                if let recorder { try checkMic(recorder, at: t, from: plan.from, firstNote: firstNote) }
            }
            if let recorder { print("Belt mic:", describe(recorder, since: firstNote)) }
            // Let the last samples arrive.
            if recorder != nil { try await Task.sleep(for: .milliseconds(250)) }
        } catch {
            stop()
            throw error
        }
        stop()
    }

    /// Stops a take the mic isn't hearing, rather than grading silence.
    private func checkMic(_ recorder: Recorder, at t: Double, from: Double, firstNote: Double) throws {
        let noBuffers = t > from + 2 && recorder.buffers == 0
        // 0.001 is -60 dB: quieter than a phone in a quiet room with the raw mic.
        let deaf = t > firstNote + 5 && recorder.peak(since: firstNote) < 0.001
        guard noBuffers || deaf else { return }
        let detail = describe(recorder, since: firstNote)
        print("Belt mic, giving up:", detail)
        var advice = "Check that nothing covers the bottom of the phone, then start again."
        if output == .speaker {
            Self.usesVoiceProcessing.toggle()
            advice = "I've switched to a different microphone mode. Start again."
        }
        throw Failure(message: "Belt isn't hearing you. \(advice)\n\n\(detail)")
    }

    private func describe(_ r: Recorder, since t: Double) -> String {
        let peak = r.peak(since: t)
        let db = peak > 0 ? "\(Int(20 * log10(peak))) dB" : "silent"
        return "\(micSetup), \(r.buffers) buffers, peak \(db)"
    }

    private func start(_ plan: RunPlan, recorder: Recorder?) async throws {
        let session = AVAudioSession.sharedInstance()
        func processed(_ o: Output) -> Bool { o == .speaker && Self.usesVoiceProcessing }
        if recorder != nil {
            // A2DP only: allowing HFP would drop Bluetooth to phone-call
            // quality. The phone's own mic is used instead.
            // .measurement is the raw mic, as in Held.
            try session.setCategory(.playAndRecord,
                                    mode: processed(Self.currentOutput) ? .default : .measurement,
                                    options: [.defaultToSpeaker, .allowBluetoothA2DP])
        } else {
            try session.setCategory(.playback, mode: .default)
        }
        try await AudioSwitch.on()
        output = Self.output(of: session)

        let engine = AVAudioEngine()
        self.engine = engine
        self.recorder = recorder

        if recorder != nil {
            let wanted = processed(output)
            // The route can change as the session starts.
            try? session.setMode(wanted ? .default : .measurement)
            var on = false
            if wanted {
                // Echo cancellation is what makes speaker singing gradeable.
                // It must be switched on before anything is connected. Its
                // automatic gain stays on: without it the voice is faint, and
                // pitch doesn't care about volume.
                do { try engine.inputNode.setVoiceProcessingEnabled(true); on = true }
                catch { try? session.setMode(.measurement) }
            }
            let f = engine.inputNode.outputFormat(forBus: 0)
            let port = session.currentRoute.inputs.first?.portName ?? "no input"
            micSetup = "\(port), \(on ? "voice processing" : "raw"), \(Int(f.sampleRate)) Hz, \(f.channelCount) ch, out \(output)"
        }

        let loud: Float = recorder != nil && output == .speaker ? 0.5 : 0.9
        var toStart: [AVAudioPlayerNode] = []
        // While grading on speaker the melody is plucked, never sustained:
        // the phone would happily score its own speaker.
        let melody: Melody = recorder == nil ? .full
            : !plan.guideMelody ? .off
            : output == .speaker ? .plucked : .full
        for part in try await parts(plan, melody: melody) {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: part.format)
            node.volume = loud * part.gain
            Self.schedule(part.content, on: node)
            toStart.append(node)
        }
        try Task.checkCancellation()

        if let recorder { try recorder.attach(to: engine.inputNode) }
        // A silent engine still needs its output side alive to run.
        _ = engine.mainMixerNode
        engine.prepare()
        try engine.start()

        let startHost = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.3)
        let when = AVAudioTime(hostTime: startHost)
        for n in toStart { n.play(at: when) }
        players = toStart
        let zero = AVAudioTime.seconds(forHostTime: startHost) + session.outputLatency - plan.from
        zeroHost = zero
        recorder?.setClock(zero: zero + session.inputLatency)

        isRunning = true
        UIApplication.shared.isIdleTimerDisabled = true
        watch()
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        players.forEach { $0.stop() }
        players = []
        if let engine {
            recorder?.detach(from: engine.inputNode)
            engine.stop()
            AudioSwitch.off()
        }
        engine = nil
        recorder = nil
        zeroHost = nil
        if isRunning { UIApplication.shared.isIdleTimerDisabled = false }
        isRunning = false
    }

    private func watch() {
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ message: @escaping @Sendable (Notification) -> String?) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let m = message(n) else { return }
                MainActor.assumeIsolated { self?.problem = m }
            })
        }
        on(AVAudioSession.interruptionNotification) { _ in "Something else took over the audio. Start again." }
        on(AVAudioSession.routeChangeNotification) { n in
            let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            return reason == .oldDeviceUnavailable || reason == .newDeviceAvailable
                ? "Headphones changed mid-song. Start again." : nil
        }
        on(UIApplication.didEnterBackgroundNotification) { _ in "Belt went to the background. Start again." }
    }

    /// Where sound would go if a song started now.
    static var currentOutput: Output { output(of: .sharedInstance()) }

    /// Recordings are only needed until the next launch.
    static func clearOldTakes() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent.hasPrefix("take-") { try? fm.removeItem(at: f) }
    }

    private static func output(of session: AVAudioSession) -> Output {
        let types = session.currentRoute.outputs.map(\.portType)
        if types.contains(where: { [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .airPlay, .carAudio].contains($0) }) {
            return .bluetooth
        }
        if types.contains(where: { [.builtInSpeaker, .builtInReceiver].contains($0) }) { return .speaker }
        return .wired
    }

    // MARK: What to play

    private struct Part {
        enum Content {
            case buffer(AVAudioPCMBuffer)
            case file(AVAudioFile, start: AVAudioFramePosition, count: AVAudioFrameCount)
        }
        let content: Content
        let format: AVAudioFormat
        var gain: Float = 1
    }

    /// Not async on purpose. Inside an async function Swift picks the versions
    /// of these calls that wait for playback to finish.
    private static func schedule(_ content: Part.Content, on node: AVAudioPlayerNode) {
        switch content {
        case .buffer(let b):
            node.scheduleBuffer(b, at: nil, completionHandler: nil)
        case .file(let f, let start, let count):
            node.scheduleSegment(f, startingFrame: start, frameCount: count, at: nil, completionHandler: nil)
        }
    }

    private enum Melody { case off, plucked, full }

    private func parts(_ plan: RunPlan, melody: Melody) async throws -> [Part] {
        var out: [Part] = []
        var vocal: URL?
        switch plan.song.source {
        case .bundled(let s):
            let (from, to, key) = (plan.from, plan.to, plan.transpose)
            let sr = 44_100.0
            let samples = await Task.detached(priority: .userInitiated) { () -> [Float] in
                let all = Synth.backing(s, transpose: key, sampleRate: sr)
                let a = min(all.count, Int(from * sr)), b = min(all.count, Int(to * sr))
                return Array(all[a..<max(a, b)])
            }.value
            out += try Self.part(samples, sampleRate: sr)
        case .recorded(let v, let backing):
            vocal = v
            if let backing { out += try Self.part(backing, from: plan.from, to: plan.to) }
        }
        guard melody != .off else { return out }
        // The real vocal is the better teacher when there is one, but it
        // can't follow a key change.
        if melody == .full, let vocal, plan.transpose == 0 {
            out += try Self.part(vocal, from: plan.from, to: plan.to)
        } else {
            let (track, from, to) = (plan.track, plan.from, plan.to)
            let samples = await Task.detached(priority: .userInitiated) {
                melody == .plucked
                    ? Synth.pluckedGuide(track, from: from, to: to, sampleRate: 44_100)
                    : Synth.guide(track, from: from, to: to, sampleRate: 44_100)
            }.value
            out += try Self.part(samples, sampleRate: 44_100)
        }
        return out
    }

    private static func part(_ samples: [Float], sampleRate: Double) throws -> [Part] {
        guard !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buffer.floatChannelData
        else { return [] }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: samples.count) }
        return [Part(content: .buffer(buffer), format: format)]
    }

    private static func part(_ url: URL, from: Double, to: Double) throws -> [Part] {
        let file = try AVAudioFile(forReading: url)
        let sr = file.processingFormat.sampleRate
        let start = AVAudioFramePosition(from * sr)
        let end = min(file.length, AVAudioFramePosition(to * sr))
        guard end > start else { return [] }
        return [Part(content: .file(file, start: start, count: AVAudioFrameCount(end - start)),
                     format: file.processingFormat)]
    }
}

/// Turns the audio session on and off away from the main thread, where it
/// can freeze the screen. One queue, so an "off" from the last song can never
/// land after the "on" for the next.
enum AudioSwitch {
    private static let queue = DispatchQueue(label: "belt.audio-switch", qos: .userInitiated)

    static func on() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }

    static func off() {
        queue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

/// Receives microphone buffers on the audio system's thread, tracks pitch
/// on its own queue and writes the take to disk. Not on the main actor.
final class Recorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "belt.recorder", qos: .userInitiated)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var stored: [PitchFrame] = []
    private var latestLevel = 0.0
    private var zero: Double?
    private var received = 0

    // Touched only on `queue`.
    private var tracker: PitchTracker?
    private var sampleRate = 48_000.0
    private var startTime: Double?
    private var samplesSeen = 0
    private var file: AVAudioFile?
    private var format: AVAudioFormat?
    private let url = FileManager.default.temporaryDirectory.appending(path: "take-\(UUID().uuidString).m4a")

    /// Host-clock seconds, input latency included, at which song time is 0.
    func setClock(zero z: Double) {
        lock.lock(); zero = z; lock.unlock()
    }

    func attach(to input: AVAudioInputNode) throws {
        let f = input.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0 else {
            throw Failure(message: "The microphone isn't available. Is another app using it?")
        }
        let sr = f.sampleRate
        queue.sync {
            sampleRate = sr
            tracker = PitchTracker(sampleRate: sr)
            format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: 1,
            ]
            file = try? AVAudioFile(forWriting: url, settings: settings)
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: f) { [weak self] buffer, time in
            guard let self, let ch = buffer.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: ch, count: Int(buffer.frameLength)))
            // Without a timestamp, assume the buffer ended just now.
            let host = time.isHostTimeValid
                ? AVAudioTime.seconds(forHostTime: time.hostTime)
                : AVAudioTime.seconds(forHostTime: mach_absolute_time()) - Double(samples.count) / sr
            self.lock.lock(); self.received += 1; self.lock.unlock()
            self.queue.async { self.ingest(samples, host: host) }
        }
    }

    func detach(from input: AVAudioInputNode) {
        input.removeTap(onBus: 0)
    }

    private func ingest(_ samples: [Float], host: Double) {
        lock.lock(); let z = zero; lock.unlock()
        // Sound before the clock is set is before the song. Drop it.
        guard let z, let tracker else { return }
        let t = host - z
        if startTime == nil { startTime = t }
        // If the system skipped buffers, fill the hole. Otherwise every
        // later note would read as early.
        let expected = startTime! + Double(samplesSeen) / sampleRate
        let gap = t - expected
        if gap > 0.02, gap < 5 {
            append([Float](repeating: 0, count: Int(gap * sampleRate)), tracker)
        }
        append(samples, tracker)
    }

    private func append(_ samples: [Float], _ tracker: PitchTracker) {
        samplesSeen += samples.count
        let base = startTime ?? 0
        let new = tracker.process(samples).map { PitchFrame(t: $0.t + base, midi: $0.midi, level: $0.level) }
        lock.lock()
        stored += new
        if let l = new.last?.level { latestLevel = l }
        lock.unlock()
        write(samples)
    }

    private func write(_ samples: [Float]) {
        guard let file, let format, !samples.isEmpty,
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = b.floatChannelData else { return }
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: samples.count) }
        try? file.write(from: b)
    }

    func frames(since t: Double) -> [PitchFrame] {
        lock.lock(); defer { lock.unlock() }
        var i = stored.count
        while i > 0, stored[i - 1].t >= t { i -= 1 }
        return Array(stored[i...])
    }

    /// Buffers the mic has delivered, whatever was in them.
    var buffers: Int {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    func peak(since t: Double) -> Double { frames(since: t).reduce(0) { max($0, $1.level) } }

    var level: Double {
        lock.lock(); defer { lock.unlock() }
        return latestLevel
    }

    /// Call after the tap is gone. Waits for queued audio, closes the file.
    func finish() -> (frames: [PitchFrame], url: URL?, start: Double) {
        queue.sync {
            let wrote = file != nil && samplesSeen > 0
            file = nil  // closes it
            lock.lock(); defer { lock.unlock() }
            return (stored, wrote ? url : nil, startTime ?? 0)
        }
    }
}

/// Plays back moments of a finished take, on its own or after the original.
@MainActor
@Observable
final class Replay {
    enum Side { case original, you }
    private(set) var playing: Int?
    private(set) var side: Side = .you
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// `tag` identifies the row whose button should show Stop. Times are
    /// song time; the singer's own lag is added for their half.
    func toggle(_ take: Take, from: Double, to: Double, tag: Int, compare: Bool) {
        if playing == tag { stop(); return }
        stop()
        playing = tag
        task = Task { [weak self] in
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? await AudioSwitch.on()
            if compare {
                self?.side = .original
                if let (url, start) = await Self.original(take, from: from, to: to) {
                    await self?.play(url, at: start, for: to - from)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            if !Task.isCancelled, let url = take.audio {
                self?.side = .you
                await self?.play(url, at: from + take.card.lag - take.audioStart, for: to - from)
            }
            if !Task.isCancelled { self?.stop() }
        }
    }

    private func play(_ url: URL, at start: Double, for seconds: Double) async {
        guard !Task.isCancelled, let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.currentTime = max(0, start)
        player = p
        p.play()
        try? await Task.sleep(for: .seconds(max(0.2, seconds + min(0, start))))
        p.stop()
    }

    /// The real voice when there is one, otherwise the melody as a tone.
    private static func original(_ take: Take, from: Double, to: Double) async -> (URL, Double)? {
        if case .recorded(.some(let vocal), _) = take.plan.song.source, take.plan.transpose == 0 {
            return (vocal, from)
        }
        let track = take.plan.track
        let samples = await Task.detached { Synth.guide(track, from: from, to: to, sampleRate: 44_100) }.value
        let url = FileManager.default.temporaryDirectory.appending(path: "take-guide.caf")
        try? FileManager.default.removeItem(at: url)
        guard (try? AudioFiles.write([samples], to: url, sampleRate: 44_100, compressed: false)) != nil else { return nil }
        return (url, 0)
    }

    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        playing = nil
    }
}
