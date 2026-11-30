import Foundation
import Darwin

/// A one-use loopback file handoff after explicit consent. Sparkle still verifies
/// the original feed and archive signatures; no server or installer runs while ready.
final class UpdateArchiveRelay: @unchecked Sendable {
    let archiveURL: URL
    let feedURL: URL?
    private let queue = DispatchQueue(label: "cc.anjing.macos-x.update-handoff", qos: .utility)
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var stopped = false, active: Int32 = -1
    private let files: [String: URL]
    init(_ package: VerifiedUpdatePackage) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.ENOTSOCK) }
        var valid = false
        defer { if !valid { Darwin.close(fd) } }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1"); address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(fd, 4) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let token = UUID().uuidString, base = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/\(token)"
        archiveURL = URL(string: base + "/update.zip")!
        feedURL = package.feed == nil ? nil : URL(string: base + "/appcast.xml")!
        var files = ["/\(token)/update.zip": package.file]
        if let feed = package.feed { files["/\(token)/appcast.xml"] = feed }
        self.files = files
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        self.source = source
        source.setEventHandler { [weak self] in self?.acceptConnection(fd) }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume(); valid = true
    }
    deinit { stop() }
    func stop() {
        lock.lock(); guard !stopped else { lock.unlock(); return }
        stopped = true; if active >= 0 { shutdown(active, SHUT_RDWR) }
        let source = source; self.source = nil; lock.unlock(); source?.cancel()
    }
    private func acceptConnection(_ fd: Int32) {
        lock.lock(); let stopped = stopped; lock.unlock(); guard !stopped else { return }
        var peer = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let client = withUnsafeMutablePointer(to: &peer) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &size) } }
        guard client >= 0 else { return }
        lock.lock(); guard !self.stopped else { lock.unlock(); Darwin.close(client); return }; active = client; lock.unlock()
        defer { lock.lock(); active = -1; lock.unlock(); Darwin.close(client) }
        guard peer.sin_addr.s_addr == inet_addr("127.0.0.1") else { return }
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        var yes: Int32 = 1, timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var request = Data(), buffer = [UInt8](repeating: 0, count: 2048)
        while request.range(of: Data("\r\n\r\n".utf8)) == nil {
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0, request.count + count <= 8192 else { return }
            request.append(contentsOf: buffer.prefix(count))
        }
        guard let text = String(data: request, encoding: .utf8), let first = text.components(separatedBy: "\r\n").first else { return }
        let parts = first.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET" || parts[0] == "HEAD", let file = files[String(parts[1])],
              let handle = try? FileHandle(forReadingFrom: file), let end = try? handle.seekToEnd() else {
            _ = write(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), to: client); return
        }
        defer { try? handle.close() }
        var offset: UInt64 = 0, partial = false
        if let range = text.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("range:") }) {
            let value = range.dropFirst(6).trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("bytes="), value.hasSuffix("-"), let parsed = UInt64(value.dropFirst(6).dropLast()), parsed < end else {
                _ = write(Data("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), to: client); return
            }
            offset = parsed; partial = true
        }
        try? handle.seek(toOffset: offset)
        let mime = file.pathExtension == "xml" ? "application/rss+xml" : "application/octet-stream"
        var headers = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\nContent-Type: \(mime)\r\nContent-Length: \(end-offset)\r\nConnection: close\r\n"
        if partial { headers += "Content-Range: bytes \(offset)-\(end-1)/\(end)\r\n" }
        guard write(Data((headers + "\r\n").utf8), to: client), parts[0] != "HEAD" else { return }
        while let data = try? handle.read(upToCount: 64 * 1024), !data.isEmpty {
            guard write(data, to: client) else { return }
        }
    }
    private func write(_ data: Data, to client: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return true }
            var offset = 0
            while offset < bytes.count {
                let count = send(client, base.advanced(by: offset), bytes.count-offset, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }; offset += count
            }
            return true
        }
    }
}
