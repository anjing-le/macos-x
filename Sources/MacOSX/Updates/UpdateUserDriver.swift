import MacOSXCore
import AppKit
import Sparkle

/// Discovery stays download-only until explicit consent authorizes Sparkle installation.
@MainActor
final class UpdateUserDriver: NSObject, SPUUserDriver {
    private enum Phase { case idle, checking, choosing, downloading, extracting, ready, installing }
    private var phase: Phase = .idle
    private var userInitiatedSession = false
    var onInstallAuthorized: ((UpdateInstallReceipt) -> Void)?
    var onStatusChanged: ((UpdateStatus) -> Void)?
    var onArchiveDiscovered: ((SUAppcastItem, Bool) -> Void)?
    var permitsInstaller: ((SUAppcastItem) -> Bool)?
    var cancellingLegacyInstaller = false
    private var cachedRestart: (() -> Void)?
    var hasPreparedInstaller: Bool { readyReply != nil || retryInstallation != nil }
    func showCachedReady(_ archive: VerifiedUpdateArchive, restart: @escaping () -> Void) {
        targetVersion = archive.version; targetBuild = archive.build
        clearResponse(); panel?.dismiss(); cancelDownload = nil
        cachedRestart = restart; readyReply = nil; retryInstallation = nil
        phase = .ready; setStatus(.ready(targetVersion))
    }
    var restartBlockReason: () -> String? = { nil }
    private(set) var installationApproved = false
    private var readyReply: ((SPUUserUpdateChoice) -> Void)?
    private var cancelDownload: (() -> Void)?
    private var retryInstallation: (() -> Void)?
    private var blockedRestartReason: String?
    private var quitting = false
    private(set) var status: UpdateStatus = .idle
    private func setStatus(_ value: UpdateStatus) { status = value; onStatusChanged?(value) }

    func cancelForApplicationQuit() {
        quitting = true; cachedRestart = nil; setStatus(.idle)
        let pendingResponse = response; clearResponse()
        if let readyReply { self.readyReply = nil; readyReply(.skip) }
        else if let cancelDownload { self.cancelDownload = nil; cancelDownload() }
        else { pendingResponse?(false) }
        // Extraction has no download cancellation: wait for ready, then cancel installation.
    }
    func finishUpdateCycle() { dismissUpdateInstallation(); quitting = false; installationApproved = false }
    func cancelApplicationQuit() { quitting = false }
    func showQuitPreparationFailure() {
        prompt(title: AppLanguage.text("暂时无法退出"), detail: AppLanguage.text("更新准备尚未结束，请稍后重试退出。"), primary: AppLanguage.text("好")) { _ in }
    }
    func offerPreparedUpdate() {
        guard phase == .ready else { return }
        prompt(title: AppLanguage.text("更新已就绪"), detail: targetVersion, primary: AppLanguage.text("安装并重启"), secondary: AppLanguage.text("稍后")) { [weak self] accepted in
            guard let self else { return }; self.phase = .ready
            if accepted { self.restartIfReady() }
        }
    }
    func restartIfReady() {
        guard phase == .ready, readyReply != nil || retryInstallation != nil || cachedRestart != nil else { return }
        if let reason = restartBlockReason() { showBlockedRestart(reason); return }
        blockedRestartReason = nil
        let firstApproval = !installationApproved
        clearResponse(); installationApproved = true; userInitiatedSession = true
        phase = .installing; setStatus(.installing)
        if firstApproval, !targetBuild.isEmpty { onInstallAuthorized?(UpdateInstallReceipt(build: targetBuild, version: targetVersion)) }
        panel?.dismiss()
        if let cachedRestart { self.cachedRestart = nil; cachedRestart() }
        else if let readyReply { self.readyReply = nil; readyReply(.install) }
        else if let retryInstallation { self.retryInstallation = nil; retryInstallation() }
    }
    func showBlockedRestart(_ reason: String) {
        blockedRestartReason = reason
        phase = .ready; setStatus(.ready(targetVersion))
        prompt(title: AppLanguage.text("先完成当前操作"), detail: reason, primary: AppLanguage.text("重试更新"), secondary: AppLanguage.text("稍后")) { [weak self] accepted in
            guard let self else { return }; self.phase = .ready
            if accepted { self.restartIfReady() }
        }
    }
    var presentationWindow: () -> NSWindow? = { nil }
    private var panel: UpdatePanel?
    private var response: ((Bool) -> Void)?
    private var screen: UInt64 = 0
    private var expectedBytes: UInt64 = 0
    private var receivedBytes: UInt64 = 0
    private let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private var targetVersion = ""
    private var targetBuild = ""

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        phase = .choosing
        prompt(title: AppLanguage.text("自动检查更新"), detail: AppLanguage.text("后台下载并验签，点击后安装并重启"), primary: AppLanguage.text("允许"), secondary: AppLanguage.text("手动检查")) { allowed in
            reply(SUUpdatePermissionResponse(automaticUpdateChecks: allowed,
                automaticUpdateDownloading: NSNumber(value: false), sendSystemProfile: false))
        }
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        userInitiatedSession = true
        phase = .checking; setStatus(.preparing)
        prompt(title: AppLanguage.text("检查更新"), progress: .indeterminate, secondary: AppLanguage.text("取消")) { _ in cancellation() }
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        userInitiatedSession = state.userInitiated
        installationApproved = permitsInstaller?(appcastItem) == true
        if quitting { reply(state.stage == .installing ? .skip : .dismiss); return }
        targetVersion = String(appcastItem.displayVersionString.prefix(40))
        targetBuild = String(appcastItem.versionString.prefix(40))
        if appcastItem.isInformationOnlyUpdate {
            guard state.userInitiated else { reply(.dismiss); return }
            let url = appcastItem.infoURL
            let canOpen = url?.scheme == "https" && url?.host != nil && url?.user == nil && url?.password == nil
            prompt(title: AppLanguage.text("更新说明"), detail: targetVersion, primary: canOpen ? AppLanguage.text("查看") : nil, secondary: AppLanguage.text("关闭")) { accepted in
                if accepted, canOpen, let url { NSWorkspace.shared.open(url) }
                reply(.dismiss)
            }
            return
        }
        if state.stage == .installing && !installationApproved {
            cancellingLegacyInstaller = true
            reply(.skip); onArchiveDiscovered?(appcastItem, state.userInitiated)
        } else if state.stage == .installing {
            showReady(toInstallAndRelaunch: reply)
        } else if installationApproved {
            setStatus(.preparing); reply(.install)
        } else {
            clearResponse(); reply(.dismiss)
            onArchiveDiscovered?(appcastItem, state.userInitiated)
        }
    }

    // This app's feed deliberately has no linked release notes or web views.
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let nsError = error as NSError
        let reason = (nsError.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value
        if reason != nil { setStatus(.idle) }
        guard userInitiatedSession else { acknowledgement(); return }
        phase = .choosing
        let title: String
        let detail: String?
        switch reason {
        case SPUNoUpdateFoundReason.onLatestVersion.rawValue:
            title = AppLanguage.text("已是最新版本")
            detail = currentVersion
        case SPUNoUpdateFoundReason.onNewerThanLatestVersion.rawValue:
            title = AppLanguage.text("无需更新")
            detail = currentVersion
        case SPUNoUpdateFoundReason.systemIsTooOld.rawValue:
            title = AppLanguage.text("需要更新 macOS")
            detail = AppLanguage.text("当前系统不支持此版本")
        case SPUNoUpdateFoundReason.systemIsTooNew.rawValue,
             SPUNoUpdateFoundReason.hardwareDoesNotSupportARM64.rawValue:
            title = AppLanguage.text("暂无兼容更新")
            detail = AppLanguage.text("当前 Mac 不支持此版本")
        default:
            title = AppLanguage.text("未找到可用更新")
            detail = nsError.localizedRecoverySuggestion ?? nsError.localizedDescription
        }
        prompt(title: title, detail: detail, primary: AppLanguage.text("好")) { _ in acknowledgement() }
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        readyReply = nil; cancelDownload = nil; retryInstallation = nil; setStatus(.idle)
        guard userInitiatedSession else { acknowledgement(); return }
        phase = .choosing
        let nsError = error as NSError
        let detail = nsError.domain == NSURLErrorDomain
            ? AppLanguage.text("网络连接失败，请稍后重试")
            : (nsError.localizedRecoverySuggestion ?? nsError.localizedDescription)
        prompt(title: AppLanguage.text("更新失败"), detail: detail, primary: AppLanguage.text("好")) { _ in acknowledgement() }
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        phase = .downloading; cancelDownload = cancellation; setStatus(.preparing)
        if quitting { cancelDownload = nil; cancellation(); return }
        expectedBytes = 0
        receivedBytes = 0
        guard userInitiatedSession else { return }
        prompt(title: AppLanguage.text("正在下载"), detail: targetVersion, progress: .indeterminate, secondary: AppLanguage.text("取消")) { [weak self] _ in self?.cancelDownload = nil; cancellation() }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        guard phase == .downloading else { return }
        expectedBytes = expectedContentLength
        updateDownloadProgress()
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard phase == .downloading else { return }
        let (sum, overflow) = receivedBytes.addingReportingOverflow(length)
        receivedBytes = overflow ? .max : sum
        updateDownloadProgress()
    }

    func showCacheProgress(written: Int64, total: Int64) {
        guard phase == .downloading else { return }
        receivedBytes = UInt64(max(0, written)); expectedBytes = UInt64(max(0, total)); updateDownloadProgress()
    }
    private func updateDownloadProgress() {
        guard userInitiatedSession else { return }
        guard expectedBytes > 0 else {
            panel?.setProgress(.indeterminate, detail: targetVersion)
            return
        }
        let progress = min(1, Double(receivedBytes) / Double(expectedBytes))
        panel?.setProgress(.fraction(progress), detail: "\(targetVersion) · \(Int(progress * 100))%")
    }

    func showDownloadDidStartExtractingUpdate() {
        phase = .extracting; cancelDownload = nil
        clearResponse()
        guard userInitiatedSession, !quitting else { return }
        presentation.show(title: AppLanguage.text("准备安装"), detail: targetVersion, progress: .indeterminate)
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        guard phase == .extracting, userInitiatedSession else { return }
        panel?.setProgress(progress.isFinite ? .fraction(max(0, min(1, progress))) : .indeterminate)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        clearResponse(); cancelDownload = nil
        if quitting { reply(.skip); return }
        cachedRestart = nil; readyReply = reply; phase = .ready; panel?.dismiss()
        if installationApproved { restartIfReady() }
        else { setStatus(.ready(targetVersion)) }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        retryInstallation = applicationTerminated ? nil : retryTerminatingApplication
        if !applicationTerminated, let reason = restartBlockReason() ?? blockedRestartReason {
            showBlockedRestart(reason); return
        }
        phase = .installing; setStatus(.installing)
        clearResponse()
        presentation.show(title: AppLanguage.text("正在安装"), progress: .indeterminate,
            primaryTitle: applicationTerminated ? nil : AppLanguage.text("重试更新"),
            primaryAction: applicationTerminated ? nil : { [weak self] in
                guard let self else { return }; self.phase = .ready; self.restartIfReady()
            })
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        setStatus(.idle)
        // Do not access the replaced bundle from this old process or show a completion popup.
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        phase = .idle; setStatus(.idle)
        readyReply = nil; cachedRestart = nil; cancelDownload = nil; retryInstallation = nil; blockedRestartReason = nil
        userInitiatedSession = false
        clearResponse()
        expectedBytes = 0
        receivedBytes = 0
        targetVersion = ""; targetBuild = ""
        panel?.dismiss()
        panel = nil
    }

    func showUpdateInFocus() { panel?.focus() }

    private var presentation: UpdatePanel {
        if let panel { return panel }
        let created = UpdatePanel(presentationWindow: { [weak self] in self?.presentationWindow() })
        panel = created
        return created
    }

    private func clearResponse() {
        screen &+= 1
        response = nil
    }

    private func prompt(title: String, detail: String? = nil, progress: UpdatePanelProgress = .hidden,
                        primary: String? = nil, secondary: String? = nil, reply: @escaping (Bool) -> Void) {
        clearResponse()
        response = reply
        let token = screen
        presentation.show(title: title, detail: detail, progress: progress,
            primaryTitle: primary,
            primaryAction: primary == nil ? nil : { [weak self] in self?.respond(true, to: token) },
            secondaryTitle: secondary,
            secondaryAction: secondary == nil ? nil : { [weak self] in self?.respond(false, to: token) },
            onClose: { [weak self] in self?.respond(false, to: token) })
    }

    private func respond(_ accepted: Bool, to token: UInt64) {
        guard screen == token, let reply = response else { return }
        clearResponse()
        phase = .idle
        panel?.dismiss()
        reply(accepted)
    }
}
