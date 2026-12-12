import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Media picking

struct VideoFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { v in SentTransferredFile(v.url) } importing: { r in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            try FileManager.default.copyItem(at: r.file, to: dest)
            return VideoFile(url: dest)
        }
    }
}

struct MediaPickRow: View {
    var allowVideo: Bool
    var onPick: (URL, Bool) -> Void
    @State private var item: PhotosPickerItem?
    @State private var showFiles = false

    var body: some View {
        HStack {
            PhotosPicker(selection: $item, matching: allowVideo ? .any(of: [.images, .videos]) : .images) {
                Label("Photos", systemImage: "photo.on.rectangle")
            }.buttonStyle(GlassButton())
            Button { showFiles = true } label: { Label("Files", systemImage: "folder") }.buttonStyle(GlassButton())
        }
        .onChange(of: item) { new in
            guard let new else { return }
            Task { await load(new) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: (allowVideo ? [.image, .movie] : [.image]) as [UTType]) { r in
            guard case .success(let u) = r else { return }
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            onPick(u, UTType(filenameExtension: u.pathExtension)?.conforms(to: .movie) ?? false)
        }
    }

    private func load(_ it: PhotosPickerItem) async {
        let isVideo = it.supportedContentTypes.contains { $0.conforms(to: .movie) }
        if isVideo, let v = try? await it.loadTransferable(type: VideoFile.self) {
            await MainActor.run { onPick(v.url, true) }
        } else if let d = try? await it.loadTransferable(type: Data.self) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            try? d.write(to: tmp)
            await MainActor.run { onPick(tmp, false) }
        }
        await MainActor.run { item = nil }
    }
}

// MARK: - Home

struct HomeView: View {
    @EnvironmentObject var dl: DownloadManager
    @EnvironmentObject var settings: SettingsStore
    @State private var text = ""

    var body: some View {
        let links = LinkParser.parse(text)
        let rows = Array(dl.items.filter { dl.session.contains($0.id) }.reversed())
        ScrollView {
            VStack(spacing: 16) {
                Text("Grabber").font(.largeTitle.bold()).frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    ZStack(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("Paste one or more YouTube links…").foregroundColor(.white.opacity(0.5)).padding(.top, 8).padding(.leading, 5)
                        }
                        TextEditor(text: $text).scrollContentBackground(.hidden).frame(minHeight: 90, maxHeight: 140)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                    HStack {
                        Button {
                            if let s = UIPasteboard.general.string { text += (text.isEmpty ? "" : "\n") + s }
                        } label: { Label("Paste", systemImage: "doc.on.clipboard") }.buttonStyle(GlassButton())
                        Button("Clear") { text = "" }.buttonStyle(GlassButton())
                        Spacer()
                        Text("\(links.count) link\(links.count == 1 ? "" : "s")").font(.caption).opacity(0.7)
                    }
                }
                .padding(14).glass(RoundedRectangle(cornerRadius: 24)).surface("input")

                HStack(spacing: 12) {
                    action("Video", "MP4", "film", .mp4, "btn-video", links)
                    action("Audio", "MP3 + cover", "music.note", .mp3, "btn-audio", links)
                }

                if !rows.isEmpty {
                    Text("Downloads").font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    ForEach(rows) { DownloadRow(item: $0).surface("row-\($0.id)") }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func action(_ title: String, _ sub: String, _ icon: String, _ f: MediaFormat, _ id: String, _ links: [String]) -> some View {
        Button {
            dl.enqueue(links, f, backend: settings.s.backend); text = ""
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.headline)
                Text(sub).font(.caption).opacity(0.7)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .glass(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain).disabled(links.isEmpty).opacity(links.isEmpty ? 0.5 : 1)
        .surface(id)
    }
}

struct DownloadRow: View {
    let item: DownloadItem
    var showDelete = false
    @EnvironmentObject var dl: DownloadManager
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: item.thumb ?? "")) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.1) }
                .frame(width: 64, height: 40).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title ?? item.source).font(.subheadline.weight(.semibold)).lineLimit(1)
                status
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(12).glass(RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder private var status: some View {
        switch item.state {
        case .queued: Text("Queued · \(item.format.rawValue.uppercased())").font(.caption).opacity(0.7)
        case .resolving: Text("Fetching info…").font(.caption).opacity(0.7)
        case .downloading: ProgressView(value: item.progress).tint(.white)
        case .done: Text("\(item.format.rawValue.uppercased()) · \(item.date.formatted(date: .abbreviated, time: .shortened))").font(.caption).opacity(0.7)
        case .failed: Text(item.error ?? "Failed").font(.caption).foregroundColor(.red.opacity(0.9)).lineLimit(2)
        }
    }

    @ViewBuilder private var trailing: some View {
        HStack(spacing: 12) {
            if item.state == .done, let n = item.fileName, FileManager.default.fileExists(atPath: DownloadManager.fileURL(n).path) {
                ShareLink(item: DownloadManager.fileURL(n)) { Image(systemName: "square.and.arrow.up") }
            }
            if item.state == .failed {
                Button { dl.retry(item, backend: settings.s.backend) } label: { Image(systemName: "arrow.clockwise") }
            }
            if showDelete {
                Button { dl.delete(item) } label: { Image(systemName: "trash") }
            } else if item.state != .done {
                Button { dl.remove(item) } label: { Image(systemName: "xmark") }
            }
        }.font(.body.weight(.semibold))
    }
}

// MARK: - History

struct HistoryView: View {
    @EnvironmentObject var dl: DownloadManager
    var body: some View {
        let done = dl.items.filter { $0.state == .done }.sorted { $0.date > $1.date }
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    Text("History").font(.largeTitle.bold())
                    Spacer()
                    if !done.isEmpty { Button("Clear all") { dl.clearHistory() }.buttonStyle(GlassButton()) }
                }
                if done.isEmpty {
                    Text("No downloads yet.").opacity(0.6).padding(.top, 40)
                }
                ForEach(done) { DownloadRow(item: $0, showDelete: true).surface("hist-\($0.id)") }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 20)
        }
    }
}

// MARK: - Settings

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit = ""
    init(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ u: String = "") { title = t; _value = v; range = r; unit = u }
    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title).font(.subheadline); Spacer()
                Text(range.upperBound <= 1 ? "\(Int(value * 100))%" : "\(Int(value))\(unit)").font(.caption).opacity(0.7)
            }
            Slider(value: $value, in: range).tint(.white)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("Settings").font(.largeTitle.bold()).frame(maxWidth: .infinity, alignment: .leading)
                background
                particles
                pet
                tapEffect
                server
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 20)
        }
    }

    private func card<C: View>(_ id: String, _ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            c()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        .glass(RoundedRectangle(cornerRadius: 24)).surface(id)
    }

    private var background: some View {
        card("set-bg", "Background") {
            MediaPickRow(allowVideo: true) { url, isVideo in
                let old = settings.s.bgFile
                if let n = Media.store(url, prefix: "bg-") {
                    settings.s.bgFile = n; settings.s.bgIsVideo = isVideo; Media.remove(old)
                }
            }
            ColorPicker("Solid color", selection: Binding(
                get: { Color(hex: settings.s.bgColor) },
                set: { settings.s.bgColor = $0.hex; Media.remove(settings.s.bgFile); settings.s.bgFile = nil }
            ), supportsOpacity: false)
            if settings.s.bgFile != nil {
                Button(role: .destructive) {
                    Media.remove(settings.s.bgFile); settings.s.bgFile = nil
                } label: { Label("Remove custom background", systemImage: "trash") }.buttonStyle(GlassButton())
            }
        }
    }

    private var particles: some View {
        card("set-particles", "Particles") {
            Picker("Type", selection: $settings.s.particleKind) {
                ForEach(ParticleKind.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.menu).tint(.white)
            let k = settings.s.particleKind
            if k != .off {
                let b = settings.cfg(k)
                SliderRow("Wind / angle", b.wind, -75...75, "°")
                SliderRow("Intensity (gusts)", b.intensity, 0...1)
                SliderRow("Size", b.size, 1...(k == .custom ? 80 : 40))
                SliderRow("Amount", b.count, 5...400)
                SliderRow("Speed", b.speed, 20...1000)
                SliderRow("Opacity", b.opacity, 0.1...1)
                if k == .custom {
                    MediaPickRow(allowVideo: false) { url, _ in
                        let old = settings.s.particleImage
                        if let n = Media.store(url, prefix: "particle-") { settings.s.particleImage = n; Media.remove(old) }
                    }
                } else {
                    ColorPicker("Color", selection: Binding(
                        get: { Color(hex: b.wrappedValue.color) },
                        set: { b.wrappedValue.color = $0.hex }
                    ), supportsOpacity: false)
                }
            }
        }
    }

    private var pet: some View {
        card("set-pet", "Pet") {
            Toggle("Show pet", isOn: $settings.s.petOn).tint(.white.opacity(0.6))
            if settings.s.petOn {
                SliderRow("Size", Binding(get: { settings.s.petSize }, set: { settings.s.petSize = $0 }), 32...160)
                MediaPickRow(allowVideo: false) { url, _ in
                    let old = settings.s.petImage
                    if let n = Media.store(url, prefix: "pet-") { settings.s.petImage = n; Media.remove(old) }
                }
                if settings.s.petImage != nil {
                    Button { Media.remove(settings.s.petImage); settings.s.petImage = nil } label: {
                        Label("Use default pet", systemImage: "arrow.uturn.backward")
                    }.buttonStyle(GlassButton())
                }
                SliderRow("Bubble every", $settings.s.bubbleEvery, 2...30, "s")
                TextField("Bubble text (default: grrr / mhh)", text: $settings.s.bubbleText)
                    .padding(10).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                Text("Separate several phrases with commas; one is picked at random.").font(.caption).opacity(0.6)
            }
        }
    }

    private var tapEffect: some View {
        card("set-tap", "Button particles") {
            Picker("Effect", selection: $settings.s.tapEffect) {
                ForEach(TapEffect.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.menu).tint(.white)
        }
    }

    private var server: some View {
        card("set-server", "Extractor server") {
            TextField("https://your-server.example.com", text: $settings.s.backend)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(10).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            Text("Base URL of a service you run. See README for the /resolve API.").font(.caption).opacity(0.6)
        }
    }
}
