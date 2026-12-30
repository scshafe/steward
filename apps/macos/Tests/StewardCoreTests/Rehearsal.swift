import Foundation
import XCTest
@testable import StewardCore

// Fiction only. One test-owned JSON checkpoint in a private temporary
// directory. Deliberately not a cache implementation for an installed app.
final class ScratchCheckpoint {
    enum Failure { case beforeReplace, afterReplace }
    private let directory: URL
    private let file: URL
    private var generation = 0
    var fail: Failure?

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        file = directory.appendingPathComponent("fictional.checkpoint")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func bytes() throws -> Data { try Data(contentsOf: file) }

    func open(_ stream: SessionStream, fresh: Bool = false) throws -> SessionReplica {
        guard !fresh || generation == 0 else { throw ReplicaError.checkpoint }
        let data: Data?
        if fresh { data = nil } else { data = try bytes() }
        let next = generation + 1
        let client = try SessionReplica(stream: stream, restoring: data) { [self] payload in
            guard generation == next, fail != .beforeReplace else { throw ReplicaError.checkpoint }
            try payload.write(to: file, options: .atomic)
            if fail == .afterReplace { throw ReplicaError.checkpoint }
        }
        generation = next // a replaced instance cannot publish a stale callback
        return client
    }
}

// A deterministic delivery pump. Only takes the read interface; recoveries
// cannot call accept(), finish(), claim() or the evidence controls.
@discardableResult
func catchUp(_ client: SessionReplica, read: (ReadRequest) throws -> ReplayPage) throws -> [Int] {
    var positions: [Int] = []
    var request = try client.requestRead()
    while let current = request {
        positions.append(current.after)
        request = try client.receive(read(current))
    }
    return positions
}

func assertReplicaError<T>(_ expected: ReplicaError, _ operation: @autoclosure () throws -> T,
                           file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertThrowsError(try operation(), file: file, line: line) {
        XCTAssertEqual($0 as? ReplicaError, expected, file: file, line: line)
    }
}
