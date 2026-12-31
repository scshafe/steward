import Foundation
import CryptoKit
import Security
import Darwin

enum LinkError: Error { case configuration, locked, offline, invalid }

struct Enrollment: Decodable {
    enum Purpose: String, Decodable { case rehearsal, development }
    enum Access: String, Decodable { case read, compose, snapshot }
    let purpose: Purpose
    let access: Access?
    let snapshot: Data?
    let host: String
    let user: String
    let port: Int
    let stream: UUID
    static func folder(for purpose: Purpose) -> URL {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steward", isDirectory: true)
        return purpose == .development ? base.appendingPathComponent("Development", isDirectory: true) : base
    }
    static func load(for purpose: Purpose = .development) throws -> Self? {
        let folder = folder(for: purpose)
        let file = folder.appendingPathComponent("connection.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        for url in [folder, file, folder.appendingPathComponent("device"), folder.appendingPathComponent("known_hosts")] {
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            let type: FileAttributeType = url == folder ? .typeDirectory : .typeRegular
            guard info[.type] as? FileAttributeType == type,
                  (info[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let mode = info[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0
            else { throw LinkError.configuration }
        }
        let data = try Data(contentsOf: file)
        let config = try JSONDecoder().decode(Self.self, from: data)
        guard config.purpose == purpose, purpose == .rehearsal || config.access != nil,
              config.access == .snapshot ? config.snapshot?.count == 32 : config.snapshot == nil,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["stream"] as? String == config.stream.uuidString,
              config.host.range(of: #"\A[A-Za-z0-9][A-Za-z0-9.-]{0,252}\z"#, options: .regularExpression) != nil,
              config.user.range(of: #"\A[a-z_][a-z0-9_-]{0,31}\z"#, options: .regularExpression) != nil,
              (1...65535).contains(config.port) else { throw LinkError.configuration }
        return config
    }
}

// The SSH child is only a channel. It cannot launch the host or run arbitrary
// commands. All blocking I/O is confined to a serial queue off the main actor.
final class DesktopLink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.steward.desktop.channel")
    private let config: Enrollment
    private let cancellation = NSLock()
    private var running: Process?
    private var generation = UUID()
    private var child: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    init(_ config: Enrollment) { self.config = config }

    private func start(_ token: UUID) throws {
        let ssh = Process(), source = Pipe(), destination = Pipe()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.currentDirectoryURL = Enrollment.folder(for: config.purpose)
        ssh.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        ssh.arguments = [
            "-F", "/dev/null", "-T", "-oBatchMode=yes", "-oIdentitiesOnly=yes", "-oIdentityAgent=none",
            "-oClearAllForwardings=yes", "-oForwardAgent=no", "-oControlMaster=no", "-oControlPath=none",
            "-oConnectTimeout=6", "-oServerAliveInterval=4", "-oServerAliveCountMax=2",
            "-oHostKeyAlias=steward-desktop", "-oUpdateHostKeys=no", "-oStrictHostKeyChecking=yes",
            "-oGlobalKnownHostsFile=/dev/null", "-oUserKnownHostsFile=known_hosts",
            "-i", "device", "-p", String(config.port), "-l", config.user, config.host, "steward-desktop-v1"
        ]
        ssh.standardInput = source
        ssh.standardOutput = destination
        ssh.standardError = FileHandle.nullDevice
        try cancellation.withLock {
            guard generation == token else { throw LinkError.offline }
            try ssh.run()
            running = ssh
        }
        child = ssh
        input = source.fileHandleForWriting
        output = destination.fileHandleForReading
        _ = fcntl(source.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    private func stop() {
        try? input?.close()
        try? output?.close()
        if let child, child.isRunning { child.terminate() }
        cancellation.withLock { running = nil }
        child = nil
        input = nil
        output = nil
    }
    func disconnect() {
        // A synchronous pipe read can still be waiting on the serial queue.
        // Only terminate the captured process, never its replacement.
        cancellation.withLock {
            generation = UUID()
            if let running, running.isRunning { running.terminate() }
            queue.async { self.stop() }
        }
    }

    func exchange(_ bytes: Data, open: Bool) async throws -> Data {
        let token = cancellation.withLock { generation }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    guard self.cancellation.withLock({ self.generation == token }) else { throw LinkError.offline }
                    if self.child == nil && open { try self.start(token) }
                    guard let child = self.child, child.isRunning, let input = self.input,
                          let output = self.output, bytes.count < 524288 else { throw LinkError.offline }
                    let timeout = DispatchWorkItem { if child.isRunning { child.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 12, execute: timeout)
                    defer { timeout.cancel() }
                    try input.write(contentsOf: bytes + Data([10]))
                    var result = Data()
                    while result.count < 524288 {
                        // A macOS pipe read(upToCount:) can wait for the full
                        // count or EOF. The SSH peer keeps its channel open
                        // between small replies, so consume available bytes.
                        let data = output.availableData
                        guard !data.isEmpty else { throw LinkError.offline }
                        result.append(data)
                        if let end = result.firstIndex(of: 10) {
                            guard end == result.count - 1, result.count <= 524288 else { throw LinkError.invalid }
                            result.removeLast()
                            continuation.resume(returning: result)
                            return
                        }
                    }
                    throw LinkError.invalid
                } catch {
                    self.stop()
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// One writer per local stream, including when two client releases coexist.
// Only the key lives in Keychain. No plaintext fallback or transcript cache.
final class DesktopVault {
    private let lock: FileHandle
    private let file: URL
    private let key: SymmetricKey
    private let scope: Data

    init(_ stream: UUID, purpose: Enrollment.Purpose = .rehearsal) throws {
        let name = stream.uuidString
        file = Enrollment.folder(for: purpose).appendingPathComponent(name + ".sealed")
        let domain = purpose == .development ? "org.steward.development.bookmark.v1" : "org.steward.desktop.bookmark.v1"
        scope = Data((purpose == .development ? domain + ":" + name : name).utf8)
        let fd = open(file.path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw LinkError.locked }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: domain,
            kSecAttrAccount as String: name, kSecReturnData as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound && !FileManager.default.fileExists(atPath: file.path) {
            let fresh = SymmetricKey(size: .bits256)
            query.removeValue(forKey: kSecReturnData as String)
            query[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw LinkError.locked }
            key = fresh
        } else {
            guard status == errSecSuccess, let bytes = result as? Data, bytes.count == 32,
                  FileManager.default.fileExists(atPath: file.path) else { throw LinkError.locked }
            key = SymmetricKey(data: bytes)
        }
    }
    func load() throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let sealed = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        return try AES.GCM.open(sealed, using: key, authenticating: scope)
    }
    func save(_ bytes: Data) throws {
        guard bytes.count <= 400_000,
              let sealed = try AES.GCM.seal(bytes, using: key, authenticating: scope).combined else { throw LinkError.locked }
        try sealed.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.synchronize()
    }
}
