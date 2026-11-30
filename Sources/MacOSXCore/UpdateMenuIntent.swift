import Foundation

/// A background completion cannot turn a check under the pointer into consent
/// to restart. Keep the tracked wording/intent, disable changed states until reopen.
public struct UpdateMenuIntent {
    public private(set) var status: UpdateStatus = .idle
    private var snapshot: UpdateStatus = .idle
    private var tracking = false
    public init() {}
    public mutating func receive(_ status: UpdateStatus) { self.status = status }
    public mutating func beginTracking() { snapshot = status; tracking = true }
    public mutating func endTracking() { tracking = false }
    public var displayStatus: UpdateStatus { tracking ? snapshot : status }
    public var canActivate: Bool { !tracking || status == snapshot }
    public var allowsRestart: Bool { snapshot.readyVersion != nil && snapshot.readyVersion == status.readyVersion }
}
