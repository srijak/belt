import SwiftUI
import UniformTypeIdentifiers
import BeltCore

/// Any song, from a file or from the air.
struct AddSongView: View {
    /// Called with the new song's id.
    let onAdded: (String) -> Void

    private enum Stage { case choose, listening, naming(URL), learning }

    @Environment(\.dismiss) private var dismiss
    @State private var stage = Stage.choose
    @State private var picking = false
    @State private var listener = RoomListener()
    @State private var learner = SongLearner()
    @State private var title = ""
    @State private var artist = ""
    @State private var error: String?
    @State private var work: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Spacer()
                Button { leave() } label: { Image(systemName: "xmark").font(.title3.bold()).padding(10) }
                    .accessibilityLabel("Close")
            }
            switch stage {
            case .choose: choose
            case .listening: listening
            case .naming(let url): naming(url)
            case .learning: learning
            }
        }
        .padding(20)
        .stageBackground()
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): take(url)
            case .failure(let e): error = Failure.text(e)
            }
        }
        .onDisappear { work?.cancel(); listener.stop() }
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Add a song").font(.score(38))
            Text("Belt splits off the voice, writes down the tune, and keeps the band for you to sing over.")
                .foregroundStyle(Color.dim)
            option("Choose a file", "MP3, M4A or WAV. The fairest scores.", icon: "folder.fill") { picking = true }
            option("Play it out loud", "Belt listens to a speaker. Works with any app, but the tune is less exact.", icon: "ear.fill") {
                error = nil
                Task {
                    do { try await listener.start(); stage = .listening } catch { self.error = Failure.text(error) }
                }
            }
            if let error { Text(error).foregroundStyle(Color.close) }
            Spacer()
        }
    }

    private func option(_ name: String, _ detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.title2).foregroundStyle(Color.voice).frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.title3.weight(.semibold))
                    Text(detail).font(.footnote).foregroundStyle(Color.dim).multilineTextAlignment(.leading)
                }
            }
            .card()
        }
        .buttonStyle(.plain)
    }

    private var listening: some View {
        VStack(spacing: 24) {
            Text("Play the song now").font(.score(38))
            Text("Start it from the top, near the phone, at a normal volume. Nobody sing yet.")
                .multilineTextAlignment(.center).foregroundStyle(Color.dim)
            Spacer()
            TimelineView(.animation) { _ in
                let level = listener.level, s = Int(listener.seconds)
                VStack(spacing: 20) {
                    Circle().fill(Color.voice.opacity(0.3 + 0.7 * level))
                        .frame(width: 90 + 110 * level, height: 90 + 110 * level)
                        .frame(width: 210, height: 210)
                    Text(String(format: "%d:%02d", s / 60, s % 60)).font(.score(44)).monospacedDigit()
                }
            }
            Spacer()
            Button("The song's over") { finishListening() }.buttonStyle(BigButton())
        }
        .frame(maxWidth: .infinity)
        .task {
            // A phone call or the time limit ends the recording on its own.
            while !Task.isCancelled {
                if listener.stoppedEarly { finishListening(); return }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func finishListening() {
        guard listener.isListening else { return }
        listener.stop()
        title = ""
        artist = ""
        stage = .naming(listener.url)
    }

    private func naming(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("What is it?").font(.score(38))
            TextField("Title", text: $title).card()
            TextField("Artist", text: $artist).card()
            Text(VoiceModel.isReady ? "This takes a few minutes. Keep Belt open."
                                    : "This takes a few minutes. Keep Belt open. The first time, it also downloads a 13 MB voice model.")
                .font(.footnote).foregroundStyle(Color.dim)
            if let error { Text(error).foregroundStyle(Color.close) }
            Spacer()
            Button("Learn it") { learn(url) }
                .buttonStyle(BigButton())
                .disabled(title.isEmpty)
                .opacity(title.isEmpty ? 0.4 : 1)
        }
    }

    private var learning: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.score(38))
            Spacer()
            switch learner.step {
            case .splitting(let p):
                Text("Pulling the voice out").font(.title2.weight(.semibold))
                ProgressView(value: p).tint(.voice)
            case .model: waiting("Getting the voice model")
            case .melody: waiting("Writing down the tune")
            case .saving: waiting("Saving")
            case .idle, .reading: waiting("Reading the song")
            }
            Spacer()
        }
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 14) {
            ProgressView()
            Text(text).font(.title2.weight(.semibold))
        }
    }

    /// Copies the picked file in, because permission to read it is temporary.
    private func take(_ url: URL) {
        error = nil
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let copy = FileManager.default.temporaryDirectory.appending(path: "take-import-\(UUID().uuidString).\(ext)")
        do { try FileManager.default.copyItem(at: url, to: copy) } catch {
            self.error = "Couldn't open that file. If it's in iCloud, download it first."
            return
        }
        title = url.deletingPathExtension().lastPathComponent
        artist = ""
        stage = .naming(copy)
        Task {
            let d = await SongLearner.describe(copy)
            // The copy's own name is meaningless; only use real tags.
            if !d.title.hasPrefix("take-import-") { title = d.title }
            artist = d.artist
        }
    }

    private func learn(_ url: URL) {
        error = nil
        stage = .learning
        work = Task {
            do {
                let id = try await learner.learn(url, title: title, artist: artist)
                try? FileManager.default.removeItem(at: url)
                onAdded(id)
            } catch is CancellationError {
            } catch {
                self.error = Failure.text(error)
                stage = .naming(url)
            }
        }
    }

    private func leave() {
        work?.cancel()
        listener.stop()
        dismiss()
    }
}
