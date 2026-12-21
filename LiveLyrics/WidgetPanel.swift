import AppKit
import SwiftUI

final class ClearHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}

@MainActor
final class PanelController: NSWindowController, NSWindowDelegate {
    static let shared = PanelController()

    private var model: AppModel?
    private let frameKey = "widgetFrame"
    static let defaultSize = NSSize(width: 420, height: 228)

    private init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.defaultSize.width, height: Self.defaultSize.height),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 340, height: 190)
        panel.maxSize = NSSize(width: 680, height: 420)
        panel.animationBehavior = .utilityWindow
        super.init(window: panel)
        panel.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func attach(_ model: AppModel) {
        self.model = model
        let host = ClearHostingView(rootView: WidgetView(model: model))
        host.frame = window?.contentView?.bounds ?? .zero
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.layer?.cornerRadius = 22
        host.layer?.masksToBounds = true
        window?.contentView = host
        restoreFrame()
        updateCollectionBehavior(allSpaces: model.allSpaces)
        if model.panelVisible {
            show()
        }
    }

    func show() {
        guard let window else { return }
        restoreFrameIfNeeded()
        window.orderFrontRegardless()
        model?.panelVisible = true
    }

    func hide() {
        window?.orderOut(nil)
        model?.panelVisible = false
    }

    func toggle() {
        if window?.isVisible == true { hide() } else { show() }
    }

    func restoreDefaultSize() {
        guard let window else { return }
        let current = window.frame
        var frame = NSRect(
            x: current.origin.x,
            y: current.maxY - Self.defaultSize.height,
            width: Self.defaultSize.width,
            height: Self.defaultSize.height
        )
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            if frame.width > visible.width { frame.size.width = visible.width }
            if frame.height > visible.height { frame.size.height = visible.height }
            frame.origin.x = min(max(visible.minX, frame.origin.x), visible.maxX - frame.width)
            frame.origin.y = min(max(visible.minY, frame.origin.y), visible.maxY - frame.height)
        }
        window.setFrame(frame, display: true, animate: true)
        saveFrame()
        if model?.panelVisible == true {
            window.orderFrontRegardless()
        }
    }

    func updateCollectionBehavior(allSpaces: Bool) {
        var behavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary, .stationary]
        if allSpaces {
            behavior.insert(.canJoinAllSpaces)
        } else {
            behavior.insert(.moveToActiveSpace)
        }
        window?.collectionBehavior = behavior
    }

    func windowDidMove(_ notification: Notification) {
        saveFrame()
    }

    func windowDidResize(_ notification: Notification) {
        saveFrame()
    }

    private func restoreFrame() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        if let raw = UserDefaults.standard.string(forKey: frameKey) {
            let frame = NSRectFromString(raw)
            if frame.width > 50, frame.height > 50, screen.frame.intersects(frame) {
                window.setFrame(frame, display: false)
                return
            }
        }
        let visible = screen.visibleFrame
        let size = window.frame.size
        let origin = NSPoint(x: visible.maxX - size.width - 28, y: visible.minY + 28)
        window.setFrameOrigin(origin)
    }

    private func restoreFrameIfNeeded() {
        guard let window, let screen = NSScreen.main else { return }
        if !screen.visibleFrame.intersects(window.frame) {
            restoreFrame()
        }
    }

    private func saveFrame() {
        guard let window else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: frameKey)
    }
}
