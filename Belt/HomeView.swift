import SwiftUI
import BeltCore

struct HomeView: View {
    @Environment(Store.self) private var store
    @Environment(Library.self) private var library
    @State private var song: PlayableSong?
    @State private var party = false
    @State private var settings = false
    @State private var adding = false
    @State private var doomed: PlayableSong?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Belt").font(.score(44))
                    Spacer()
                    Menu {
                        ForEach(store.singers, id: \.self) { n in
                            Button(n) { store.current = n }
                        }
                        Button("Edit singers") { settings = true }
                    } label: {
                        Label(store.current, systemImage: "music.mic").fontWeight(.semibold)
                    }
                    Button { settings = true } label: { Image(systemName: "gearshape.fill").padding(8) }
                        .accessibilityLabel("Settings")
                }
                Button("Start a party") { party = true }
                    .buttonStyle(BigButton())
                Button("Add any song") { adding = true }
                    .buttonStyle(BigButton(fill: .panel, text: .chalk))
                    .padding(.bottom, 8)

                if !library.mine.isEmpty {
                    heading("Your songs")
                    ForEach(library.mine) { s in
                        row(s).contextMenu {
                            Button("Delete", role: .destructive) { doomed = s }
                        }
                    }
                }

                if !library.held.isEmpty {
                    heading("From Held")
                    ForEach(library.held) { row($0) }
                }
                heading("Classics")
                ForEach(library.bundled) { row($0) }
            }
            .padding(20)
        }
        .stageBackground()
        .fullScreenCover(item: $song) { SoloFlow(song: $0) }
        .fullScreenCover(isPresented: $party) { PartyFlow() }
        .sheet(isPresented: $settings) { SettingsView() }
        .fullScreenCover(isPresented: $adding) {
            AddSongView { added in
                library.reloadMine()
                adding = false
                // Let the cover close before opening the next one.
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    song = library.mine.first { $0.id == "mine/" + added }
                }
            }
        }
        .confirmationDialog("Delete this song?", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } })) {
            Button("Delete", role: .destructive) {
                if let d = doomed { library.deleteMine(d) }
                doomed = nil
            }
        }
    }

    private func heading(_ t: String) -> some View {
        Text(t).font(.system(size: 20, weight: .bold, design: .rounded)).padding(.top, 6)
    }

    private func row(_ s: PlayableSong) -> some View {
        Button { song = s } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.title).fontWeight(.semibold).multilineTextAlignment(.leading)
                    Text(s.credit).font(.footnote).foregroundStyle(Color.dim)
                }
                Spacer()
                if let b = store.anyBest(s, singer: store.current), b > 0 {
                    Text(Grade(b).rawValue).font(.score(28)).foregroundStyle(Grade(b).color)
                    Text("\(Int(b.rounded()))").monospacedDigit().foregroundStyle(Color.dim)
                }
            }
            .card()
        }
        .buttonStyle(.plain)
    }
}

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            Form {
                Section("Singers") {
                    ForEach(store.singers, id: \.self) { n in
                        HStack {
                            Text(n)
                            Spacer()
                            if store.singers.count > 1 {
                                Button("Remove", role: .destructive) { store.removeSinger(n) }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                    HStack {
                        TextField("Add a name", text: $name)
                        Button("Add") { store.addSinger(name); name = "" }.disabled(name.isEmpty)
                    }
                }
                Section {
                    TextField("owner/held-tracks", text: $library.repo)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Branch", text: $library.branch)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("GitHub token (private repos)", text: $library.token)
                    Button(library.busy == "index" ? "Loading…" : "Load song list") {
                        Task { await library.refresh() }
                    }
                    .disabled(library.busy != nil || library.repo.isEmpty)
                    if let e = library.error { Text(e).font(.footnote).foregroundStyle(Color.close) }
                } header: { Text("Track repo") } footer: {
                    Text("Reads songs made with Held's extractor.")
                }
                if !library.entries.isEmpty {
                    Section("Songs") {
                        ForEach(library.entries) { e in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(e.title)
                                    Text(e.artist ?? "").font(.footnote).foregroundStyle(Color.dim)
                                }
                                Spacer()
                                if library.busy == e.id {
                                    ProgressView()
                                } else if library.isDownloaded(e) {
                                    Button("Remove", role: .destructive) { library.remove(e) }
                                        .buttonStyle(.borderless)
                                } else {
                                    Button("Get") { Task { await library.download(e) } }
                                        .buttonStyle(.borderless)
                                        .disabled(library.busy != nil)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
