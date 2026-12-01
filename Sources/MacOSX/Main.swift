import AppKit
import OSLog

@main
enum MacOSXMain {
    @MainActor
    static func main() {
        let identifier = Bundle.main.bundleIdentifier ?? "cc.anjing.macos-x.development"
        let logger = Logger(subsystem: identifier, category: "lifecycle")
        do {
            let instance = try ApplicationInstance(identifier: identifier)
            guard instance.isPrimary else { instance.requestReopen(); logger.info("Duplicate startup forwarded to primary"); return }
            // Old clients did not hold the lease. Do not start a second module
            // set beside an already launched legacy client, or terminate its work.
            if let legacy = ApplicationInstance.otherProcesses(identifier: identifier).first(where: { $0.isFinishedLaunching }) {
                _ = legacy.activate(options: []); logger.notice("Legacy instance still running; startup forwarded"); return
            }
            let app = MacOSXApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            instance.observeReopen { _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false) }
            logger.info("Starting pid=\(getpid()) build=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development", privacy: .public)")
            withExtendedLifetime((delegate, instance)) { app.run() }
        } catch { logger.error("Startup lease failed errno=\((error as NSError).code); no duplicate instance started") }
    }
}
