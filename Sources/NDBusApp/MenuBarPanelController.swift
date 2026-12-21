import AppKit
import Observation
import SwiftUI
import NDBusCore

// MARK: - Pure Testable Status Bar Toggle State Machine

/// Pure state machine eliminating the out-of-process `NSStatusItem` `mouseDown`/`resignActive` vs click race.
struct MenuBarToggleStateMachine: Sendable {
    enum StatusToggleAction: Equatable, Sendable {
        case open
        case close
        case ignore
    }

    static let resignDebounceInterval: TimeInterval = 0.35

    private(set) var lastAutoDismissOnButtonAt: TimeInterval?

    static func isPointInsideStatusButton(_ point: NSPoint, buttonRect: NSRect) -> Bool {
        guard !buttonRect.isEmpty else { return false }
        return buttonRect.insetBy(dx: -4, dy: -6).contains(point)
    }

    mutating func reset() {
        lastAutoDismissOnButtonAt = nil
    }

    mutating func handleStatusItemClick(
        now: TimeInterval,
        isCurrentlyOpen: Bool,
        buttonRect: NSRect,
        pointer: NSPoint
    ) -> StatusToggleAction {
        if isCurrentlyOpen {
            lastAutoDismissOnButtonAt = nil
            return .close
        }
        if let autoDismissedAt = lastAutoDismissOnButtonAt, now - autoDismissedAt < Self.resignDebounceInterval {
            lastAutoDismissOnButtonAt = nil
            return .ignore
        }
        lastAutoDismissOnButtonAt = nil
        return .open
    }

    /// Returns `true` when the panel should close, `false` when the click is on the status button (handled by action).
    mutating func handleGlobalMouseDown(
        now: TimeInterval,
        buttonRect: NSRect,
        pointer: NSPoint
    ) -> Bool {
        if Self.isPointInsideStatusButton(pointer, buttonRect: buttonRect) {
            return false
        }
        lastAutoDismissOnButtonAt = nil
        return true
    }

    /// Returns `true` when a local click inside another NDBus window should close the menu bar panel.
    mutating func handleLocalMouseDown(
        isPanel: Bool,
        isStatusWindow: Bool,
        isPopupMenu: Bool,
        buttonRect: NSRect,
        pointer: NSPoint
    ) -> Bool {
        if isPanel || isStatusWindow || isPopupMenu || Self.isPointInsideStatusButton(pointer, buttonRect: buttonRect) {
            return false
        }
        lastAutoDismissOnButtonAt = nil
        return true
    }

    /// Always closes on app deactivation, recording a short debounce timestamp if the pointer is over the status button.
    mutating func handleResignActive(
        now: TimeInterval,
        buttonRect: NSRect,
        pointer: NSPoint
    ) -> Bool {
        lastAutoDismissOnButtonAt = Self.isPointInsideStatusButton(pointer, buttonRect: buttonRect) ? now : nil
        return true
    }
}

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
/// Pass-0 sizing bugs on macOS 14–27 while preserving reliable click-to-toggle, downward resizing, and NSMenu dropdowns.
@MainActor
final class MenuBarPanelController: NSObject {
    static let shared = MenuBarPanelController()

    private weak var model: AppModel?
    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private var hostingView: NSHostingView<PanelView>?
    private var toggleState = MenuBarToggleStateMachine()
    private var virtualMicRefreshTask: Task<Void, Never>?

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var resignActiveObserver: (any NSObjectProtocol)?
    private var isAttached = false

    override init() {
        super.init()
    }

    var isOpen: Bool { panel?.isVisible == true }
    var panelHidesOnDeactivate: Bool? { panel?.hidesOnDeactivate }
    var panelFrameHeight: CGFloat { panel?.frame.height ?? 0 }
    var isVirtualMicRefreshActive: Bool { virtualMicRefreshTask != nil }

    var statusButtonScreenRectForTesting: NSRect {
        let screen = statusItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return currentStatusButtonScreenRect(fallbackVisibleFrame: visibleFrame)
    }

    // MARK: Lifecycle

    func attach(model: AppModel) {
        detach()
        self.model = model
        self.isAttached = true
        toggleState.reset()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.imagePosition = .imageLeading
        }
        statusItem = item

        updateStatusButton()
        observeMenuBarStatus()
    }

    func detach() {
        isAttached = false
        close()
        virtualMicRefreshTask?.cancel()
        virtualMicRefreshTask = nil
        toggleState.reset()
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
        toggleFromStatusItem()
    }

    func toggleFromStatusItem(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        pointer: NSPoint = NSEvent.mouseLocation
    ) {
        let buttonRect = statusButtonScreenRectForTesting
        switch toggleState.handleStatusItemClick(
            now: now,
            isCurrentlyOpen: isOpen,
            buttonRect: buttonRect,
            pointer: pointer
        ) {
        case .open:
            open()
        case .close:
            close()
        case .ignore:
            statusItem?.button?.highlight(false)
        }
    }

    func handleResignActiveForTesting(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        pointer: NSPoint = NSEvent.mouseLocation
    ) {
        guard isOpen else { return }
        let buttonRect = statusButtonScreenRectForTesting
        if toggleState.handleResignActive(now: now, buttonRect: buttonRect, pointer: pointer) {
            close()
        }
    }

    func open() {
        guard let model else { return }
        model.setPopoverVisible(true)
        model.refresh()
        startVirtualMicRefreshLoop(model: model)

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

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusItem?.button?.highlight(self.isOpen)
        }
    }

    func close() {
        removeDismissMonitors()
        virtualMicRefreshTask?.cancel()
        virtualMicRefreshTask = nil
        panel?.orderOut(nil)
        statusItem?.button?.highlight(false)
        model?.setPopoverVisible(false)
    }

    private func startVirtualMicRefreshLoop(model: AppModel) {
        virtualMicRefreshTask?.cancel()
        virtualMicRefreshTask = Task { @MainActor [weak self, weak model] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.isOpen, let model else { break }
                model.refreshVirtualMic()
            }
        }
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
        panel.hidesOnDeactivate = false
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

    // MARK: Dismiss Monitors (NSMenu-Safe & Status-Button-Safe)

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let now = ProcessInfo.processInfo.systemUptime
            let pointer = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.isOpen else { return }
                let buttonRect = self.statusButtonScreenRectForTesting
                if self.toggleState.handleGlobalMouseDown(now: now, buttonRect: buttonRect, pointer: pointer) {
                    self.close()
                }
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isOpen else { return event }
            let targetWindow = event.window
            let isPanel = (targetWindow != nil && targetWindow === self.panel)
            let isStatusWindow = (targetWindow != nil && targetWindow === self.statusItem?.button?.window)
            let isPopupMenu = targetWindow.map { self.isPopupMenuWindow($0) } ?? false
            let buttonRect = self.statusButtonScreenRectForTesting
            let pointer = NSEvent.mouseLocation

            if self.toggleState.handleLocalMouseDown(
                isPanel: isPanel,
                isStatusWindow: isStatusWindow,
                isPopupMenu: isPopupMenu,
                buttonRect: buttonRect,
                pointer: pointer
            ) {
                self.close()
            }
            return event
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let now = ProcessInfo.processInfo.systemUptime
            let pointer = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                self?.handleResignActiveForTesting(now: now, pointer: pointer)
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
