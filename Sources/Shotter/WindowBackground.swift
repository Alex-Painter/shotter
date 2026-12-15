import AppKit

/// Window captures in the "background" style: the window, its shadow, on
/// a gradient — ready to share without opening the editor.
enum WindowBackground {
    static func apply(to image: CGImage, scale: CGFloat) -> CGImage? {
        // A saved preset chosen for window captures wins.
        if let name = BackgroundPresets.windowPreset, let preset = BackgroundPresets.load(name) {
            let state = EditorState(base: image, canvas: CGRect(x: 0, y: 0, width: image.width, height: image.height), background: preset)
            return Renderer(scale: scale).export(state)
        }
        var bg = BackgroundSettings()
        bg.fill = .gradient(max(0, Settings.shared.windowBackgroundGradient) % BackgroundSettings.gradients.count)
        bg.padding = 56
        // The window keeps its own rounded corners; clipping would cut its
        // edge, and its own shadow is drawn by the renderer.
        bg.cornerRadius = 0
        bg.shadow = 0.6
        let state = EditorState(base: image, canvas: CGRect(x: 0, y: 0, width: image.width, height: image.height), background: bg)
        return Renderer(scale: scale).export(state)
    }
}
