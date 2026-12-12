import Foundation
import CryptoKit
import Sparkle

struct VerifiedUpdateArchive: Equatable, Sendable {
    static let maximumBytes: Int64 = 256 * 1024 * 1024
    let url: URL
    let bytes: Int64
    let signature: Data
    let build: String
    let version: String
    init(_ item: SUAppcastItem) throws {
        guard let url = item.fileURL, item.contentLength > 0,
              item.contentLength <= UInt64(Self.maximumBytes),
              let enclosure = item.propertiesDictionary["enclosure"] as? [String: Any],
              let encoded = enclosure["sparkle:edSignature"] as? String,
              let signature = Data(base64Encoded: encoded), signature.count == 64 else { throw ArchiveCacheError.invalid }
        self.url = url; self.bytes = Int64(item.contentLength); self.signature = signature
        build = String(item.versionString.prefix(80)); version = String(item.displayVersionString.prefix(40))
    }
    func matches(_ item: SUAppcastItem) -> Bool {
        guard let other = try? Self(item) else { return false }
        return url == other.url && bytes == other.bytes && signature == other.signature && build == other.build
    }
}
enum ArchiveCacheError: Error { case invalid, signature, oversized, cancelled }
struct VerifiedUpdatePackage: Sendable {
    let archive: VerifiedUpdateArchive
    let file: URL
    let feed: URL?
}

/// Download only. No Sparkle installer exists until a separate user action.
@MainActor final class VerifiedUpdateArchiveCache {
    var onProgress: ((Int64, Int64) -> Void)?
    var onReady: ((VerifiedUpdatePackage) -> Void)?
    var onError: ((Error) -> Void)?
    private(set) var ready: VerifiedUpdatePackage?
    private(set) var isPreparing = false
    private let directory: URL, feedURL: URL, key: Data
    private let acceptsURL: (URL) -> Bool
    private let io = DispatchQueue(label: "cc.anjing.macos-x.update-cache", qos: .utility)
    private var generation = UUID()
    private var job: BoundedUpdateDownload?
    init(directory: URL? = nil, feedURL: URL, key: Data,
         acceptsURL: @escaping (URL) -> Bool = { $0.scheme == "https" && $0.host != nil && $0.user == nil && $0.password == nil }) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cc.anjing.macos-x/VerifiedUpdates", isDirectory: true)
        self.feedURL = feedURL; self.key = key; self.acceptsURL = acceptsURL
    }
    func invalidateReady() { ready = nil }
    func discardFeed() {
        guard let package = ready else { return }
        ready = VerifiedUpdatePackage(archive: package.archive, file: package.file, feed: nil)
        if let feed = package.feed { io.async { try? FileManager.default.removeItem(at: feed) } }
    }
    func cancel() { generation = UUID(); job?.cancel(); job = nil; isPreparing = false }
    func prepare(_ archive: VerifiedUpdateArchive) {
        if let ready, ready.archive == archive { onReady?(ready); return }
        cancel(); ready = nil; isPreparing = true
        let token = generation, directory = directory, key = key
        guard acceptsURL(archive.url), acceptsURL(feedURL), key.count == 32 else { fail(ArchiveCacheError.invalid, token); return }
        let name = SHA256.hash(data: archive.signature + key + Data(archive.url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let destination = directory.appendingPathComponent(name + ".zip")
        io.async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let values = try directory.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw ArchiveCacheError.invalid }
                if FileManager.default.fileExists(atPath: destination.path), (try? Self.verify(destination, archive, key)) != nil {
                    DispatchQueue.main.async { self?.fetchFeed(archive, file: destination, name: name, token: token) }; return
                }
                DispatchQueue.main.async { self?.download(archive, destination: destination, name: name, token: token) }
            } catch { DispatchQueue.main.async { self?.fail(error, token) } }
        }
    }
    private nonisolated static func verify(_ file: URL, _ archive: VerifiedUpdateArchive, _ key: Data) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
        guard size == archive.bytes else { throw ArchiveCacheError.invalid }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard try Curve25519.Signing.PublicKey(rawRepresentation: key).isValidSignature(archive.signature, for: data) else { throw ArchiveCacheError.signature }
    }
    private func download(_ archive: VerifiedUpdateArchive, destination: URL, name: String, token: UUID) {
        guard generation == token else { return }
        let key = key
        let job = BoundedUpdateDownload(url: archive.url, destination: destination, limit: archive.bytes,
            validate: { try Self.verify($0, archive, key) }, progress: { [weak self] count in
                DispatchQueue.main.async { guard let self, self.generation == token else { return }; self.onProgress?(count, archive.bytes) }
            }, completion: { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    switch result {
                    case .success(let file): self.fetchFeed(archive, file: file, name: name, token: token)
                    case .failure(let error): self.fail(error, token)
                    }
                }
            })
        self.job = job; job.start()
    }
    private func fetchFeed(_ archive: VerifiedUpdateArchive, file: URL, name: String, token: UUID) {
        guard generation == token else { return }
        let destination = directory.appendingPathComponent(name + ".xml")
        // This is opaque candidate XML, not trusted metadata. Sparkle verifies its
        // original signed bytes again when the user starts installation.
        let job = BoundedUpdateDownload(url: feedURL, destination: destination, limit: 512 * 1024,
            validate: { url in
                let data = try Data(contentsOf: url)
                guard data.range(of: Data(archive.signature.base64EncodedString().utf8)) != nil else { throw ArchiveCacheError.invalid }
            }, progress: { _ in }, completion: { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.job = nil; self.isPreparing = false
                    let feed = try? result.get()
                    let package = VerifiedUpdatePackage(archive: archive, file: file, feed: feed)
                    self.ready = package; self.onReady?(package)
                    self.clean(except: [file, feed].compactMap { $0 })
                }
            })
        self.job = job; job.start()
    }
    func validate(_ package: VerifiedUpdatePackage, completion: @escaping (Bool) -> Void) {
        let key = key
        io.async {
            let valid = (try? Self.verify(package.file, package.archive, key)) != nil
            DispatchQueue.main.async { completion(valid) }
        }
    }
    private func fail(_ error: Error, _ token: UUID) {
        guard generation == token else { return }; isPreparing = false; job = nil; onError?(error)
    }
    private func clean(except kept: [URL]) {
        let directory = directory, keptNames = Set(kept.map(\.lastPathComponent))
        io.async {
            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return }
            for file in files where !keptNames.contains(file.lastPathComponent) {
                guard file.lastPathComponent.range(of: "^[a-f0-9]{64}\\.(zip|xml)$|^[A-Fa-f0-9-]{36}\\.partial$", options: .regularExpression) != nil,
                      let value = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]), value.isRegularFile == true, value.isSymbolicLink != true else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

/// Only whole percentages are presented. Filter on the serial delegate queue
/// before scheduling any main-thread work, including during silent downloads.
struct ArchiveProgressGate {
    private var last = -1
    mutating func advance(_ bytes: Int64, total: Int64) -> Bool {
        guard total > 0, total <= VerifiedUpdateArchive.maximumBytes, (0...total).contains(bytes) else { return false }
        let percent = Int(bytes * 100 / total)
        guard percent > last else { return false }
        last = percent
        return true
    }
}

/// One bounded download on a utility delegate queue; no credentials or cookies.
private final class BoundedUpdateDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let url: URL, destination: URL, limit: Int64
    private let validate: @Sendable (URL) throws -> Void
    private var progressGate = ArchiveProgressGate()
    private let progress: @Sendable (Int64) -> Void
    private let completion: @Sendable (Result<URL, Error>) -> Void
    private let lock = NSLock()
    private var session: URLSession?, task: URLSessionDownloadTask?, finished = false
    init(url: URL, destination: URL, limit: Int64, validate: @escaping @Sendable (URL) throws -> Void,
         progress: @escaping @Sendable (Int64) -> Void, completion: @escaping @Sendable (Result<URL, Error>) -> Void) {
        self.url = url; self.destination = destination; self.limit = limit
        self.validate = validate; self.progress = progress; self.completion = completion
    }
    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45; config.timeoutIntervalForResource = 900
        config.urlCredentialStorage = nil; config.httpCookieStorage = nil
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1; queue.qualityOfService = .utility
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        lock.lock(); self.session = session; let task = session.downloadTask(with: url); self.task = task; lock.unlock()
        task.resume()
    }
    func cancel() {
        lock.lock(); let session = session; finished = true; lock.unlock(); session?.invalidateAndCancel()
    }
    private func finish(_ result: Result<URL, Error>) {
        lock.lock(); let send = !finished; finished = true; lock.unlock()
        if send { completion(result) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let secure = request.url?.scheme == "https"
        let privateTest = url.scheme == "http" && url.host == "127.0.0.1" && request.url?.scheme == "http" && request.url?.host == "127.0.0.1"
        let noCredentials = request.url?.user == nil && request.url?.password == nil
        completionHandler((secure || privateTest) && noCredentials ? request : nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit { downloadTask.cancel(); finish(.failure(ArchiveCacheError.oversized)) }
        else if progressGate.advance(totalBytesWritten, total: limit) { progress(totalBytesWritten) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".partial")
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 else { throw ArchiveCacheError.invalid }
            let bytes = (try FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? Int64.max
            guard bytes <= limit else { throw ArchiveCacheError.oversized }
            try FileManager.default.moveItem(at: location, to: temporary)
            try validate(temporary)
            lock.lock(); let cancelled = finished; lock.unlock()
            guard !cancelled else { throw ArchiveCacheError.cancelled }
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: temporary, to: destination)
            finish(.success(destination))
        } catch { try? FileManager.default.removeItem(at: temporary); finish(.failure(error)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        session.finishTasksAndInvalidate()
        lock.lock(); self.session = nil; self.task = nil; lock.unlock()
    }
}
