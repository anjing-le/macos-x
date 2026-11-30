import Foundation

public enum UpdateStatus: Equatable, Sendable {
    case idle, preparing, ready(String), installing, retry(String)
    public var menuTitle: String {
        if let version = readyVersion { return AppLanguage.text("重启并更新至 {0}", version) }
        if self == .preparing { return AppLanguage.text("正在准备更新…") }
        if case .retry = self { return AppLanguage.text("上次更新未完成 · 点击重新检查") }
        return AppLanguage.text("检查更新…")
    }
    public var readyVersion: String? { if case let .ready(version) = self { return version }; return nil }
}
