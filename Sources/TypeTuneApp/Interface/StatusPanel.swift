import AppKit
import Combine
import Decisions
import SwiftUI
import Workbench

/// The icon in the menu bar and the panel under it. The panel takes the keyboard without activating TypeTune, so the app the owner types in
/// stays in front; keys pressed meanwhile are nobody's text (`ForeignFocus`: the focus is not the frontmost app's).
@MainActor
final class StatusPanel: NSObject, NSWindowDelegate {
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        var cancel: () -> Void = {}
        override func cancelOperation(_ sender: Any?) { cancel() }
    }

    private let session: WorkbenchSession
    private let mode: SystemMode
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private var changes: AnyCancellable?
    private var appearance: NSKeyValueObservation?
    private var clicks: Any?
    /// The middle of the panel's top edge.
    private var anchor = NSPoint.zero
    private var closedAt = Date.distantPast
    /// The check's build: the panel stays open behind other windows and never takes the keyboard.
    private var pinned = false

    init(session: WorkbenchSession, mode: SystemMode) {
        self.session = session
        self.mode = mode
        super.init()
        panel.title = "TypeTune"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.cancel = { [weak self] in self?.leave() }
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        changes = session.objectWillChange.merge(with: mode.objectWillChange).receive(on: RunLoop.main).sink { [weak self] in self?.refreshIcon() }
        appearance = item.button?.observe(\.effectiveAppearance) { [weak self] _, _ in DispatchQueue.main.async { self?.refreshIcon() } }
        refreshIcon()
    }

    private func refreshIcon() {
        guard let button = item.button else { return }
        let state = mode.boardState(session)
        let label = "TypeTune: \(state.label)"
        let night = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let image = TrayIcon.image(state.power, night: night)
        if button.image !== image { button.image = image }
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
    }

    @objc private func toggle() {
        if panel.isVisible { leave(); return }
        // The same click closed it a moment ago, as a click outside.
        if Date().timeIntervalSince(closedAt) > 0.3 { open() }
    }

    func open(pinned: Bool = false) {
        guard !panel.isVisible else { return }
        self.pinned = pinned
        mode.panelShown(true)
        // Rights are read again when the owner comes back to TypeTune (`SystemMode.start`); with a problem there is no typing to disturb.
        if mode.boardState(session).problem != nil, !pinned { NSApp.activate(ignoringOtherApps: true) }
        anchor = place()
        let host = NSHostingView(rootView: Panel(session: session, mode: mode).fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { [weak self] in self?.fit($0) }))
        host.sizingOptions = []
        panel.contentView = host
        fit(host.fittingSize)
        if pinned {
            panel.level = .normal
            panel.orderBack(nil)
            return
        }
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { self.item.button?.highlight(true) }
        clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }

    /// Closed here, not by a click elsewhere: if TypeTune was active (opened again from Spotlight), the app before it comes back.
    private func leave() {
        panel.close()
        guard NSApp.isActive, let bundle = mode.lastApp?.bundle,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    /// A click or the keyboard went elsewhere. While something has to be allowed in System Settings the panel stays.
    private func dismiss() {
        if !pinned, mode.boardState(session).problem == nil { panel.close() }
    }

    func windowDidResignKey(_ notification: Notification) { dismiss() }

    func windowWillClose(_ notification: Notification) {
        closedAt = Date()
        mode.panelShown(false)
        clicks.map(NSEvent.removeMonitor)
        clicks = nil
        item.button?.highlight(false)
        // A closed panel draws and counts nothing.
        DispatchQueue.main.async { if !self.panel.isVisible { self.panel.contentView = nil } }
    }

    private func fit(_ size: CGSize) {
        guard size.width > 0 else { return }
        let screen = (NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main)?.visibleFrame ?? .infinite
        let x = min(max(anchor.x - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: anchor.y - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    /// Under the icon; in the right corner where the icon is not shown (too many icons, the notch).
    private func place() -> NSPoint {
        if let window = item.button?.window, window.occlusionState.contains(.visible), let screen = window.screen, screen.frame.intersects(window.frame) {
            return NSPoint(x: window.frame.midX, y: window.frame.minY - 5)
        }
        let screen = NSScreen.main?.visibleFrame ?? .zero
        return NSPoint(x: screen.maxX, y: screen.maxY - 5)
    }
}

/// A key's outline; its mark is lit while TypeTune works.
@MainActor
enum TrayIcon {
    static func image(_ power: BoardState.Power, night: Bool) -> NSImage {
        switch power {
        case .on: night ? litNight : litDay
        case .paused: paused
        case .off: off
        case .blocked: blocked
        }
    }

    private static let litNight = lit(.white, NSColor(srgbRed: 0.93, green: 0.52, blue: 0.2, alpha: 1))
    private static let litDay = lit(.black, NSColor(srgbRed: 0.8, green: 0.37, blue: 0.04, alpha: 1))
    private static let paused = draw { fill(NSRect(x: 6, y: 5, width: 1.7, height: 6)); fill(NSRect(x: 10.3, y: 5, width: 1.7, height: 6)) }
    private static let off = draw {}
    private static let blocked = draw { fill(NSRect(x: 8.1, y: 6.7, width: 1.8, height: 5.3)); fill(NSRect(x: 8, y: 3.8, width: 2, height: 2)) }

    /// In its own colours: the ink follows the menu bar, the mark is amber.
    private static func lit(_ ink: NSColor, _ lamp: NSColor) -> NSImage {
        let image = draw(ink) { lamp.setFill(); fill(NSRect(x: 5.2, y: 4.2, width: 7.6, height: 2.4)) }
        image.isTemplate = false
        return image
    }

    private static func fill(_ rect: NSRect) {
        let radius = min(rect.width, rect.height) / 2
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private static func draw(_ ink: NSColor = .black, _ inside: @escaping () -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            let key = NSBezierPath(roundedRect: NSRect(x: 1.6, y: 0.8, width: 14.8, height: 14.4), xRadius: 4.3, yRadius: 4.3)
            key.lineWidth = 1.5
            ink.setStroke()
            key.stroke()
            ink.setFill()
            inside()
            return true
        }
        image.isTemplate = true
        return image
    }
}
