import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var statusMenu: StatusMenuController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.start()
        PanelController.shared.attach(model)
        statusMenu = StatusMenuController(model: model)
    }
}

@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let item: NSStatusItem
    private let menu = NSMenu()

    init(model: AppModel) {
        self.model = model
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        item.button?.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Live Lyrics")
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add(model.panelVisible ? "Hide Lyrics" : "Show Lyrics", #selector(togglePanel))
        add(model.showsArtwork ? "Hide Cover Art" : "Show Cover Art", #selector(toggleArtwork))
        menu.addItem(.separator())

        let play = add(model.nowPlaying?.isPlaying == true ? "Pause" : "Play", #selector(playPause))
        play.isEnabled = model.nowPlaying != nil || MusicAutomation.isRunning
        add("Next", #selector(nextTrack))
        add("Previous", #selector(previousTrack))
        menu.addItem(.separator())

        let size = NSMenuItem(title: "Text Size", action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        sizes.addItem(sizeItem("Small", LyricTextScale.small))
        sizes.addItem(sizeItem("Medium", LyricTextScale.medium))
        sizes.addItem(sizeItem("Large", LyricTextScale.large))
        size.submenu = sizes
        menu.addItem(size)
        add("Restore Size", #selector(restoreSize))

        let delayTitle = abs(model.lyricDelay) < 0.05
            ? "Lyric Delay"
            : "Lyric Delay (\(LyricDelay.label(for: model.lyricDelay)))"
        let delay = NSMenuItem(title: delayTitle, action: nil, keyEquivalent: "")
        delay.submenu = delayMenu()
        menu.addItem(delay)

        let spaces = add("All Desktops", #selector(toggleSpaces))
        spaces.state = model.allSpaces ? .on : .off
        let openWith = add("Open with Music", #selector(toggleOpenWithMusic))
        openWith.state = model.openWithMusic ? .on : .off

        if model.permissionDenied {
            menu.addItem(.separator())
            add("Open Automation Settings", #selector(openSettings))
        }

        menu.addItem(.separator())
        add("Quit Live Lyrics", #selector(quit))
    }

    private func add(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.isEnabled = true
        menu.addItem(item)
        return item
    }

    private func sizeItem(_ title: String, _ scale: Double) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(setTextScale(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = scale
        item.state = abs(model.textScale - scale) < 0.001 ? .on : .off
        item.isEnabled = true
        return item
    }

    private func delayMenu() -> NSMenu {
        let submenu = NSMenu()
        let earlier = NSMenuItem(title: "Earlier", action: #selector(nudgeDelayEarlier), keyEquivalent: "")
        earlier.target = self
        earlier.isEnabled = model.lyricDelay > LyricDelay.minimum
        submenu.addItem(earlier)
        let later = NSMenuItem(title: "Later", action: #selector(nudgeDelayLater), keyEquivalent: "")
        later.target = self
        later.isEnabled = model.lyricDelay < LyricDelay.maximum
        submenu.addItem(later)
        submenu.addItem(.separator())

        var presets = LyricDelay.presets
        let current = LyricDelay.clamp(model.lyricDelay)
        if !presets.contains(where: { abs($0 - current) < 0.001 }) {
            presets.append(current)
            presets.sort()
        }
        for value in presets {
            let item = NSMenuItem(
                title: LyricDelay.label(for: value),
                action: #selector(setLyricDelay(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = value
            item.state = abs(current - value) < 0.001 ? .on : .off
            item.isEnabled = true
            submenu.addItem(item)
        }
        return submenu
    }

    @objc private func togglePanel() { PanelController.shared.toggle() }
    @objc private func toggleArtwork() { model.showsArtwork.toggle() }
    @objc private func playPause() { model.playPause() }
    @objc private func nextTrack() { model.next() }
    @objc private func previousTrack() { model.previous() }
    @objc private func restoreSize() { PanelController.shared.restoreDefaultSize() }
    @objc private func toggleSpaces() { model.allSpaces.toggle() }
    @objc private func toggleOpenWithMusic() { model.openWithMusic.toggle() }
    @objc private func openSettings() { model.openAutomationSettings() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func setTextScale(_ sender: NSMenuItem) {
        guard let scale = sender.representedObject as? Double else { return }
        model.textScale = scale
    }

    @objc private func setLyricDelay(_ sender: NSMenuItem) {
        guard let delay = sender.representedObject as? Double else { return }
        model.lyricDelay = delay
    }

    @objc private func nudgeDelayEarlier() { model.nudgeLyricDelay(-LyricDelay.step) }
    @objc private func nudgeDelayLater() { model.nudgeLyricDelay(LyricDelay.step) }
}

@main
struct LiveLyricsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
