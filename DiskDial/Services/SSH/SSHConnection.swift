import Foundation

struct SSHConnection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var host: String
    var root: String

    var validationMessage: String? {
        guard !host.isEmpty, host.utf8.count <= 255,
              host.first != "-", host.first != "@",
              host.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._@:-").contains($0) }),
              host.filter({ $0 == "@" }).count <= 1 else {
            return String(localized: "Use an SSH config alias or user@hostname. Options and shell commands are not accepted.")
        }
        guard root.hasPrefix("/") || root == "~" || root.hasPrefix("~/"),
              !root.contains("\0"), !root.split(separator: "/").contains("..") else {
            return String(localized: "Enter an absolute server path, such as /home/user, or ~/Downloads.")
        }
        return nil
    }

    func arguments(command: String) throws -> [String] {
        if let validationMessage { throw SSHFailure(validationMessage) }
        return ["-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
                "-o", "ServerAliveCountMax=2", "-o", "ClearAllForwardings=yes",
                "-o", "RequestTTY=no", "-o", "RemoteCommand=none", "--", host, command]
    }
}

struct SSHFailure: Error, LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Owns a single subprocess. Cancellation and process launch share the same lock.
final class SSHProcess: Sendable {
    private struct State { var process: Process?; var cancelled = false }
    private let state = Mutex(State())
    private let agentURL: URL?

    init(agentURL: URL? = Bundle.main.url(forResource: "SSHAgent", withExtension: "py")) {
        self.agentURL = agentURL
    }

    func cancel() {
        state.withLock {
            $0.cancelled = true
            if let process = $0.process, process.isRunning { process.terminate() }
        }
    }

    func run(connection: SSHConnection, request: Data,
             onLine: @escaping @Sendable (Data) throws -> Void) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        try self.execute(connection: connection, request: request, onLine: onLine)
                        continuation.resume()
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { self.cancel() }
    }

    private func execute(connection: SSHConnection, request: Data,
                         onLine: @escaping @Sendable (Data) throws -> Void) throws {
        guard let url = agentURL else {
            throw SSHFailure(String(localized: "The SSH scanner is missing from this app. Reinstall DiskDial."))
        }
        let source = try Data(contentsOf: url).base64EncodedString()
        // Only base64 of our bundled code enters the remote shell. All user data travels on stdin.
        let command = "python3 -u -c 'exec(__import__(\"base64\").b64decode(\"\(source)\"))'"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = try connection.arguments(command: command)
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try state.withLock {
            guard !$0.cancelled else { throw CancellationError() }
            try process.run()
            $0.process = process
        }
        defer { state.withLock { $0.process = nil } }
        let stderr = Mutex(Data())
        let drain = DispatchGroup()
        drain.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { drain.leave() }
            while let chunk = try? errors.fileHandleForReading.read(upToCount: 16_384), !chunk.isEmpty {
                stderr.withLock { if $0.count < 32_768 { $0.append(chunk.prefix(32_768 - $0.count)) } }
            }
        }
        // Large cleanup snapshots must be written while stdout/stderr are drained.
        let writer = DispatchGroup()
        writer.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { try? input.fileHandleForWriting.close(); writer.leave() }
            do { try input.fileHandleForWriting.write(contentsOf: request) }
            catch { if process.isRunning { process.terminate() } }
        }
        var pending = Data()
        do {
            while let chunk = try output.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 10) {
                    let line = Data(pending[..<newline])
                    pending.removeSubrange(...newline)
                    if !line.isEmpty { try onLine(line) }
                }
                guard pending.count <= 16 * 1_024 * 1_024 else {
                    throw SSHFailure("The server returned an oversized scan record.")
                }
            }
            guard pending.isEmpty else { throw SSHFailure("The SSH response ended in the middle of a record.") }
        } catch {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            writer.wait(); drain.wait()
            throw error
        }
        process.waitUntilExit()
        writer.wait(); drain.wait()
        guard !state.withLock({ $0.cancelled }) else { throw CancellationError() }
        guard process.terminationStatus == 0 else {
            let detail = stderr.withLock { String(decoding: $0, as: UTF8.self) }.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SSHFailure(detail.isEmpty ? String(localized: "The SSH scan stopped unexpectedly. Scan again before cleaning up.") : detail)
        }
    }
}
