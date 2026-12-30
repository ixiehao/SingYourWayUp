import AppKit
import AVFoundation
import SwiftUI

@MainActor
final class PracticeWindowDelegate: NSObject, NSApplicationDelegate {
    private weak var practiceWindow: NSWindow?
    var openPracticeWindow: (() -> Void)?
    /// Runs before the practice window is torn down so playback, the microphone
    /// and guide tones never outlive the window they belong to.
    var onPracticeWindowClose: (() -> Void)?
    var onTerminate: (() -> Void)?
    var onAudioConfigurationChange: ((Any?) -> Void)?

    /// Wires the model once the practice window first appears. The hooks live
    /// on the delegate so closing the window cannot leave audio running or
    /// lose playback progress, and termination still saves afterwards.
    func attach(model: PracticeModel) {
        onPracticeWindowClose = { [weak model] in
            guard let model else { return }
            model.pause()
            model.feedback.stop()
            model.stopGuideTone()
            model.save()
        }
        onTerminate = { [weak model] in model?.save() }
        onAudioConfigurationChange = { [weak model] object in
            guard let model else { return }
            if model.audio.owns(object) { model.pause() }
            if model.feedback.enabled { model.feedback.stop(status: "音频设备已变化。请确认输入后重新开启麦克风。") }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(audioConfigurationChanged(_:)),
                                               name: NSNotification.Name.AVAudioEngineConfigurationChange, object: nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }

    @objc private func audioConfigurationChanged(_ notification: Notification) {
        onAudioConfigurationChange?(notification.object)
    }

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
        onPracticeWindowClose?()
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
