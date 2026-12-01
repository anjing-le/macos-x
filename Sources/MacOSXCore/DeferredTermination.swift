import Foundation
import CoreFoundation

/// Asynchronous, single-flight cleanup. Approval survives AppKit's second query;
/// a refused attempt remains retryable. Callers must use isApproved before isPending.
@MainActor public final class DeferredTermination {
    public private(set) var isPending = false
    public private(set) var isApproved = false
    public init() {}
    public func request(prepare: @escaping (@escaping (Bool) -> Void) -> Void,
                        cleanup: @escaping (@escaping () -> Void) -> Void,
                        reply: @escaping (Bool) -> Void) {
        guard !isPending else { return }
        isPending = true
        RunLoop.main.perform(inModes: [.default, .init("NSModalPanelRunLoopMode"), .init("NSEventTrackingRunLoopMode")]) {
            MainActor.assumeIsolated {
                var prepared = false, finished = false
                prepare { [weak self] allowed in
                    guard let self, !prepared else { return }; prepared = true
                    guard allowed else { self.isPending = false; finished = true; reply(false); return }
                    cleanup {
                        guard !finished else { return }; finished = true; self.isApproved = true; reply(true)
                    }
                }
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
