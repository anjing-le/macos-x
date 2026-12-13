#if MX_COMPAT
import AppKit
import MacOSXCore
import os

// The compatibility edition never reads a modern OTA feed. Only an explicit
// user action opens the release selector. No privileged updater on old systems.
final class UpdateController {
    let status: UpdateStatus = .idle
    let canCheckForUpdates = true
    let installationApproved = false
    var onStatusChanged: ((UpdateStatus) -> Void)?
    var restartBlockReason: () -> String? = { nil }
    var presentationWindow: () -> NSWindow? = { nil }
    func start() {}
    func showBlockedRestart(_ message: String) { onStatusChanged?(.retry(message)) }
    func prepareForApplicationQuit(_ completion: @escaping (Bool) -> Void) { completion(true) }
    func activateUpdate(allowRestart: Bool) {
        if let url = URL(string: "https://github.com/anjing-le/macos-x/releases/latest") {
            NSWorkspace.shared.open(url)
        }
    }
}

// Catalina has os_log but no Swift Logger. Preserve default privacy.
enum LogPrivacy { case `public` }
extension DefaultStringInterpolation {
    mutating func appendInterpolation<T>(_ value: T, privacy: LogPrivacy) {
        appendInterpolation(value)
    }
}
struct Logger {
    private let log: OSLog
    init(subsystem: String, category: String) { log = OSLog(subsystem: subsystem, category: category) }
    func info(_ message: @autoclosure () -> String) { os_log("%{private}@", log: log, type: .info, message()) }
    func notice(_ message: @autoclosure () -> String) { os_log("%{private}@", log: log, type: .default, message()) }
    func error(_ message: @autoclosure () -> String) { os_log("%{private}@", log: log, type: .error, message()) }
}
#endif
