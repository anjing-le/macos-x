import Darwin
import Foundation

/// Callers own the handle and serialize access. Catalina before 10.15.4
/// lacks the throwing FileHandle APIs. The older methods raise NSException
/// on I/O errors, so use descriptors for that system range.
public enum BoundedFileIO {
    public static func read(_ handle: FileHandle, limit: Int) throws -> Data {
        guard limit >= 0 else { throw POSIXError(.EINVAL) }
        guard limit > 0 else { return Data() }
        if #available(macOS 10.15.4, *) {
            return try handle.read(upToCount: limit) ?? Data()
        }
        return try readChunk(handle.fileDescriptor, limit: limit)
    }

    public static func write(_ data: Data, to handle: FileHandle) throws {
        if #available(macOS 10.15.4, *) {
            try handle.write(contentsOf: data)
        } else {
            try writeAll(data, to: handle.fileDescriptor)
        }
    }

    static func readChunk(_ fd: Int32, limit: Int) throws -> Data {
        var bytes = Data(count: limit)
        let count = try bytes.withUnsafeMutableBytes { buffer -> Int in
            while true {
                let n = Darwin.read(fd, buffer.baseAddress, buffer.count)
                if n >= 0 { return n }
                let code = errno
                if code != EINTR { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            }
        }
        bytes.count = count
        return bytes
    }

    static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if n > 0 { offset += n; continue }
                let code = n == 0 ? EIO : errno
                if code != EINTR { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            }
        }
    }
}
