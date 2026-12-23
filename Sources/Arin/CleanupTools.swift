import SwiftUI
import QuickLook

struct SessionProtection: View {
    @ObservedObject var scan: Inspection
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Koruma listesi", systemImage: "checkmark.shield").font(.largeTitle.bold())
            Text("Eklediklerin Arın kapanana kadar korunur. Kaldırdığın öğeler yeni taramada yeniden değerlendirilebilir.")
                .foregroundStyle(.secondary)
            if scan.protectedPaths.isEmpty && scan.samplePaths.isEmpty {
                ContentUnavailableView("Eklediğin öğe yok", systemImage: "shield",
                    description: Text("Tarama sonuçlarından veya son kontrolden öğe ekleyebilirsin. Yerleşik koruma kuralları her zaman etkin."))
            } else {
                List {
                    ForEach([false, true], id: \.self) { example in
                        ForEach(example ? scan.samplePaths : scan.protectedPaths, id: \.self) { url in
                            HStack {
                                if example { Text("Örnek").foregroundStyle(.orange) }
                                Text(url.path(percentEncoded: false)).lineLimit(2).truncationMode(.middle)
                                Spacer()
                                Button("Listeden kaldır") { scan.removeProtection(url, example: example) }
                            }
                        }
                    }
                }
            }
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct FileActions: View {
    /// Verifies the item before anything is shown.
    let open: @MainActor (ItemAccess.Purpose) async throws -> ItemAccess
    let logAccess: (AccessEvent) -> Void
    var explain: (any Error) -> String = { _ in "Öğe doğrulanamadı veya erişilemiyor. Yeniden tara." }
    @State private var preview: URL?
    @State private var grant: ItemAccess?
    @State private var pending: ItemAccess.Purpose?
    @State private var error: String?

    var body: some View {
        HStack {
            Button("Finder’da göster") { pending = .reveal }
            Button("Quick Look") { pending = .preview }
        }
        .disabled(pending != nil || grant != nil)
        .task(id: pending) {
            guard let pending else { return }
            defer { if !Task.isCancelled { self.pending = nil } }
            do {
                let access = try await open(pending)
                guard !Task.isCancelled else { access.close(); return }
                switch pending {
                case .reveal:
                    NSWorkspace.shared.activateFileViewerSelecting([access.url])
                    logAccess(.finder)
                    access.close()
                case .preview:
                    grant = access
                    preview = access.url
                    logAccess(.preview)
                }
            } catch { if !Task.isCancelled { self.error = explain(error) } }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { if preview == nil { release() } }
        .onDisappear { pending = nil; preview = nil; release() }
        .alert(error ?? "", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) { Button("Tamam") {} }
    }

    private func release() {
        grant?.close()
        grant = nil
    }
}

// Synthetic targets are never resolved on the filesystem.
struct RestoreDraft {
    enum Choice: String, CaseIterable { case both = "İkisini de sakla", rename = "Yeni ad", skip = "Atla" }
    var choice = Choice.both
    var name = ""
    var applyAll = false
    var index = 0
    var targets: [URL] = []

    static func valid(_ name: String, original: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
        name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        !name.contains("/") && !name.contains(":") &&
        name.rangeOfCharacter(from: .controlCharacters) == nil &&
        name.caseInsensitiveCompare(original) != .orderedSame
    }

    func candidate(for item: ScanItem, all: [ScanItem]) -> URL? {
        let source = item.location
        let parent = source.deletingLastPathComponent()
        let occupied = Set((all.map(\.location) + targets).map { $0.path.lowercased() })
        func available(_ name: String) -> URL? {
            guard Self.valid(name, original: source.lastPathComponent) else { return nil }
            let url = parent.appending(path: name, directoryHint: .notDirectory)
            return occupied.contains(url.path.lowercased()) ? nil : url
        }
        if choice == .skip { return nil }
        if choice == .rename { return available(name) }
        let ext = item.category == .installer || item.category == .largeFile ? source.pathExtension : ""
        let base = ext.isEmpty ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
        for number in 2...999 {
            if let url = available("\(base) \(number)" + (ext.isEmpty ? "" : "." + ext)) { return url }
        }
        return nil
    }

    mutating func advance(_ items: [ScanItem]) {
        repeat {
            guard items.indices.contains(index) else { return }
            if choice != .skip {
                guard let target = candidate(for: items[index], all: items) else { return }
                targets.append(target)
            }
            index += 1
        } while applyAll && choice != .rename && index < items.count
        name = ""
        choice = .both
        applyAll = false
    }
}

struct ConflictReview: View {
    let items: [ScanItem]
    @Binding var draft: RestoreDraft
    let cancel: () -> Void
    let finish: () -> Void
    @State private var preview: URL?
    @State private var previewFile: URL?
    @State private var failed = false

    var body: some View {
        if items.indices.contains(draft.index) {
            let item = items[draft.index]
            let candidate = draft.candidate(for: item, all: items)
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text("Bu ad zaten kullanılıyor").font(.title.bold())
                    Spacer()
                    Label("Üzerine yazılmaz", systemImage: "lock.fill").foregroundStyle(.mint)
                }
                Text("Örnek çakışma \(draft.index + 1) / \(items.count) · Her seçilen öğe için ad çakışması canlandırılıyor.")
                HStack {
                    card("Mevcut öğe", "folder.fill", item.location.lastPathComponent, "Yerinde kalır", .mint)
                    card("Geri alınacak öğe", "trash.fill", item.location.lastPathComponent, Volume.format(item.logicalSize), .blue)
                }
                Button("Örnek bilgi kartını Quick Look ile aç", systemImage: "eye") {
                    do {
                        clear()
                        let url = FileManager.default.temporaryDirectory.appending(path: "Arin-\(UUID()).txt")
                        let text = "Arın · Örnek öğe\n\(item.location.lastPathComponent)\n\(item.category.label) · \(Volume.format(item.logicalSize))\nGerçek içerik bulunmuyor."
                        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
                        previewFile = url
                        preview = url
                    } catch { failed = true }
                }.quickLookPreview($preview).onChange(of: preview) { if preview == nil { clear() } }
                Picker("Karar", selection: $draft.choice) {
                    ForEach(RestoreDraft.Choice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if draft.choice == .rename {
                    TextField("Uzantı dahil yeni ad", text: $draft.name).textFieldStyle(.roundedBorder)
                }
                if draft.choice == .skip { Text("Öğe Çöp Sepeti’nde kalır.") }
                else if let candidate { Text("Yeni ad → " + candidate.lastPathComponent).lineLimit(1).truncationMode(.middle) }
                else { Text("Geçerli ve kullanılmayan bir ad gir.").foregroundStyle(.orange) }
                if draft.choice != .rename {
                    Toggle("Kalan örnek çakışmalara da uygula", isOn: $draft.applyAll)
                }
                Spacer()
                HStack {
                    Button("Vazgeç", action: cancel)
                    Spacer()
                    Button("Kararı uygula") {
                        clear()
                        draft.advance(items)
                        if draft.index == items.count { finish() }
                    }.buttonStyle(.borderedProminent).disabled(draft.choice != .skip && candidate == nil)
                }.controlSize(.large)
            }.onDisappear { clear() }
            .alert("Önizleme açılamadı", isPresented: $failed) { Button("Tamam") {} }
        }
    }
    private func clear() {
        preview = nil
        if let previewFile { try? FileManager.default.removeItem(at: previewFile) }
        previewFile = nil
    }

    private func card(_ title: String, _ icon: String, _ name: String, _ note: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).foregroundStyle(color)
            Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
            Text(note).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
    }
}
