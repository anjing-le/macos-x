import AppKit
import MacOSXCore
import CoreFoundation
import Darwin

/// AppleEvents and callers on the main dispatch queue must return before AppKit
/// enters its terminateLater wait; cleanup itself may need that dispatch queue.
@MainActor final class MacOSXApplication: NSApplication {
    private var quitQueued = false
    override func terminate(_ sender: Any?) {
        guard !quitQueued else { return }
        quitQueued = true
        RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.terminateFromRunLoop()
                self.quitQueued = false
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    private func terminateFromRunLoop() { super.terminate(nil) }
}

/// One implementation for menus, AppleEvents and the updater. AppKit can ask
/// again after the async approval; that query must return terminateNow.
@MainActor final class ApplicationTermination {
    private let sequence = DeferredTermination()
    var isPending: Bool { sequence.isPending }
    func request(_ application: NSApplication, canBegin: () -> Bool = { true },
                 prepare: @escaping (@escaping (Bool) -> Void) -> Void,
                 cleanup: @escaping (@escaping () -> Void) -> Void,
                 didReply: @escaping (Bool) -> Void = { _ in }) -> NSApplication.TerminateReply {
        if sequence.isApproved { return .terminateNow }
        if sequence.isPending { return .terminateLater }
        guard canBegin() else { return .terminateCancel }
        sequence.request(prepare: prepare, cleanup: cleanup) { allowed in
            didReply(allowed); application.reply(toApplicationShouldTerminate: allowed)
        }
        return .terminateLater
    }
}

/// The lease stays open for the process lifetime. Never unlink it: replacing an
/// inode while another process holds its lock would permit two owners.
@MainActor final class ApplicationInstance {
    private var descriptor: Int32 = -1
    private var observer: NSObjectProtocol?
    private let notification: Notification.Name
    let isPrimary: Bool
    init(identifier: String, directory: URL? = nil) throws {
        guard !identifier.isEmpty, identifier.utf8.count < 180,
              identifier.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil else { throw POSIXError(.EINVAL) }
        notification = Notification.Name(identifier + ".reopen-primary.v1")
        let directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(identifier, isDirectory: true).appendingPathComponent("Runtime", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let values = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isSymbolicLink != true, values.isDirectory == true else { throw POSIXError(.EINVAL) }
        let fd = open(directory.appendingPathComponent("instance.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd); throw POSIXError(.EPERM)
        }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { descriptor = fd; isPrimary = true }
        else {
            let error = errno; close(fd)
            guard error == EWOULDBLOCK || error == EAGAIN else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
            isPrimary = false
        }
    }
    func observeReopen(_ action: @escaping @MainActor () -> Void) {
        guard isPrimary, observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: notification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
    }
    func requestReopen() {
        DistributedNotificationCenter.default().postNotificationName(notification, object: nil, userInfo: nil, deliverImmediately: true)
    }
    static func otherProcesses(identifier: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { !$0.isTerminated && $0.processIdentifier != getpid() }
    }
    deinit {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        if descriptor >= 0 { close(descriptor) }
    }
}
