import AppKit
import Sparkle
import MacOSXCore

// The real Sparkle engine, private host bundle and private signed loopback feed.
// Never starts installation, presents a window, or accesses the installed product.
enum UpdatePanelProgress { case hidden, indeterminate, fraction(Double) }
@MainActor final class UpdatePanel {
    init(presentationWindow: @escaping () -> NSWindow? = { nil }) {}
    func show(title: String, detail: String? = nil, progress: UpdatePanelProgress = .hidden,
              primaryTitle: String? = nil, primaryAction: (() -> Void)? = nil,
              secondaryTitle: String? = nil, secondaryAction: (() -> Void)? = nil, onClose: (() -> Void)? = nil) {
        fatalError("Background preparation attempted to present UI")
    }
    func setProgress(_ value: UpdatePanelProgress, detail: String? = nil) {}
    func dismiss() {}
    func focus() {}
}
@MainActor final class FixtureDelegate: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    let driver = UpdateUserDriver()
    var updater: SPUUpdater?
    var ready = false, cancelling = false, allowedToQuit = false
    let termination = DeferredTermination()
    let report: URL
    let tampered: Bool
    init(report: URL, tampered: Bool) { self.report = report; self.tampered = tampered }
    func applicationDidFinishLaunching(_ notification: Notification) {
        print("private updater starting"); fflush(stdout)
        driver.onStatusChanged = { [weak self] state in
            print("private update state: \(state)"); fflush(stdout)
            guard let self, state.readyVersion != nil else { return }
            precondition(!self.tampered && !self.driver.installationApproved)
            precondition(NSApp.windows.isEmpty)
            self.ready = true; self.cancelling = true
            // Exactly the production normal-quit policy; do not approve install/relaunch.
            self.driver.cancelForApplicationQuit()
        }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        self.updater = updater
        do { try updater.start(); updater.checkForUpdatesInBackground() }
        catch { fatalError("Private Sparkle startup failed: \(error)") }
    }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        print("private update cycle ended: \((error as NSError?)?.code ?? 0)"); fflush(stdout)
        precondition(NSApp.windows.isEmpty && !driver.installationApproved)
        if tampered {
            var current = error as NSError?, validationFailed = false
            for _ in 0..<8 {
                guard let value = current else { break }
                if value.domain == SUSparkleErrorDomain && value.code == Int(SUError.validationError.rawValue) { validationFailed = true }
                current = value.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            precondition(validationFailed && !ready, "Invalid signature must fail cryptographic validation before ready")
        }
        else { precondition(ready && cancelling && error == nil, "Cancel must finish the real Sparkle cycle") }
        driver.finishUpdateCycle()
        let result: [String: Any] = ["ready": ready, "tampered": tampered, "approved": false, "windows": NSApp.windows.count,
                                     "cycleFinished": true, "errorCode": (error as NSError?)?.code ?? 0]
        try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: report, options: .atomic)
        allowedToQuit = true
        RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { NSApp.terminate(nil) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        precondition(allowedToQuit)
        termination.request(prepare: { $0(true) }, cleanup: { $0() }, reply: { sender.reply(toApplicationShouldTerminate: $0) })
        return .terminateLater
    }
}
@main struct LifecycleFixture {
    @MainActor static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let identifier = Bundle.main.bundleIdentifier!
        UserDefaults.standard.removePersistentDomain(forName: identifier)
        let delegate = FixtureDelegate(report: URL(fileURLWithPath: CommandLine.arguments[1]), tampered: CommandLine.arguments[2] == "tampered")
        NSApp.delegate = delegate
        NSApp.run()
        print("private app run returned"); fflush(stdout)
        UserDefaults.standard.removePersistentDomain(forName: identifier)
        withExtendedLifetime(delegate) {}
    }
}
