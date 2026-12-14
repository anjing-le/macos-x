import XCTest
@testable import MacOSXCore

final class BoundedFileIOTests: XCTestCase {
    func testEarlyCatalinaDescriptorPath() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let payload = Data(repeating: 0xA5, count: 131075)
        try BoundedFileIO.writeAll(Data(), to: file.fileDescriptor)
        try BoundedFileIO.writeAll(payload, to: file.fileDescriptor)
        try file.seek(toOffset: 0)
        XCTAssertEqual(try BoundedFileIO.readChunk(file.fileDescriptor, limit: 131072), payload.prefix(131072))
        XCTAssertEqual(try BoundedFileIO.readChunk(file.fileDescriptor, limit: 8192), payload.suffix(3))
        XCTAssertEqual(try BoundedFileIO.readChunk(file.fileDescriptor, limit: 8192), Data())
    }

    func testDescriptorErrorsAndPipe() throws {
        XCTAssertThrowsError(try BoundedFileIO.readChunk(-1, limit: 64))
        XCTAssertThrowsError(try BoundedFileIO.writeAll(Data([1]), to: -1))
        let pipe = Pipe()
        let content = Data("file:///tmp/test.png".utf8)
        try BoundedFileIO.writeAll(content, to: pipe.fileHandleForWriting.fileDescriptor)
        try pipe.fileHandleForWriting.close()
        XCTAssertEqual(try BoundedFileIO.readChunk(pipe.fileHandleForReading.fileDescriptor, limit: 8192), content)
        XCTAssertThrowsError(try BoundedFileIO.read(pipe.fileHandleForReading, limit: -1))
    }
}
