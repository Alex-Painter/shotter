import AppKit
import AVKit
import ShotterCore

/// Plays a recording and trims it or turns it into a GIF. The original file
/// is never changed: both make a new one next to it.
@MainActor
final class RecordingWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [RecordingWindowController] = []

    static func show(_ url: URL) {
        if let c = open.first(where: { $0.url == url }) { NSApp.bringForward(c.window); return }
        let c = RecordingWindowController(url: url)
        open.append(c)
        AppPolicy.windowOpened()
        c.showWindow(nil)
        NSApp.bringForward(c.window)
    }

    private let url: URL
    private let playerView = AVPlayerView()
    private let status = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []

    private init(url: URL) {
        self.url = url
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = url.lastPathComponent
        w.representedURL = url
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 480, height: 320)
        w.delegate = self
        w.center()

        playerView.player = AVPlayer(url: url)
        playerView.controlsStyle = .inline
        playerView.translatesAutoresizingMaskIntoConstraints = false
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            return b
        }
        buttons = [button("Trim…", #selector(trim)), button("Export as GIF", #selector(exportGIF)), button("Show in Finder", #selector(reveal))]
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [status, NSView()] + buttons)
        bar.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        bar.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(playerView)
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: content.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        w.contentView = content
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        playerView.player?.pause()
        RecordingWindowController.open.removeAll { $0 === self }
        AppPolicy.windowClosed()
    }

    @objc private func trim() {
        guard playerView.canBeginTrimming else { NSSound.beep(); return }
        setBusy(true, "Drag the yellow handles, then press Trim to save a copy.")
        playerView.beginTrimming { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard result == .okButton, let item = self.playerView.player?.currentItem else { self.setBusy(false); return }
                let start = item.reversePlaybackEndTime.isNumeric ? item.reversePlaybackEndTime : .zero
                let end = item.forwardPlaybackEndTime.isNumeric ? item.forwardPlaybackEndTime : item.duration
                // The player shows the whole original again.
                item.reversePlaybackEndTime = .invalid
                item.forwardPlaybackEndTime = .invalid
                let source = self.url
                self.make("Saving the trimmed copy…", suffix: " trimmed", ext: "mp4") { out in
                    try await RecordingExport.trim(source, to: out, from: start, until: end)
                }
            }
        }
    }

    @objc private func exportGIF() {
        let source = url
        let fps = Settings.shared.gifFPS, width = Settings.shared.gifWidth
        make("Making a GIF…", suffix: "", ext: "gif") { out in
            try await RecordingExport.gif(from: source, to: out, fps: fps, maxWidth: width)
        }
    }

    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    private func make(_ message: String, suffix: String, ext: String, _ work: @escaping (URL) async throws -> Void) {
        let name = url.deletingPathExtension().lastPathComponent + suffix + "." + ext
        let out = FileNaming.uniqueURL(in: url.deletingLastPathComponent(), name: name)
        setBusy(true, message)
        Task {
            do {
                try await work(out)
                setBusy(false, "Saved \(out.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([out])
            } catch {
                try? FileManager.default.removeItem(at: out)
                setBusy(false, "Couldn't save: \(error.localizedDescription)")
                NSLog("shotter: recording export failed: \(error)")
            }
        }
    }

    private func setBusy(_ busy: Bool, _ message: String = "") {
        status.stringValue = message
        buttons.forEach { $0.isEnabled = !busy }
    }
}
