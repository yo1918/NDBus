import AppKit
import Observation
import SwiftUI
import NDBusCore

// MARK: - Key-Capable Borderless Menu Bar Panel

private final class MenuBarPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Native AppKit Menu Bar Status Item + Panel Controller

/// Owns the macOS menu bar `NSStatusItem` and dark-glass `NSPanel`, avoiding SwiftUI `MenuBarExtra(.window)`
/// Pass-0 sizing bugs on macOS 14–27 while preserving smooth downward resizing and NSMenu dropdowns.
@MainActor
final class MenuBarPanelController: NSObject {
    static let shared = MenuBarPanelController()

    private weak var model: AppModel?
    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private var hostingView: NSHostingView<PanelView>?

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var resignActiveObserver: (any NSObjectProtocol)?
    private var isAttached = false

    private override init() {
        super.init()
    }

    var isOpen: Bool { panel?.isVisible == true }

    // MARK: Lifecycle

    func attach(model: AppModel) {
        detach()
        self.model = model
        self.isAttached = true

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }
        statusItem = item

        updateStatusButton()
        observeMenuBarStatus()
    }

    func detach() {
        isAttached = false
        close()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        panel = nil
        hostingView = nil
        model = nil
    }

    // MARK: Pure Frame Geometry (Unit-Testable)

    /// Computes initial panel frame anchored below `buttonRect` (`minY - 6`), centered horizontally
    /// and safely clamped inside `screenVisibleFrame`.
    static func panelFrame(buttonRect: NSRect, panelSize: CGSize, screenVisibleFrame: NSRect) -> NSRect {
        let width = max(1, panelSize.width)
        let maxHeight = PanelScrollLayout.maxPanelHeight(screenVisibleHeight: screenVisibleFrame.height)
        let height = min(max(1, panelSize.height), maxHeight)

        let preferredTopY = min(buttonRect.minY - 6, screenVisibleFrame.maxY - 6)
        let originY = max(screenVisibleFrame.minY + 8, preferredTopY - height)

        let centeredX = round(buttonRect.midX - width / 2)
        let minX = screenVisibleFrame.minX + 8
        let maxX = max(minX, screenVisibleFrame.maxX - width - 8)
        let originX = min(max(centeredX, minX), maxX)

        return NSRect(x: originX, y: originY, width: width, height: height)
    }

    /// Resizes an already-open panel while pinning its top edge (`currentFrame.maxY`) so expansion
    /// grows strictly downward and never exceeds `PanelScrollLayout.maxPanelHeight`.
    static func resizedFrame(currentFrame: NSRect, newSize: CGSize, screenVisibleFrame: NSRect) -> NSRect {
        let width = max(1, newSize.width)
        let maxHeight = PanelScrollLayout.maxPanelHeight(screenVisibleHeight: screenVisibleFrame.height)
        let height = min(max(1, newSize.height), maxHeight)

        let pinnedTopY = min(currentFrame.maxY, screenVisibleFrame.maxY - 4)
        let originY = max(screenVisibleFrame.minY + 8, pinnedTopY - height)

        let minX = screenVisibleFrame.minX + 8
        let maxX = max(minX, screenVisibleFrame.maxX - width - 8)
        let originX = min(max(currentFrame.minX, minX), maxX)

        return NSRect(x: originX, y: originY, width: width, height: height)
    }

    // MARK: Toggle / Open / Close

    @objc private func statusItemClicked(_ sender: Any?) {
        if isOpen {
            close()
        } else {
            open()
        }
    }

    func open() {
        guard let model else { return }
        model.setPopoverVisible(true)
        let (panel, hosting) = ensurePanel(model: model)

        let screen = statusItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let buttonRect = currentStatusButtonScreenRect(fallbackVisibleFrame: visibleFrame)

        // Synchronous Pass-0 measurement (guaranteed non-zero via AdaptiveScrollContainer)
        hosting.layoutSubtreeIfNeeded()
        let measuredSize = hosting.fittingSize
        let resolvedSize = CGSize(
            width: max(PanelView.panelWidth, ceil(measuredSize.width)),
            height: max(120, ceil(measuredSize.height))
        )
        let frame = Self.panelFrame(buttonRect: buttonRect, panelSize: resolvedSize, screenVisibleFrame: visibleFrame)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        panel.setFrame(frame, display: true)

        installDismissMonitors()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        removeDismissMonitors()
        panel?.orderOut(nil)
        model?.setPopoverVisible(false)
    }

    // MARK: Panel Construction & Downward Resize

    private func ensurePanel(model: AppModel) -> (MenuBarPanel, NSHostingView<PanelView>) {
        if let panel, let hostingView {
            return (panel, hostingView)
        }

        let rootView = PanelView(model: model, scrollable: true) { [weak self] preferredSize in
            self?.handlePreferredSizeChange(preferredSize)
        }
        let hosting = NSHostingView(rootView: rootView)
        let initialSize = hosting.fittingSize
        let rect = NSRect(
            x: 0,
            y: 0,
            width: max(PanelView.panelWidth, ceil(initialSize.width)),
            height: max(120, ceil(initialSize.height))
        )
        hosting.frame = rect

        let panel = MenuBarPanel(
            contentRect: rect,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = hosting
        panel.onEscape = { [weak self] in
            self?.close()
        }

        self.panel = panel
        self.hostingView = hosting
        return (panel, hosting)
    }

    private func handlePreferredSizeChange(_ preferredSize: CGSize) {
        guard let panel, panel.isVisible, let hostingView else { return }
        let screen = panel.screen ?? statusItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetFrame = Self.resizedFrame(currentFrame: panel.frame, newSize: preferredSize, screenVisibleFrame: visibleFrame)
        guard abs(targetFrame.width - panel.frame.width) > 0.5
            || abs(targetFrame.height - panel.frame.height) > 0.5
            || abs(targetFrame.origin.y - panel.frame.origin.y) > 0.5 else {
            return
        }
        hostingView.frame = NSRect(origin: .zero, size: targetFrame.size)
        panel.setFrame(targetFrame, display: true, animate: false)
    }

    private func currentStatusButtonScreenRect(fallbackVisibleFrame: NSRect) -> NSRect {
        if let button = statusItem?.button, let buttonWindow = button.window {
            let inWindow = button.convert(button.bounds, to: nil)
            return buttonWindow.convertToScreen(inWindow)
        }
        return NSRect(
            x: fallbackVisibleFrame.maxX - 96,
            y: fallbackVisibleFrame.maxY,
            width: 72,
            height: 24
        )
    }

    // MARK: Status Item Reactive Rendering

    private func observeMenuBarStatus() {
        guard isAttached, let model else { return }
        withObservationTracking {
            _ = model.snapshot.menuBar
            if let engine = model.engine {
                _ = engine.config.masterEnabled
                _ = engine.config.showSampleRateInMenuBar
                _ = engine.config.languageOverride
                _ = engine.role
                _ = engine.connectionState
                _ = engine.peerHello
                _ = engine.streamFormats
                _ = engine.activeRoutes
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isAttached else { return }
                self.updateStatusButton()
                self.observeMenuBarStatus()
            }
        }
    }

    private func updateStatusButton() {
        guard let button = statusItem?.button, let model else { return }
        let status = model.snapshot.menuBar

        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        if let image = NSImage(systemSymbolName: status.symbol, accessibilityDescription: NDBusAppInfo.name)?
            .withSymbolConfiguration(config) {
            image.isTemplate = true
            button.image = image
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        button.attributedTitle = NSAttributedString(
            string: " \(status.text)",
            attributes: [.font: font]
        )
    }

    // MARK: Dismiss Monitors (NSMenu-Safe)

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.close()
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isOpen else { return event }
            if let targetWindow = event.window {
                if targetWindow === self.panel {
                    return event
                }
                if targetWindow === self.statusItem?.button?.window {
                    return event
                }
                if self.isPopupMenuWindow(targetWindow) {
                    return event
                }
            }
            self.close()
            return event
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.close()
            }
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
    }

    /// Distinguishes AppKit/SwiftUI `NSMenu` dropdown windows (e.g. `ObsidianMenuPicker`) so opening
    /// a menu inside the panel never dismisses the panel prematurely.
    private func isPopupMenuWindow(_ window: NSWindow) -> Bool {
        if window.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
            return true
        }
        let className = NSStringFromClass(type(of: window))
        return className.contains("Menu") || className.contains("Popover")
    }
}
