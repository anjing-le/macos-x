import AppKit
import MacOSXCore
import Darwin

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    let termination = ApplicationTermination()
    let report: URL, mode: String
    var requests = 0, cleanups = 0, reopens = 0
    let start = ProcessInfo.processInfo.systemUptime
    init(_ mode: String, _ report: URL) { self.mode = mode; self.report = report }
    func record(_ phase: String) {
        let data: [String: Any] = ["phase": phase, "requests": requests, "cleanups": cleanups, "reopens": reopens, "windows": NSApp.windows.count, "seconds": ProcessInfo.processInfo.systemUptime-start]
        try! JSONSerialization.data(withJSONObject: data).write(to: report, options: .atomic)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        precondition(NSApp.windows.isEmpty); record("ready")
        if mode == "dispatch" { DispatchQueue.main.async { NSApp.terminate(nil) } }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        requests += 1; record("requested")
        let result = termination.request(sender, prepare: { [self] reply in reply(!(mode == "refuse" && requests == 1)) }, cleanup: { [self] done in
            cleanups += 1
            // Same path as file/transfer cleanup: utility work, then main queue.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
                DispatchQueue.main.async { done() }
            }
        }, didReply: { [self] allowed in
            if allowed {
                precondition(termination.request(sender, prepare: { _ in fatalError("Repeated approval prepared twice") }, cleanup: { _ in fatalError("Repeated approval cleaned twice") }) == .terminateNow)
            }
            record(allowed ? "complete" : "refused")
        })
        if result == .terminateNow { record("complete") }
        return result
    }
}
@main struct LifecycleRegression {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        if args[1] == "--probe-others" {
            let values = ApplicationInstance.otherProcesses(identifier: Bundle.main.bundleIdentifier!).map(\.processIdentifier)
            print(String(data: try JSONEncoder().encode(values), encoding: .utf8)!); return
        }
        if args[1] == "--reject-lease" {
            do { _ = try ApplicationInstance(identifier: Bundle.main.bundleIdentifier!, directory: URL(fileURLWithPath: args[2])); fatalError("Symlink lease accepted") }
            catch { return }
        }
        if args[1] == "--quit" {
            guard let target = NSRunningApplication(processIdentifier: Int32(args[2])!) else { return }
            precondition((target.bundleIdentifier == Bundle.main.bundleIdentifier || target.bundleIdentifier == Bundle.main.bundleIdentifier! + ".entry") && target.processIdentifier != getpid())
            _ = target.terminate(); return
        }
        let mode = args[1], root = URL(fileURLWithPath: args[2]), report = URL(fileURLWithPath: args[3])
        let lease = try ApplicationInstance(identifier: Bundle.main.bundleIdentifier!, directory: root)
        if !lease.isPrimary {
            lease.requestReopen()
            try Data("secondary".utf8).write(to: report); return
        }
        let app = MacOSXApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Delegate(mode, report); app.delegate = delegate
        lease.observeReopen { delegate.reopens += 1; delegate.record("ready") }
        withExtendedLifetime((lease, delegate)) { app.run() }
    }
}
