import Foundation

/// AppKit must receive its asynchronous reply only after the delegate returned
/// terminateLater. Single-flight cleanup also survives duplicate quit requests.
@MainActor public final class DeferredTermination {
    public private(set) var isPending = false
    public init() {}
    public func request(prepare: @escaping (@escaping (Bool) -> Void) -> Void,
                        cleanup: @escaping (@escaping () -> Void) -> Void,
                        reply: @escaping (Bool) -> Void) {
        guard !isPending else { return }
        isPending = true
        DispatchQueue.main.async {
            var prepared = false, finished = false
            prepare { [weak self] allowed in
                guard let self, !prepared else { return }; prepared = true
                guard allowed else { self.isPending = false; finished = true; reply(false); return }
                cleanup {
                    guard !finished else { return }; finished = true; reply(true)
                }
            }
        }
    }
}
