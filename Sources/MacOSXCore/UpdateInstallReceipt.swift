import Foundation

/// Advisory restart recovery only, never installation authorization.
public struct UpdateInstallReceipt: Codable, Equatable, Sendable {
    public let build: String
    public let version: String
    public init(build: String, version: String) { self.build = build; self.version = version }
    public func isSatisfied(by currentBuild: String) -> Bool {
        if let expected = UInt64(build), let current = UInt64(currentBuild) { return current >= expected }
        return !build.isEmpty && currentBuild == build
    }
}
