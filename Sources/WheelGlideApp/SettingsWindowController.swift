import AppKit
import WheelGlideCore
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let controller: ScrollEngineController
    private let appTracker: ExternalAppTracker
    private var window: NSWindow?

    init(controller: ScrollEngineController, appTracker: ExternalAppTracker) {
        self.controller = controller
        self.appTracker = appTracker
        super.init()
    }

    func showWindowAndActivate() {
        controller.refreshDevices()
        controller.refreshLaunchAtLoginStatus()
        controller.refreshConflictingApps()
        controller.recheckAccessibilityNow()

        var didJustCreate = false
        if window == nil {
            let rootView = SettingsMainView(
                controller: controller,
                appTracker: appTracker
            )
            let hostingController = NSHostingController(rootView: rootView)
            hostingController.sizingOptions = []

            let createdWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            createdWindow.title = L10n.tr("window.title")
            createdWindow.subtitle = L10n.tr("window.subtitle")
            createdWindow.contentViewController = hostingController
            createdWindow.contentMinSize = NSSize(width: 880, height: 600)
            createdWindow.setContentSize(NSSize(width: 960, height: 680))
            createdWindow.isReleasedWhenClosed = false
            createdWindow.delegate = self
            createdWindow.center()
            self.window = createdWindow
            didJustCreate = true
        } else {
            window?.title = L10n.tr("window.title")
            window?.subtitle = L10n.tr("window.subtitle")
        }

        controller.isTelemetryEnabled = true
        AppBrandAssets.configureApplicationIcon()
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate()
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()

        if didJustCreate, let createdWindow = window {
            createdWindow.setContentSize(NSSize(width: 960, height: 680))
            createdWindow.center()
        }
    }

    func windowWillClose(_ notification: Notification) {
        controller.isTelemetryEnabled = false
    }

    func windowDidMiniaturize(_ notification: Notification) {
        controller.isTelemetryEnabled = false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        controller.isTelemetryEnabled = true
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let win = window else { return }
        if !win.isVisible || win.isMiniaturized {
            controller.isTelemetryEnabled = false
        } else {
            controller.isTelemetryEnabled = win.occlusionState.contains(.visible)
        }
    }
}
