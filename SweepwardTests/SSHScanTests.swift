import Foundation
import Testing
@testable import Sweepward

struct SSHScanTests {
    private func data(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    private func header() throws -> Data {
        try data(["type": "hello", "version": 1, "root": "/fixture", "rootToken": "root-id", "device": "1"])
    }
    private func entry(_ path: String, kind: String = "file", excluded: Bool = false) -> [String: Any] {
        ["path": path, "kind": kind, "size": kind == "directory" ? 0 : 4096,
         "logicalSize": 5, "token": "id-" + path, "excluded": excluded]
    }
    private func batch(_ records: [[String: Any]]) throws -> Data { try data(["type": "entries", "entries": records]) }

    @Test("structured remote dates and platform are optional and independent of cleanup identity")
    func remoteActivityMetadata() throws {
        var stream = RemoteScanAssembler(name: "fixture")
        try stream.consume(data(["type": "hello", "version": 1, "root": "/fixture", "rootToken": "root-id", "device": "1",
                                 "platform": "linux", "home": "/home/remote", "mtime_ns": 1_000_000_000]))
        var file = entry("a.jpg")
        file["mtime_ns"] = Int64(1_600_000_000_123_456_789)
        try stream.consume(batch([file]))
        try stream.consume(data(["type": "done", "count": 1, "bytes": 4096, "errors": 0]))
        let result = try stream.finish()
        #expect(result.platform == "linux")
        #expect(result.home == "/home/remote")
        #expect(result.tree.modificationNanoseconds(of: 1) == 1_600_000_000_123_456_789)
        #expect(result.entries["a.jpg"]?.token == "id-a.jpg")
    }

    @Test("SSH options cannot be injected through a host or path")
    func argumentsAreData() throws {
        for host in ["-oProxyCommand=evil", "host; touch /tmp/no", "user@host $(evil)", "a\nb", "x@y@z", ""] {
            #expect(SSHConnection(name: "test", host: host, root: "/safe").validationMessage != nil)
        }
        let c = SSHConnection(name: "test", host: "user@example-host", root: "/folder/quote ' $(literal)")
        let args = try c.arguments(command: "fixed-command")
        #expect(args.suffix(3) == ["--", "user@example-host", "fixed-command"])
        #expect(!args.contains(c.root))
        #expect(args.contains("StrictHostKeyChecking=yes"))
    }

    @Test("A full receipt yields correct nested sizes and a bounded cleanup snapshot")
    func successfulStream() throws {
        var stream = RemoteScanAssembler(name: "fixture")
        try stream.consume(header())
        try stream.consume(batch([entry("folder", kind: "directory"), entry("folder/a"), entry("other")]))
        try stream.consume(data(["type": "done", "count": 3, "bytes": 8192, "errors": 0]))
        let result = try stream.finish()
        #expect(result.complete)
        #expect(result.tree.size(of: FileTree.rootID) == 8192)
        let request = try result.cleanupRequest(paths: ["folder", "folder/a"])
        let json = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
        let selections = try #require(json["selections"] as? [[String: Any]])
        #expect(selections.count == 1)
        let selected = try #require(selections.first?["snapshot"] as? [String: String])
        #expect(Set(selected.keys) == ["folder", "folder/a"])
    }

    @Test("Disconnects, truncated JSON, duplicate records and invalid paths never authorize cleanup")
    func invalidStreams() throws {
        var stream = RemoteScanAssembler(name: "fixture")
        try stream.consume(header())
        #expect(throws: (any Error).self) { try stream.finish() }
        #expect(throws: (any Error).self) { try stream.consume(Data("{\"type\":".utf8)) }
        for path in ["/absolute", "../escape", "folder/../escape", "a//b", ""] {
            var invalid = RemoteScanAssembler(name: "fixture")
            try invalid.consume(header())
            #expect(throws: (any Error).self) { try invalid.consume(batch([entry(path)])) }
        }
        try stream.consume(batch([entry("one")]))
        #expect(throws: (any Error).self) { try stream.consume(batch([entry("one")])) }
    }

    @Test("Coverage gaps and excluded subtrees block remote cleanup")
    func coverageGates() throws {
        var stream = RemoteScanAssembler(name: "fixture")
        try stream.consume(header())
        try stream.consume(batch([entry("one")]))
        try stream.consume(data(["type": "warning", "path": "denied", "message": "Permission denied"]))
        try stream.consume(data(["type": "done", "count": 1, "bytes": 4096, "errors": 1]))
        let result = try stream.finish()
        #expect(throws: (any Error).self) { try result.cleanupRequest(paths: ["one"]) }
        var other = RemoteScanAssembler(name: "fixture")
        try other.consume(header())
        try other.consume(batch([entry("dir", kind: "directory"), entry("dir/mount", kind: "directory", excluded: true)]))
        try other.consume(data(["type": "done", "count": 2, "bytes": 0, "errors": 0]))
        let excluded = try other.finish()
        #expect(throws: (any Error).self) { try excluded.cleanupRequest(paths: ["dir"]) }
    }

    @Test("A mismatched completion receipt and post-completion output are rejected")
    func receiptsAreValidated() throws {
        var stream = RemoteScanAssembler(name: "fixture")
        try stream.consume(header())
        #expect(throws: (any Error).self) {
            try stream.consume(data(["type": "done", "count": 9, "bytes": 0, "errors": 0]))
        }
        try stream.consume(data(["type": "done", "count": 0, "bytes": 0, "errors": 0]))
        #expect(throws: (any Error).self) { try stream.consume(header()) }
    }
}
