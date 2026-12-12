import AppKit
import Sparkle
import MacOSXCore
import Darwin

enum UpdatePanelProgress { case hidden, indeterminate, fraction(Double) }
@MainActor final class UpdatePanel {
    static var userApproved = false
    init(presentationWindow: @escaping () -> NSWindow? = { nil }) {}
    func show(title: String, detail: String? = nil, progress: UpdatePanelProgress = .hidden,
              primaryTitle: String? = nil, primaryAction: (() -> Void)? = nil,
              secondaryTitle: String? = nil, secondaryAction: (() -> Void)? = nil, onClose: (() -> Void)? = nil) {
        precondition(Self.userApproved, "Background cache attempted to present UI")
        fputs("Fixture panel: \(title) \(detail ?? "")\n", stderr)
    }
    func setProgress(_ value: UpdatePanelProgress, detail: String? = nil) {}
    func dismiss() {}
    func focus() {}
}

/// Private real-engine fixture. No installation is ever approved to the installer;
/// handoff mode deliberately blocks the final ready callback and cancels it.
@MainActor final class FixtureDelegate: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    let driver = UpdateUserDriver(), termination = ApplicationTermination()
    var updater: SPUUpdater?
    var availability: NSKeyValueObservation?
    var cache: VerifiedUpdateArchiveCache!
    var relay: UpdateArchiveRelay?
    var intent: VerifiedUpdateArchive?
    var pending = false, handoff = false, ownsCache = false, approvedDownload = false
    var cacheReady = false, cancelledInstaller = false, allowedToQuit = false
    var sdkDownloads = 0, completed = false
    let report: URL, mode: String
    init(report: URL, mode: String) { self.report = report; self.mode = mode }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let feed = URL(string: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as! String)!
        let key = Data(base64Encoded: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as! String)!
        cache = VerifiedUpdateArchiveCache(directory: report.deletingLastPathComponent().appendingPathComponent("Cache"), feedURL: feed, key: key,
            acceptsURL: { $0.scheme == "http" && $0.host == "127.0.0.1" })
        driver.onArchiveDiscovered = { [weak self] item, _ in
            guard let self else { return }; self.ownsCache = true
            self.cache.prepare(try! VerifiedUpdateArchive(item))
        }
        driver.permitsInstaller = { [weak self] item in self?.handoff == true && self?.intent?.matches(item) == true }
        driver.restartBlockReason = { [weak self] in (self?.sdkDownloads ?? 0) > 0 ? "fixture never allows actual installation" : nil }
        driver.onStatusChanged = { [weak self] status in
            guard let self, status.readyVersion != nil, self.driver.hasPreparedInstaller else { return }
            precondition(self.mode == "handoff" && self.approvedDownload && self.sdkDownloads == 1)
            self.cancelledInstaller = true; self.driver.cancelForApplicationQuit()
        }
        cache.onReady = { [weak self] package in
            guard let self else { return }
            precondition(NSApp.windows.isEmpty && self.mode != "tampered")
            self.cacheReady = true
            self.driver.showCachedReady(package.archive) { [weak self] in self?.beginHandoff(package) }
            if self.mode == "handoff" {
                UpdatePanel.userApproved = true; self.approvedDownload = true; self.driver.restartIfReady()
            } else if self.mode == "forced" {
                self.writeReport(signatureRejected: false)
                Darwin.kill(getpid(), SIGKILL) // Deliberately bypass every app quit/cleanup callback.
            } else {
                self.writeReport(signatureRejected: false); self.quit()
            }
        }
        cache.onError = { [weak self] error in
            guard let self else { return }
            guard self.mode == "tampered", !self.cacheReady, case ArchiveCacheError.signature = error else { fatalError("Unexpected cache error: \(error)") }
            self.writeReport(signatureRejected: true); self.quit()
        }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        self.updater = updater
        try! updater.start()
        availability = updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { if self?.pending == true { self?.launchHandoff() } }
        }
        updater.checkForUpdatesInBackground()
    }
    func beginHandoff(_ package: VerifiedUpdatePackage) {
        precondition(driver.installationApproved && sdkDownloads == 0)
        intent = package.archive; relay = try! UpdateArchiveRelay(package); pending = true
        if updater!.canCheckForUpdates { launchHandoff() }
    }
    func launchHandoff() { guard pending else { return }; fputs("launch handoff\n", stderr); pending = false; handoff = true; updater!.checkForUpdates() }
    func feedURLString(for updater: SPUUpdater) -> String? {
        if handoff, let feed = relay?.feedURL { return feed.absoluteString }
        return Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
    }
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        precondition(handoff && intent?.matches(item) == true && relay != nil)
        sdkDownloads += 1; request.url = relay!.archiveURL
    }
    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) { relay?.stop(); relay = nil }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        fputs("cycle finished: \(String(describing: error)) pending=\(pending)\n", stderr)
        if pending { RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in MainActor.assumeIsolated { self?.launchHandoff() } }; return }
        if cancelledInstaller {
            precondition(error == nil && NSApp.windows.isEmpty)
            driver.finishUpdateCycle(); writeReport(signatureRejected: false); quit()
        } else if !ownsCache { precondition(error == nil, "Signed discovery failed: \(String(describing: error))") }
    }
    func writeReport(signatureRejected: Bool) {
        precondition(!completed); completed = true
        let values: [String: Any] = ["mode": mode, "cacheReady": cacheReady, "approved": approvedDownload,
            "sdkDownloads": sdkDownloads, "signatureRejected": signatureRejected, "windows": NSApp.windows.count,
            "cancelledInstaller": cancelledInstaller, "loopbackFeed": relay?.feedURL != nil]
        try! JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]).write(to: report, options: .atomic)
    }
    func quit() {
        cache.cancel(); driver.cancelForApplicationQuit(); allowedToQuit = true
        RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { NSApp.terminate(nil) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        precondition(allowedToQuit)
        return termination.request(sender, prepare: { $0(true) }, cleanup: { $0() })
    }
}
@main struct LifecycleFixture {
    @MainActor static func main() {
        var gate = ArchiveProgressGate()
        let events = (0...10000).filter { gate.advance(Int64($0), total: 10000) }
        precondition(events.count == 101 && events.last == 10000)
        precondition(!gate.advance(10000, total: 10000) && !gate.advance(1, total: 10000))
        _ = MacOSXApplication.shared; NSApp.setActivationPolicy(.accessory)
        let identifier = Bundle.main.bundleIdentifier!
        UserDefaults.standard.removePersistentDomain(forName: identifier)
        let delegate = FixtureDelegate(report: URL(fileURLWithPath: CommandLine.arguments[1]), mode: CommandLine.arguments[2])
        NSApp.delegate = delegate
        withExtendedLifetime(delegate) { NSApp.run() }
    }
}
