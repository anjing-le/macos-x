import MacOSXCore
import AppKit
import OSLog
import Sparkle

/// Sparkle verifies discovery and installs only after explicit cache handoff.
/// An unconfigured development executable never starts network update checks.
@MainActor
final class UpdateController: NSObject, SPUUpdaterDelegate {
    private let logger = Logger(subsystem: "cc.anjing.macos-x", category: "updates")
    private var updater: SPUUpdater?
    private var archiveCache: VerifiedUpdateArchiveCache?
    private var package: VerifiedUpdatePackage?
    private var relay: UpdateArchiveRelay?
    private var installIntent: VerifiedUpdateArchive?
    private var pendingHandoff = false, handoffStarted = false, ownsCachePresentation = false, quitting = false
    private var handoffGeneration = UUID()
    private var availabilityObservation: NSKeyValueObservation?
    private let configuration: [String: Any]
    private let driver: UpdateUserDriver
    private let defaults: UserDefaults
    private static let receiptKey = "updates.pendingExplicitInstall.v1"
    private let quitGracePeriod: TimeInterval
    private(set) var status: UpdateStatus = .idle
    var onStatusChanged: ((UpdateStatus) -> Void)?
    private var quitCompletion: ((Bool) -> Void)?
    private var quitTimeout: DispatchWorkItem?
    var restartBlockReason: () -> String? {
        get { driver.restartBlockReason }
        set { driver.restartBlockReason = newValue }
    }
    var installationApproved: Bool { driver.installationApproved }
    func showBlockedRestart(_ reason: String) { driver.showBlockedRestart(reason) }

    init(configuration: [String: Any] = Bundle.main.infoDictionary ?? [:], driver: UpdateUserDriver? = nil, defaults: UserDefaults = .standard, quitGracePeriod: TimeInterval = 30, archiveCache: VerifiedUpdateArchiveCache? = nil) {
        self.configuration = configuration; self.defaults = defaults; self.archiveCache = archiveCache
        self.driver = driver ?? UpdateUserDriver(); self.quitGracePeriod = max(0.01, min(30, quitGracePeriod))
        super.init()
        self.driver.onInstallAuthorized = { [weak self] receipt in
            guard let self, let data = try? JSONEncoder().encode(receipt) else { return }
            self.defaults.set(data, forKey: Self.receiptKey)
        }
        self.driver.onStatusChanged = { [weak self] status in
            guard let self else { return }; self.status = status; self.onStatusChanged?(status)
        }
        self.driver.onArchiveDiscovered = { [weak self] item, manual in self?.discoverArchive(item, manual: manual) }
        self.driver.permitsInstaller = { [weak self] item in
            guard let self else { return false }
            return self.handoffStarted && self.installIntent?.matches(item) == true
        }
    }

    var presentationWindow: () -> NSWindow? {
        get { driver.presentationWindow }
        set { driver.presentationWindow = newValue }
    }

    var canCheckForUpdates: Bool {
        if status.readyVersion != nil { return true }
        return !quitting && archiveCache?.isPreparing != true && !pendingHandoff && !handoffStarted && (updater?.canCheckForUpdates ?? false)
    }

    func start() {
        guard updater == nil else { return }
        let info = configuration
        guard info["MacOSXUpdatesEnabled"] as? Bool == true else {
            logger.info("Updates are disabled in this build.")
            return
        }
        guard let key = info["SUPublicEDKey"] as? String,
              let decodedKey = Data(base64Encoded: key), decodedKey.count == 32,
              let feed = info["SUFeedURL"] as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil,
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
              info["SURequireSignedFeed"] as? Bool == true,
              info["SUSignedFeedFailureExpirationInterval"] as? Int == 0,
              info["SUAllowsAutomaticUpdates"] as? Bool == false else {
            logger.error("Invalid update configuration; updater will remain disabled.")
            return
        }
        if let data = defaults.data(forKey: Self.receiptKey), data.count <= 1024,
           let receipt = try? JSONDecoder().decode(UpdateInstallReceipt.self, from: data) {
            if receipt.isSatisfied(by: info["CFBundleVersion"] as? String ?? "") {
                defaults.removeObject(forKey: Self.receiptKey)
            } else {
                status = .retry(receipt.version); onStatusChanged?(status)
            }
        }
        if archiveCache == nil { archiveCache = VerifiedUpdateArchiveCache(feedURL: url, key: decodedKey) }
        archiveCache?.onProgress = { [weak self] written, total in self?.driver.showCacheProgress(written: written, total: total) }
        archiveCache?.onReady = { [weak self] package in
            guard let self, !self.quitting else { return }
            self.package = package
            guard !self.driver.cancellingLegacyInstaller else { return }
            if self.installIntent == package.archive { self.beginCachedInstall(package) }
            else { self.presentCached(package) }
        }
        archiveCache?.onError = { [weak self] error in
            guard let self, !self.quitting else { return }
            self.installIntent = nil; self.pendingHandoff = false
            self.driver.showUpdaterError(error, acknowledgement: {})
        }
        let created = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                                 userDriver: driver, delegate: self)
        do {
            try created.start()
            updater = created
            availabilityObservation = created.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.startHandoffIfPossible() }
            }
            // Only at startup: reuse Sparkle's single session and scheduler.
            // Its stored preferences remain authoritative; never override them on launch.
            if created.automaticallyChecksForUpdates,
               created.lastUpdateCheckDate.map({ Date().timeIntervalSince($0) >= max(3600, created.updateCheckInterval) }) ?? true {
                created.checkForUpdatesInBackground()
            }
        } catch {
            logger.error("Unable to start the updater: \(error.localizedDescription)")
        }
    }

    // Sparkle gives this delegate priority over its deprecated persisted feed
    // override. Keep architecture routing tied to the signed package, without
    // rewriting the user's auto-check/download preferences or standard defaults.
    func feedURLString(for updater: SPUUpdater) -> String? {
        if handoffStarted, let local = relay?.feedURL { return local.absoluteString }
        return configuration["SUFeedURL"] as? String
    }
    private func discoverArchive(_ item: SUAppcastItem, manual: Bool) {
        guard !quitting, let archiveCache else { return }
        // An earlier scheduled check may finish while the user is beginning handoff.
        if pendingHandoff, installIntent?.matches(item) == true { return }
        relay?.stop(); relay = nil; installIntent = nil; pendingHandoff = false; handoffStarted = false
        handoffGeneration = UUID(); ownsCachePresentation = true
        do {
            let archive = try VerifiedUpdateArchive(item)
            driver.showDownloadInitiated { [weak self] in
                self?.archiveCache?.cancel(); self?.ownsCachePresentation = false; self?.driver.finishUpdateCycle()
            }
            archiveCache.prepare(archive)
        } catch { driver.showUpdaterError(error, acknowledgement: {}) }
    }
    private func presentCached(_ package: VerifiedUpdatePackage) {
        guard !quitting else { return }
        ownsCachePresentation = true
        driver.showCachedReady(package.archive) { [weak self] in self?.beginCachedInstall(package) }
    }
    private func beginCachedInstall(_ package: VerifiedUpdatePackage) {
        guard !quitting, let archiveCache else { return }
        handoffGeneration = UUID(); let generation = handoffGeneration
        installIntent = package.archive; pendingHandoff = true; ownsCachePresentation = true
        archiveCache.validate(package) { [weak self] valid in
            guard let self, !self.quitting, self.handoffGeneration == generation else { return }
            guard valid else {
                self.archiveCache?.invalidateReady(); self.archiveCache?.prepare(package.archive); return
            }
            do {
                self.relay?.stop(); self.relay = try UpdateArchiveRelay(package)
                self.startHandoffIfPossible()
            } catch {
                self.installIntent = nil; self.pendingHandoff = false
                self.driver.showUpdaterError(error) { [weak self] in self?.presentCached(package) }
            }
        }
    }
    private func startHandoffIfPossible() {
        guard !quitting, pendingHandoff, relay != nil, let updater, updater.canCheckForUpdates else { return }
        pendingHandoff = false; handoffStarted = true
        updater.checkForUpdates()
    }
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        guard handoffStarted, installIntent?.matches(item) == true, let relay else { return }
        request.url = relay.archiveURL; request.cachePolicy = .reloadIgnoringLocalCacheData
    }
    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        relay?.stop(); relay = nil
    }

    func prepareForApplicationQuit(_ completion: @escaping (Bool) -> Void) {
        quitting = true; handoffGeneration = UUID(); pendingHandoff = false
        archiveCache?.cancel(); relay?.stop(); relay = nil
        // No installer is launched before consent. Only an inherited legacy
        // prepared installer needs the old cancel-and-drain handshake.
        guard !installationApproved, driver.cancellingLegacyInstaller else { driver.cancelForApplicationQuit(); completion(true); return }
        guard quitCompletion == nil else { completion(false); return }
        quitCompletion = completion
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, let completion = self.quitCompletion else { return }
            self.quitCompletion = nil; self.quitting = false; self.driver.cancelApplicationQuit()
            completion(false); self.driver.showQuitPreparationFailure()
        }
        quitTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + quitGracePeriod, execute: timeout)
        driver.cancelForApplicationQuit()
    }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        let cancelledLegacy = driver.cancellingLegacyInstaller
        driver.cancellingLegacyInstaller = false
        if let completion = quitCompletion {
            quitCompletion = nil; quitTimeout?.cancel(); quitTimeout = nil
            driver.finishUpdateCycle(); DispatchQueue.main.async { completion(true) }; return
        }
        if quitting { driver.finishUpdateCycle(); return }
        if pendingHandoff {
            RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { [weak self] in MainActor.assumeIsolated { self?.startHandoffIfPossible() } }
            return
        }
        if handoffStarted {
            handoffStarted = false; installIntent = nil; relay?.stop(); relay = nil
            driver.finishUpdateCycle()
            if error != nil, let package, let archiveCache {
                archiveCache.discardFeed()
                archiveCache.validate(package) { [weak self] valid in
                    guard let self, !self.quitting else { return }
                    if valid { self.presentCached(VerifiedUpdatePackage(archive: package.archive, file: package.file, feed: nil)) }
                    else { self.package = nil; self.archiveCache?.invalidateReady() }
                }
            }
        } else if cancelledLegacy, let package { presentCached(package) }
        else if !ownsCachePresentation { driver.finishUpdateCycle() }
    }

    func activateUpdate(allowRestart: Bool) {
        guard !quitting, canCheckForUpdates else { return }
        if status.readyVersion != nil {
            if allowRestart { driver.restartIfReady() } else { driver.offerPreparedUpdate() }
        }
        else { ownsCachePresentation = false; updater?.checkForUpdates() }
    }
}
