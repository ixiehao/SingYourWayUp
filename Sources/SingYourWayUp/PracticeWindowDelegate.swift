import AppKit
import SwiftUI

@MainActor
final class PracticeWindowDelegate: NSObject, NSApplicationDelegate {
    private weak var practiceWindow: NSWindow?
    var openPracticeWindow: (() -> Void)?

    func register(_ window: NSWindow) {
        guard window !== practiceWindow else { return }
        if let practiceWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: practiceWindow)
        }
        practiceWindow = window
        NotificationCenter.default.addObserver(self, selector: #selector(practiceWindowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
    }

    @objc private func practiceWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === practiceWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        practiceWindow = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        // Settings and utility windows count as visible in the Dock callback.
        guard let practiceWindow else {
            guard let openPracticeWindow else { return true }
            openPracticeWindow()
            return false
        }
        guard practiceWindow.isMiniaturized || !practiceWindow.isVisible else { return true }
        restore(practiceWindow)
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard let application = notification.object as? NSApplication,
              let practiceWindow, practiceWindow.isMiniaturized,
              !application.windows.contains(where: { $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey })
        else { return }
        restore(practiceWindow)
    }

    private func restore(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

struct PracticeWindowRegistration: NSViewRepresentable {
    let delegate: PracticeWindowDelegate

    func makeNSView(context: Context) -> RegistrationView {
        let view = RegistrationView()
        view.didAttach = { [weak delegate] window in delegate?.register(window) }
        return view
    }

    func updateNSView(_ view: RegistrationView, context: Context) {}

    final class RegistrationView: NSView {
        var didAttach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { didAttach?(window) }
        }
    }
}
