import AppKit
import MacOSXCore

// Drives the production user driver; replaces only Sparkle events and the UI surface.
// No network, windows, updater startup, preferences or installation.
protocol SPUUserDriver {}
protocol SPUUpdaterDelegate {}
enum SPUUpdateCheck { case fixture }
final class SPUUpdater {
    static var latest: SPUUpdater?
    var canCheckForUpdates = true, sessionInProgress = true, automaticallyChecksForUpdates = false
    var lastUpdateCheckDate: Date? = nil
    var updateCheckInterval: TimeInterval = 3600
    init(hostBundle: Bundle, applicationBundle: Bundle, userDriver: UpdateUserDriver, delegate: UpdateController) { Self.latest = self }
    func start() throws {}
    func checkForUpdatesInBackground() {}
    func checkForUpdates() {}
}
final class SPUUpdatePermissionRequest {}
final class SUUpdatePermissionResponse {
    init(automaticUpdateChecks: Bool, automaticUpdateDownloading: NSNumber, sendSystemProfile: Bool) {}
}
enum SPUUserUpdateChoice: Equatable { case install, skip, dismiss }
struct SPUUserUpdateState {
    enum Stage { case notDownloaded, installing }
    let userInitiated: Bool
    var stage: Stage = .notDownloaded
}
final class SUAppcastItem {
    let displayVersionString = "0.0.30"
    let versionString = "30"
    let isInformationOnlyUpdate = false
    let isCriticalUpdate = false
    let infoURL: URL? = nil
}
final class SPUDownloadData {}
let SPUNoUpdateFoundReasonKey = "reason"
enum SPUNoUpdateFoundReason: Int32 {
    case onLatestVersion, onNewerThanLatestVersion, systemIsTooOld, systemIsTooNew, hardwareDoesNotSupportARM64
}
enum UpdatePanelProgress { case hidden, indeterminate, fraction(Double) }
@MainActor final class UpdatePanel {
    init(presentationWindow: @escaping () -> NSWindow? = { nil }) {}
    static var shows = 0
    static var primary: (() -> Void)?
    static var secondary: (() -> Void)?
    func show(title: String, detail: String? = nil, progress: UpdatePanelProgress = .hidden,
              primaryTitle: String? = nil, primaryAction: (() -> Void)? = nil,
              secondaryTitle: String? = nil, secondaryAction: (() -> Void)? = nil, onClose: (() -> Void)? = nil) {
        Self.shows += 1; Self.primary = primaryAction; Self.secondary = secondaryAction
    }
    func setProgress(_ value: UpdatePanelProgress, detail: String? = nil) {}
    func dismiss() {}
    func focus() {}
}
@main @MainActor struct UpdatePresentationRegression {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let driver = UpdateUserDriver()
        driver.canPrepareInBackground = { true }
        var states = [UpdateStatus](), replies = [SPUUserUpdateChoice](), acknowledgements = 0
        driver.onStatusChanged = { states.append($0) }
        driver.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { replies.append($0) }
        check(driver.status == .preparing && replies == [.install], "scheduled discovery starts preparation, never declares readiness")
        var cancelled = 0
        driver.showDownloadInitiated { cancelled += 1 }
        driver.showDownloadDidReceiveExpectedContentLength(100)
        driver.showDownloadDidReceiveData(ofLength: 100)
        check(UpdatePanel.shows == 0 && driver.status.readyVersion == nil, "full download is still not readiness and remains silent")
        driver.showDownloadDidStartExtractingUpdate(); driver.showExtractionReceivedProgress(1)
        check(UpdatePanel.shows == 0 && driver.status.readyVersion == nil, "extraction stays silent and invalidates download cancellation")
        var installReplies = [SPUUserUpdateChoice]()
        driver.showReady { installReplies.append($0) }
        check(driver.status == .ready("0.0.30") && !driver.installationApproved && installReplies.isEmpty && UpdatePanel.shows == 0, "only Sparkle preparation completion reveals ready action; no consent inferred")
        driver.restartBlockReason = { "fixture recording still active" }
        driver.restartIfReady()
        check(!driver.installationApproved && installReplies.isEmpty && UpdatePanel.shows == 1, "active work blocks restart without cancelling that work")
        let staleRetry = UpdatePanel.primary!
        UpdatePanel.secondary?()
        check(driver.status.readyVersion != nil, "later preserves the prepared update")
        driver.restartBlockReason = { nil }
        driver.restartIfReady(); driver.restartIfReady(); staleRetry()
        check(driver.installationApproved && installReplies == [.install], "one explicit ready click authorizes installation exactly once; stale actions cannot repeat")
        var retries = 0
        driver.showInstallingUpdate(withApplicationTerminated: false) { retries += 1 }
        driver.showBlockedRestart("fixture started while installer was requesting termination")
        driver.restartIfReady(); driver.restartIfReady()
        check(retries == 1, "late-starting work can refuse termination and retry through the existing installer")
        driver.showUpdateInstalledAndRelaunched(true) { acknowledgements += 1 }
        check(acknowledgements == 1 && driver.status == .idle, "completion acknowledged silently without touching replaced bundle")
        driver.finishUpdateCycle()
        driver.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { _ in }
        driver.showReady { _ in }; driver.restartIfReady()
        driver.showBlockedRestart("late task before installer callback")
        driver.showInstallingUpdate(withApplicationTerminated: false) { retries += 1 }
        check(driver.status.readyVersion != nil, "late installer callback preserves a busy refusal instead of overwriting it with an unguarded retry")
        driver.restartIfReady()
        check(retries == 2, "late installer callback supplies a guarded one-shot retry once work finishes")
        driver.finishUpdateCycle()

        let quiet = UpdateUserDriver(); quiet.canPrepareInBackground = { true }
        quiet.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { _ in }
        quiet.showDownloadInitiated { cancelled += 1 }
        quiet.showDownloadDidStartExtractingUpdate()
        quiet.cancelForApplicationQuit()
        check(cancelled == 0, "quit during extraction never invokes obsolete download cancellation")
        var quitChoices = [SPUUserUpdateChoice]()
        quiet.showReady { quitChoices.append($0) }
        check(quitChoices == [.skip] && quiet.status.readyVersion == nil, "ordinary quit cancels unapproved preparation, never dismisses into install-on-quit")
        quiet.finishUpdateCycle()
        quiet.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { _ in }
        quiet.showDownloadInitiated { cancelled += 1 }
        quiet.cancelForApplicationQuit(); quiet.cancelForApplicationQuit()
        check(cancelled == 1, "quit during download consumes its cancellation once")
        quiet.finishUpdateCycle()
        quiet.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { _ in }
        quiet.showReady { quitChoices.append($0) }
        quiet.cancelForApplicationQuit()
        check(quitChoices == [.skip, .skip], "ordinary quit while ready cancels the prepared installation")
        quiet.finishUpdateCycle()
        let shows = UpdatePanel.shows
        quiet.showUpdaterError(NSError(domain: NSURLErrorDomain, code: -1009)) { acknowledgements += 1 }
        check(UpdatePanel.shows == shows && quiet.status.readyVersion == nil, "background errors clear readiness without UI")
        quiet.canPrepareInBackground = { false }
        var resumedChoices = [SPUUserUpdateChoice]()
        quiet.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false, stage: .installing)) { resumedChoices.append($0) }
        check(quiet.status.readyVersion != nil && resumedChoices.isEmpty, "a genuine prepared installer is held even if app permissions changed")
        quiet.cancelForApplicationQuit()
        check(resumedChoices == [.skip], "ordinary quit cannot dismiss a resumed installer into install-on-quit")
        quiet.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false, stage: .installing)) { resumedChoices.append($0) }
        check(resumedChoices == [.skip, .skip], "resumed preparation arriving during quit is also cancelled")
        quiet.finishUpdateCycle()
        var permissionChoice: SPUUserUpdateChoice?
        quiet.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { permissionChoice = $0 }
        check(permissionChoice == .dismiss && UpdatePanel.shows == shows, "non-writable installation cannot request administrator interaction in background")
        var manualCancelled = 0
        quiet.showUserInitiatedUpdateCheck { manualCancelled += 1 }
        let staleCancel = UpdatePanel.secondary!
        quiet.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: true)) { replies.append($0) }
        quiet.showDownloadInitiated { manualCancelled += 1 }
        quiet.showDownloadDidStartExtractingUpdate(); staleCancel()
        check(manualCancelled == 0, "manual progress keeps callback generations and cannot cancel extracted update")
        quiet.showReady { installReplies.append($0) }
        check(quiet.status.readyVersion != nil && !quiet.installationApproved, "manual check also stops at ready instead of restarting on its own")
        quiet.finishUpdateCycle()
        let configuration: [String: Any] = ["MacOSXUpdatesEnabled": true, "SUPublicEDKey": Data(repeating: 0, count: 32).base64EncodedString(), "SUFeedURL": "https://fixture.invalid/appcast.xml", "SUVerifyUpdateBeforeExtraction": true, "SURequireSignedFeed": true, "SUSignedFeedFailureExpirationInterval": 0, "SUAllowsAutomaticUpdates": false]
        let lifecycle = UpdateUserDriver(); lifecycle.canPrepareInBackground = { true }
        let domain = "cc.anjing.update.controller.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let controller = UpdateController(configuration: configuration, driver: lifecycle, defaults: defaults, quitGracePeriod: 0.02)
        controller.start(); let updater = SPUUpdater.latest!
        lifecycle.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { _ in }
        var cancelChoices = [SPUUserUpdateChoice](), quitResults = [Bool]()
        lifecycle.showReady { cancelChoices.append($0) }
        controller.prepareForApplicationQuit { quitResults.append($0) }
        check(cancelChoices == [.skip] && quitResults.isEmpty, "controller waits for Sparkle cycle completion before normal quit")
        controller.updater(updater, didFinishUpdateCycleFor: .fixture, error: nil)
        check(quitResults.isEmpty, "cycle completion does not reply while still inside Sparkle's callback")
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        check(quitResults == [true], "cancel cleanup permits normal quit on next run-loop turn")
        lifecycle.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { _ in }
        lifecycle.showDownloadDidStartExtractingUpdate()
        controller.prepareForApplicationQuit { quitResults.append($0) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        check(quitResults == [true, false], "hung preparation cancels the quit request instead of allowing an unapproved install")
        controller.updater(updater, didFinishUpdateCycleFor: .fixture, error: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        check(quitResults == [true, false], "late abort callback cannot revive a timed-out quit")
        let sequence = DeferredTermination()
        var cleanupCount = 0, exitReplies = [Bool]()
        sequence.request(prepare: { $0(true); $0(false) }, cleanup: { cleanupCount += 1; $0(); $0() }, reply: { exitReplies.append($0) })
        sequence.request(prepare: { _ in fatalError("duplicate quit") }, cleanup: { _ in }, reply: { _ in })
        check(exitReplies.isEmpty && cleanupCount == 0, "termination delegate returns before synchronous cleanup is allowed to reply")
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        check(cleanupCount == 1 && exitReplies == [true], "duplicate requests and callbacks cannot repeat cleanup or reply")
        let refused = DeferredTermination()
        refused.request(prepare: { $0(false) }, cleanup: { _ in fatalError("refused quit stopped modules") }, reply: { exitReplies.append($0) })
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        check(exitReplies == [true, false] && !refused.isPending, "refusing update cleanup preserves current modules and permits a later quit retry")
        let receiptKey = "updates.pendingExplicitInstall.v1"
        lifecycle.showUpdateFound(with: SUAppcastItem(), state: SPUUserUpdateState(userInitiated: false)) { _ in }
        lifecycle.showReady { _ in }
        check(defaults.data(forKey: receiptKey) == nil, "preparation alone cannot persist installation consent")
        lifecycle.restartIfReady()
        let receipt = try! JSONDecoder().decode(UpdateInstallReceipt.self, from: defaults.data(forKey: receiptKey)!)
        check(receipt.build == "30" && receipt.version == "0.0.30", "explicit ready click records the expected build before installation handoff")
        lifecycle.showUpdateInstalledAndRelaunched(true) {}
        check(defaults.data(forKey: receiptKey) != nil, "the replaced old process cannot claim it verified a newly launched version")
        var oldConfiguration = configuration; oldConfiguration["CFBundleVersion"] = "29"
        let older = UpdateController(configuration: oldConfiguration, defaults: defaults)
        older.start()
        check(older.status == .retry("0.0.30") && defaults.data(forKey: receiptKey) != nil, "relaunching the old version offers a check retry, never a false ready restart")
        oldConfiguration["CFBundleVersion"] = "31"
        let newer = UpdateController(configuration: oldConfiguration, defaults: defaults)
        newer.start()
        check(newer.status == .idle && defaults.data(forKey: receiptKey) == nil, "only an actually running expected or newer build clears the recovery marker")
        var menuIntent = UpdateMenuIntent()
        menuIntent.beginTracking(); menuIntent.receive(.ready("1"))
        check(menuIntent.displayStatus == .idle && !menuIntent.canActivate && !menuIntent.allowsRestart, "background readiness cannot rewrite a tracked check into restart consent")
        menuIntent.endTracking()
        check(!menuIntent.allowsRestart, "queued check action keeps its non-restart intent after tracking ends")
        menuIntent.beginTracking()
        check(menuIntent.allowsRestart && menuIntent.canActivate, "reopening the ready menu makes restart intent explicit")
        menuIntent.receive(.ready("2")); menuIntent.endTracking()
        check(!menuIntent.allowsRestart, "a different unseen target also needs fresh consent")
        print("PASS update presentation: \(checks) checks; silent prepare, verified readiness, busy/retry consent, cancel-on-quit in all stages, no stale callbacks and manual fallback; mocked UI/Sparkle")
    }
}
