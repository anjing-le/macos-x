import AppKit
import MacOSXCore

// Drives the production user driver; replaces only Sparkle events and the UI surface.
// No network, windows, updater startup, preferences or installation.
protocol SPUUserDriver {}
protocol SPUUpdaterDelegate {}
enum SPUUpdateCheck { case fixture }
final class SPUUpdater: NSObject {
    static var latest: SPUUpdater?
    @objc dynamic var canCheckForUpdates = true
    var sessionInProgress = true, automaticallyChecksForUpdates = false
    var lastUpdateCheckDate: Date? = nil
    var updateCheckInterval: TimeInterval = 3600
    init(hostBundle: Bundle, applicationBundle: Bundle, userDriver: UpdateUserDriver, delegate: UpdateController) { super.init(); Self.latest = self }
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
struct VerifiedUpdateArchive: Equatable {
    let build = "30", version = "0.0.30"
    init(_ item: SUAppcastItem) throws {}
    func matches(_ item: SUAppcastItem) -> Bool { true }
}
struct VerifiedUpdatePackage { let archive: VerifiedUpdateArchive; let file: URL; let feed: URL? }
@MainActor final class VerifiedUpdateArchiveCache {
    var onProgress: ((Int64, Int64) -> Void)?
    var onReady: ((VerifiedUpdatePackage) -> Void)?
    var onError: ((Error) -> Void)?
    var isPreparing = false
    init(feedURL: URL, key: Data) {}
    func prepare(_ archive: VerifiedUpdateArchive) { isPreparing = true }
    func cancel() { isPreparing = false }
    func validate(_ package: VerifiedUpdatePackage, completion: @escaping (Bool) -> Void) { completion(true) }
    func invalidateReady() {}
    func discardFeed() {}
}
final class UpdateArchiveRelay {
    let archiveURL = URL(string: "http://127.0.0.1:1234/private/update.zip")!
    let feedURL: URL? = URL(string: "http://127.0.0.1:1234/private/feed.xml")!
    init(_ package: VerifiedUpdatePackage) throws {}
    func stop() {}
}
@main @MainActor struct UpdatePresentationRegression {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let item = SUAppcastItem(), archive = try! VerifiedUpdateArchive(SUAppcastItem())
        let driver = UpdateUserDriver()
        var choices = [SPUUserUpdateChoice](), discovered = 0, starts = 0, receipts = 0
        driver.onArchiveDiscovered = { _, _ in discovered += 1 }
        driver.onInstallAuthorized = { _ in receipts += 1 }
        driver.showUpdateFound(with: item, state: SPUUserUpdateState(userInitiated: false)) { choices.append($0) }
        check(choices == [.dismiss] && discovered == 1 && !driver.installationApproved, "discovery dismisses SDK installation; only download-only cache starts")
        driver.showDownloadInitiated {}
        driver.showCacheProgress(written: 100, total: 100)
        check(UpdatePanel.shows == 0 && driver.status.readyVersion == nil, "background full download is silent and not ready before verification")
        driver.showCachedReady(archive) { starts += 1 }
        check(driver.status == .ready("0.0.30") && !driver.hasPreparedInstaller && receipts == 0, "verified cache is ready without any installer or persistent consent")
        driver.restartBlockReason = { "fixture recording" }
        driver.restartIfReady()
        check(starts == 0 && !driver.installationApproved, "active work blocks cached handoff")
        let staleRetry = UpdatePanel.primary!
        UpdatePanel.secondary?()
        driver.restartBlockReason = { nil }; driver.restartIfReady(); driver.restartIfReady(); staleRetry()
        check(starts == 1 && receipts == 1 && driver.installationApproved, "explicit click consumes cached action once and records target")
        driver.permitsInstaller = { _ in true }
        driver.showUpdateFound(with: item, state: SPUUserUpdateState(userInitiated: true)) { choices.append($0) }
        check(choices == [.dismiss, .install], "only authorized matching handoff enters SDK download")
        driver.showDownloadInitiated {}; driver.showDownloadDidStartExtractingUpdate()
        driver.showReady { choices.append($0) }
        check(choices == [.dismiss, .install, .install] && receipts == 1, "SDK preparation continues existing consent without second click")
        var retries = 0
        driver.showBlockedRestart("late operation")
        driver.showInstallingUpdate(withApplicationTerminated: false) { retries += 1 }
        check(driver.status.readyVersion != nil && retries == 0, "late busy state retains guarded retry")
        driver.restartIfReady(); driver.restartIfReady()
        check(retries == 1, "installer termination retry consumed exactly once")
        var acknowledgements = 0
        driver.showUpdateInstalledAndRelaunched(true) { acknowledgements += 1 }
        check(acknowledgements == 1 && driver.status == .idle, "old process silently acknowledges without claiming new process observed")
        driver.finishUpdateCycle()
        let quiet = UpdateUserDriver()
        quiet.showCachedReady(archive) { fatalError("ordinary quit installed cached archive") }
        quiet.cancelForApplicationQuit()
        check(quiet.status == .idle && !quiet.hasPreparedInstaller, "ordinary quit discards only action; no installer exists")
        quiet.finishUpdateCycle()
        var legacyChoices = [SPUUserUpdateChoice](), legacyDiscovered = 0
        quiet.onArchiveDiscovered = { _, _ in legacyDiscovered += 1 }
        quiet.showUpdateFound(with: item, state: SPUUserUpdateState(userInitiated: false, stage: .installing)) { legacyChoices.append($0) }
        check(legacyChoices == [.skip] && legacyDiscovered == 1 && quiet.cancellingLegacyInstaller, "inherited unapproved installer is cancelled before recaching")
        quiet.cancelForApplicationQuit()
        quiet.showUpdateFound(with: item, state: SPUUserUpdateState(userInitiated: false, stage: .installing)) { legacyChoices.append($0) }
        check(legacyChoices == [.skip, .skip], "legacy callback during quit also cancels")
        quiet.finishUpdateCycle()
        let shows = UpdatePanel.shows
        quiet.showUpdaterError(NSError(domain: NSURLErrorDomain, code: -1009)) { acknowledgements += 1 }
        check(UpdatePanel.shows == shows, "background errors do not present UI")
        var cancelled = 0
        quiet.showUserInitiatedUpdateCheck { cancelled += 1 }
        let staleCancel = UpdatePanel.secondary!
        quiet.showUpdateFound(with: item, state: SPUUserUpdateState(userInitiated: true)) { _ in }
        quiet.showDownloadInitiated { cancelled += 1 }
        quiet.showDownloadDidStartExtractingUpdate(); staleCancel()
        check(cancelled == 0, "obsolete checking cancellation cannot cancel later extraction")
        quiet.finishUpdateCycle()
        let configuration: [String: Any] = ["MacOSXUpdatesEnabled": true, "SUPublicEDKey": Data(repeating: 0, count: 32).base64EncodedString(), "SUFeedURL": "https://fixture.invalid/appcast.xml", "SUVerifyUpdateBeforeExtraction": true, "SURequireSignedFeed": true, "SUSignedFeedFailureExpirationInterval": 0, "SUAllowsAutomaticUpdates": false]
        let domain = "cc.anjing.update.controller.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let cache = VerifiedUpdateArchiveCache(feedURL: URL(string: "https://fixture.invalid")!, key: Data())
        let lifecycle = UpdateUserDriver()
        let controller = UpdateController(configuration: configuration, driver: lifecycle, defaults: defaults, archiveCache: cache)
        controller.start()
        lifecycle.showUpdateFound(with: item, state: SPUUserUpdateState(userInitiated: false)) { _ in }
        check(cache.isPreparing && !controller.canCheckForUpdates, "controller owns exactly one background cache preparation")
        let package = VerifiedUpdatePackage(archive: archive, file: URL(fileURLWithPath: "/private-fixture/update.zip"), feed: nil)
        cache.isPreparing = false; cache.onReady?(package)
        check(controller.status.readyVersion != nil, "controller exposes only verified cache completion")
        controller.activateUpdate(allowRestart: false)
        check(!controller.installationApproved, "queued check still requires explicit prepared-update choice")
        UpdatePanel.secondary?()
        controller.activateUpdate(allowRestart: true)
        check(controller.installationApproved, "explicit ready action starts exact cached handoff")
        var authorized = [SPUUserUpdateChoice]()
        lifecycle.showUpdateFound(with: item, state: SPUUserUpdateState(userInitiated: true)) { authorized.append($0) }
        check(authorized == [.install], "production controller authorizes matching item only after explicit handoff")
        let request = NSMutableURLRequest(url: URL(string: "https://fixture.invalid/update.zip")!)
        controller.updater(SPUUpdater.latest!, willDownloadUpdate: item, with: request)
        check(request.url?.host == "127.0.0.1", "production controller routes exact authorized ZIP to private cache relay")
        var quitResults = [Bool]()
        controller.prepareForApplicationQuit { quitResults.append($0) }
        check(quitResults == [true] && !cache.isPreparing, "cache-only quit requires no installer handshake")
        let domain2 = domain + ".receipt", receiptDefaults = UserDefaults(suiteName: domain2)!
        defer { receiptDefaults.removePersistentDomain(forName: domain2) }
        let receiptDriver = UpdateUserDriver()
        let receiptController = UpdateController(configuration: configuration, driver: receiptDriver, defaults: receiptDefaults)
        receiptController.start()
        let receiptKey = "updates.pendingExplicitInstall.v1"
        receiptDriver.showCachedReady(archive) {}
        check(receiptDefaults.data(forKey: receiptKey) == nil, "cache readiness does not persist consent")
        receiptDriver.restartIfReady()
        let receipt = try! JSONDecoder().decode(UpdateInstallReceipt.self, from: receiptDefaults.data(forKey: receiptKey)!)
        check(receipt.build == "30" && receipt.version == "0.0.30", "explicit target recorded before handoff")
        receiptDriver.showUpdateInstalledAndRelaunched(true) {}
        check(receiptDefaults.data(forKey: receiptKey) != nil, "old process cannot erase new-process recovery marker")
        var oldConfiguration = configuration; oldConfiguration["CFBundleVersion"] = "29"
        let older = UpdateController(configuration: oldConfiguration, defaults: receiptDefaults); older.start()
        check(older.status == .retry("0.0.30"), "old-version restart never claims cached readiness")
        oldConfiguration["CFBundleVersion"] = "31"
        let newer = UpdateController(configuration: oldConfiguration, defaults: receiptDefaults); newer.start()
        check(newer.status == .idle && receiptDefaults.data(forKey: receiptKey) == nil, "actual expected or newer running build clears marker")
        let sequence = DeferredTermination()
        var cleanupCount = 0, exitReplies = [Bool]()
        sequence.request(prepare: { $0(true); $0(false) }, cleanup: { cleanupCount += 1; $0(); $0() }, reply: { exitReplies.append($0) })
        sequence.request(prepare: { _ in fatalError("duplicate quit") }, cleanup: { _ in }, reply: { _ in })
        check(exitReplies.isEmpty && cleanupCount == 0, "termination delegate returns before synchronous cleanup is allowed to reply")
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        check(cleanupCount == 1 && exitReplies == [true] && sequence.isApproved, "duplicate requests and callbacks cannot repeat cleanup or reply")
        let refused = DeferredTermination()
        refused.request(prepare: { $0(false) }, cleanup: { _ in fatalError("refused quit stopped modules") }, reply: { exitReplies.append($0) })
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        check(exitReplies == [true, false] && !refused.isPending && !refused.isApproved, "refusing update cleanup preserves current modules and permits a later quit retry")
        var menuIntent = UpdateMenuIntent()
        menuIntent.beginTracking(); menuIntent.receive(.ready("1"))
        check(menuIntent.displayStatus == .idle && !menuIntent.canActivate && !menuIntent.allowsRestart, "background readiness cannot rewrite a tracked check into restart consent")
        menuIntent.endTracking()
        check(!menuIntent.allowsRestart, "queued check action keeps its non-restart intent after tracking ends")
        menuIntent.beginTracking()
        check(menuIntent.allowsRestart && menuIntent.canActivate, "reopening the ready menu makes restart intent explicit")
        menuIntent.receive(.ready("2")); menuIntent.endTracking()
        check(!menuIntent.allowsRestart, "a different unseen target also needs fresh consent")
        print("PASS update presentation: \(checks) checks; download-only discovery, explicit cached handoff, guarded retries, receipts and frozen menu intent; mocked UI/Sparkle")
    }
}
