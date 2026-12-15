import AppKit
import SwiftUI
import ShotterCore

struct HistoryItem: Codable, Identifiable, Equatable {
    var id: UUID
    var date: Date
    var kind: String
    var fileName: String     // inside the history folder
    var scale: Double
    var pixelWidth: Int
    var pixelHeight: Int
    var savedPath: String?
    var text: String?        // OCR text, for search
}

/// Local capture history: every capture is kept for a while, can be
/// searched by the text in it (which CleanShot's history can't), and can be
/// reopened, copied, pinned or edited again.
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var items: [HistoryItem] = []
    let folder: URL
    private var indexURL: URL { folder.appendingPathComponent("index.json") }
    private let queue = DispatchQueue(label: "shotter.history")

    var retentionDays: Int {
        get { UserDefaults.standard.object(forKey: "HistoryRetentionDays") as? Int ?? 30 }
        set { UserDefaults.standard.set(newValue, forKey: "HistoryRetentionDays") }
    }
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "HistoryEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "HistoryEnabled") }
    }

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = base.appendingPathComponent("Shotter/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL), let list = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            items = list
        }
        prune()
    }

    func url(for item: HistoryItem) -> URL { folder.appendingPathComponent(item.fileName) }

    func record(_ capture: Capture, savedURL: URL? = nil) {
        guard enabled else { return }
        let id = UUID()
        let item = HistoryItem(id: id, date: capture.date, kind: capture.kind.rawValue, fileName: "\(id.uuidString).png",
                               scale: Double(capture.scale), pixelWidth: capture.image.width, pixelHeight: capture.image.height,
                               savedPath: savedURL?.path ?? capture.savedURL?.path, text: nil)
        let image = capture.image, scale = capture.scale
        let fileURL = url(for: item)
        queue.async {
            guard let data = Capture.encode(image, scale: scale, format: .png) else { return }
            try? data.write(to: fileURL)
        }
        items.insert(item, at: 0)
        save()
        // Index the text in the background for search.
        let itemID = item.id
        Task.detached(priority: .background) {
            if let r = try? await TextRecognizer.recognize(image) {
                let text = ([r.text] + r.codes).joined(separator: "\n")
                await MainActor.run { HistoryStore.shared.setText(text, for: itemID) }
            }
        }
    }

    func markSaved(_ capture: Capture) {
        guard let url = capture.savedURL, let i = items.firstIndex(where: { $0.date == capture.date }) else { return }
        items[i].savedPath = url.path
        save()
    }

    func setText(_ text: String, for id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].text = text
        save()
    }

    func delete(_ item: HistoryItem) {
        try? FileManager.default.removeItem(at: url(for: item))
        items.removeAll { $0.id == item.id }
        save()
    }

    func clear() {
        items.forEach { try? FileManager.default.removeItem(at: url(for: $0)) }
        items = []
        save()
    }

    func capture(for item: HistoryItem) -> Capture? {
        guard let c = Capture.load(from: url(for: item)) else { return nil }
        c.scale = CGFloat(item.scale)
        if let p = item.savedPath { c.savedURL = URL(fileURLWithPath: p) } else { c.savedURL = nil }
        return c
    }

    private func prune() {
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86400)
        let old = items.filter { $0.date < cutoff }
        old.forEach { try? FileManager.default.removeItem(at: url(for: $0)) }
        items.removeAll { $0.date < cutoff }
        save()
    }

    private func save() {
        let list = items
        let url = indexURL
        queue.async {
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: url, options: .atomic) }
        }
    }
}

// MARK: Window

final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: HistoryWindowController?

    static func show() {
        if shared == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            win.title = "Capture History"
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: HistoryView(store: .shared))
            win.center()
            let c = HistoryWindowController(window: win)
            win.delegate = c
            shared = c
            AppPolicy.windowOpened()
        }
        shared?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        HistoryWindowController.shared = nil
        AppPolicy.windowClosed()
    }
}

struct HistoryView: View {
    @ObservedObject var store: HistoryStore
    @State private var query = ""
    @State private var kind = "all"

    private var filtered: [HistoryItem] {
        store.items.filter { item in
            (kind == "all" || item.kind == kind) &&
            (query.isEmpty || (item.text ?? "").localizedCaseInsensitiveContains(query) ||
             (item.savedPath ?? "").localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search text in screenshots", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                Picker("", selection: $kind) {
                    Text("All").tag("all")
                    Text("Area").tag("area")
                    Text("Window").tag("window")
                    Text("Fullscreen").tag("fullscreen")
                    Text("Annotated").tag("annotated")
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 380)
                Spacer()
                Text("\(filtered.count) of \(store.items.count)").foregroundStyle(.secondary)
                Button("Clear All") { store.clear() }
            }
            .padding(12)
            Divider()
            if filtered.isEmpty {
                Spacer()
                Text(store.items.isEmpty ? "Captures you take show up here for \(store.retentionDays) days." : "No matches.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 14)], spacing: 14) {
                        ForEach(filtered) { item in HistoryCell(item: item, store: store) }
                    }
                    .padding(14)
                }
            }
        }
        .frame(minWidth: 600, minHeight: 400)
    }
}

struct HistoryCell: View {
    let item: HistoryItem
    let store: HistoryStore
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25))
                if let img = NSImage(contentsOf: store.url(for: item)) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(6)
                }
                if hover {
                    HStack(spacing: 8) {
                        Button("Edit") { if let c = store.capture(for: item) { AnnotateWindowController.open(c) } }
                        Button("Copy") { store.capture(for: item)?.copyToClipboard(); Toast.show("Copied to clipboard") }
                        Button("Pin") { if let c = store.capture(for: item) { PinWindow.pin(c) } }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .frame(height: 150)
            .onDrag {
                let url = store.url(for: item)
                return NSItemProvider(contentsOf: url) ?? NSItemProvider()
            }
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                    Text("\(Int(Double(item.pixelWidth) / item.scale)) × \(Int(Double(item.pixelHeight) / item.scale)) · \(item.kind)")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer()
                Menu {
                    Button("Open in Annotator") { if let c = store.capture(for: item) { AnnotateWindowController.open(c) } }
                    Button("Copy") { store.capture(for: item)?.copyToClipboard() }
                    Button("Copy Text") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.text ?? "", forType: .string)
                    }.disabled((item.text ?? "").isEmpty)
                    Button("Show in Quick Access") { if let c = store.capture(for: item) { QuickAccessController.shared.show(c) } }
                    if let p = item.savedPath {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                    }
                    Divider()
                    Button("Delete from History", role: .destructive) { store.delete(item) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .frame(width: 30)
            }
        }
        .onHover { hover = $0 }
    }
}
