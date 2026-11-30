import MacOSXCore
import AppKit
import OSLog
import Sparkle

/// Sparkle owns scheduling, verification and installation; our driver owns presentation.
/// An unconfigured development executable never starts network update checks.
@MainActor
final class UpdateController: NSObject, SPUUpdaterDelegate {
    private let logger = Logger(subsystem: "cc.anjing.macos-x", category: "updates")
    private var updater: SPUUpdater?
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

    init(configuration: [String: Any] = Bundle.main.infoDictionary ?? [:], driver: UpdateUserDriver? = nil, defaults: UserDefaults = .standard, quitGracePeriod: TimeInterval = 30) {
        self.configuration = configuration; self.defaults = defaults
        self.driver = driver ?? UpdateUserDriver(); self.quitGracePeriod = max(0.01, min(30, quitGracePeriod))
        super.init()
        self.driver.onInstallAuthorized = { [weak self] receipt in
            guard let self, let data = try? JSONEncoder().encode(receipt) else { return }
            self.defaults.set(data, forKey: Self.receiptKey)
        }
        self.driver.onStatusChanged = { [weak self] status in
            guard let self else { return }; self.status = status; self.onStatusChanged?(status)
        }
    }

    var presentationWindow: () -> NSWindow? {
        get { driver.presentationWindow }
        set { driver.presentationWindow = newValue }
    }

    var canCheckForUpdates: Bool {
        status.readyVersion != nil || (updater?.canCheckForUpdates ?? false)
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
        let created = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                                 userDriver: driver, delegate: self)
        do {
            try created.start()
            updater = created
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
        configuration["SUFeedURL"] as? String
    }

    func prepareForApplicationQuit(_ completion: @escaping (Bool) -> Void) {
        guard !installationApproved, updater?.sessionInProgress == true else { completion(true); return }
        guard quitCompletion == nil else { completion(false); return }
        quitCompletion = completion
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, let completion = self.quitCompletion else { return }
            self.quitCompletion = nil; self.driver.cancelApplicationQuit()
            completion(false); self.driver.showQuitPreparationFailure()
        }
        quitTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + quitGracePeriod, execute: timeout)
        driver.cancelForApplicationQuit()
    }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        driver.finishUpdateCycle()
        quitTimeout?.cancel(); quitTimeout = nil
        let completion = quitCompletion; quitCompletion = nil
        // Finish Sparkle's abort/connection cleanup before allowing the host to exit.
        DispatchQueue.main.async { completion?(true) }
    }

    func activateUpdate(allowRestart: Bool) {
        guard canCheckForUpdates else { return }
        if status.readyVersion != nil {
            if allowRestart { driver.restartIfReady() } else { driver.offerPreparedUpdate() }
        }
        else { updater?.checkForUpdates() }
    }
}
