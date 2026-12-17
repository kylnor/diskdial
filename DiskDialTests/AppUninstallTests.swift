import Foundation
import Testing
@testable import DiskDial

@MainActor
@Suite("Uninstall")
struct AppUninstallTests {
    private let id = "com.example.sketchy"

    /// Stands in for the Trash. It moves into the fake Mac and can refuse a path.
    private final class FakeTrash: Sendable {
        let folder: URL
        let refused: Mutex<Set<String>> = Mutex([])
        let moved: Mutex<[String]> = Mutex([])

        init(_ mac: FakeMac) throws {
            folder = mac.root.appendingPathComponent("Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        func take(_ url: URL) throws {
            if refused.withLock({ $0.contains(url.path) }) { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(UUID().uuidString))
            moved.withLock { $0.append(url.path) }
        }
    }

    private func appFile(_ path: String) -> CollectedFile {
        CollectedFile(path: path, name: (path as NSString).lastPathComponent, size: 100, isDirectory: true)
    }

    private func uninstall(_ app: String, on mac: FakeMac, trash: FakeTrash, isOpen: @escaping @MainActor () -> Bool = { false }) -> AppUninstall {
        AppUninstall(app: appFile(app), places: mac.places, trasher: { try trash.take($0) }, runningCheck: { _, _ in isOpen() })
    }

    @Test("ticks what rebuilds itself and leaves what may be your work unticked")
    func defaultTicks() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let cache = try mac.folder("Home/Library/Caches/\(id)")
        let settings = try mac.file("Home/Library/Preferences/\(id).plist")
        let personal = [
            try mac.folder("Home/Library/Application Support/\(id)"),
            try mac.folder("Home/Library/Containers/\(id)"),
            try mac.folder("Home/Library/WebKit/\(id)"),
            try mac.folder("Home/Library/Application Scripts/\(id)"),
        ]
        let trash = try FakeTrash(mac)
        let model = uninstall(app, on: mac, trash: trash)
        #expect(!model.canRemove)
        await model.look()
        #expect(model.ticked == [cache, settings])
        #expect(Set(model.personalFiles.map(\.path)) == Set(personal))

        await model.moveToTrash()
        #expect(trash.moved.withLock { $0 }.first == app)
        #expect(Set(trash.moved.withLock { $0 }) == [app, cache, settings])
        for path in personal { #expect(FileManager.default.fileExists(atPath: path)) }
        guard case .finished(let outcome) = model.step else { Issue.record("did not finish"); return }
        #expect(outcome.failures.isEmpty)
        #expect(outcome.movedPaths == [app, cache, settings])
    }

    @Test("a file that went away by itself is neither moved nor a failure, and a second click does nothing")
    func alreadyGone() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let cache = try mac.folder("Home/Library/Caches/\(id)")
        let trash = try FakeTrash(mac)
        let model = uninstall(app, on: mac, trash: trash)
        await model.look()
        try FileManager.default.removeItem(atPath: cache)
        async let first: Void = model.moveToTrash()
        async let second: Void = model.moveToTrash()
        _ = await (first, second)
        #expect(trash.moved.withLock { $0 } == [app])
        guard case .finished(let outcome) = model.step else { Issue.record("did not finish"); return }
        #expect(outcome.failures.isEmpty)
        #expect(outcome.movedPaths == [app])
    }

    @Test("moves a personal folder only after you tick it")
    func tickPersonal() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let support = try mac.folder("Home/Library/Application Support/\(id)", bytes: 50_000)
        let trash = try FakeTrash(mac)
        let model = uninstall(app, on: mac, trash: trash)
        await model.look()
        let file = try #require(model.personalFiles.first)
        #expect(model.selectedBytes == 100)
        model.setTicked(file, true)
        #expect(model.selectedBytes == 100 + file.size)
        #expect(file.size >= 50_000)
        await model.moveToTrash()
        #expect(!FileManager.default.fileExists(atPath: support))
    }

    @Test("an open app stops everything, also when it opened after the list was made")
    func openApp() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let trash = try FakeTrash(mac)
        var isOpen = false
        let model = uninstall(app, on: mac, trash: trash, isOpen: { isOpen })
        await model.look()
        #expect(model.canRemove)
        isOpen = true
        await model.moveToTrash()
        #expect(model.isRunning)
        #expect(model.step == .choosing)
        #expect(trash.moved.withLock { $0.isEmpty })
        isOpen = false
        await model.moveToTrash()
        #expect(trash.moved.withLock { $0 } == [app])
    }

    @Test("when the app will not move, its files stay too")
    func appStays() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let cache = try mac.folder("Home/Library/Caches/\(id)")
        let trash = try FakeTrash(mac)
        trash.refused.withLock { _ = $0.insert(app) }
        let model = uninstall(app, on: mac, trash: trash)
        await model.look()
        await model.moveToTrash()
        guard case .finished(let outcome) = model.step else { Issue.record("did not finish"); return }
        #expect(outcome.appStayed)
        #expect(outcome.movedPaths.isEmpty)
        #expect(FileManager.default.fileExists(atPath: cache))
    }

    @Test("one file that will not move is named and the rest still goes")
    func partialFailure() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let cache = try mac.folder("Home/Library/Caches/\(id)")
        let agent = try mac.plist("Home/Library/LaunchAgents/\(id).plist", [:])
        let trash = try FakeTrash(mac)
        trash.refused.withLock { _ = $0.insert(cache) }
        let model = uninstall(app, on: mac, trash: trash)
        await model.look()
        await model.moveToTrash()
        guard case .finished(let outcome) = model.step else { Issue.record("did not finish"); return }
        #expect(outcome.failures.map(\.path) == [cache])
        #expect(outcome.movedPaths == [app, agent])
        #expect(outcome.removedHelper)
        #expect(!outcome.appStayed)
    }

    @Test("an app that needs an administrator is never tried, its own files still can go")
    func administratorApp() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let cache = try mac.folder("Home/Library/Caches/\(id)")
        chmod(app, 0o555)
        defer { chmod(app, 0o755) }
        let trash = try FakeTrash(mac)
        let model = uninstall(app, on: mac, trash: trash)
        await model.look()
        #expect(model.appNeedsAdministrator)
        await model.moveToTrash()
        #expect(trash.moved.withLock { $0 } == [cache])
    }

    @Test("is offered for real apps only")
    func offered() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        func item(_ path: String, isDirectory: Bool = true) -> FolderItem {
            FolderItem(name: (path as NSString).lastPathComponent, path: path, size: 1, isDirectory: isDirectory, itemCount: 1)
        }
        let app = try mac.app()
        let nested = try mac.app("Applications/Sketchy.app/Contents/Helpers/Helper.app")
        let trashed = try mac.app(".Trash/Old.app")
        let website = try mac.folder("Sites/example.app")
        #expect(AppUninstall.isOffered(for: item(app)))
        #expect(!AppUninstall.isOffered(for: item(app, isDirectory: false)))
        #expect(!AppUninstall.isOffered(for: item(nested)))
        #expect(!AppUninstall.isOffered(for: item(trashed)))
        #expect(!AppUninstall.isOffered(for: item(website)))
        #expect(!AppUninstall.isOffered(for: item("/System/Applications/Mail.app")))
        #expect(!AppUninstall.isOffered(for: item(Bundle.main.bundlePath)))
    }

    @Test("the collector forgets what went to the Trash")
    func collectorForgets() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let other = try mac.folder("Home/Other")
        let collector = Collector()
        collector.add([
            CollectedFile(path: app + "/Contents/Info.plist", name: "Info.plist", size: 1, isDirectory: false),
            CollectedFile(path: other, name: "Other", size: 1, isDirectory: true),
        ])
        collector.forget([app])
        #expect(collector.items.map(\.path) == [other])
        #expect(!collector.canUndo)
    }
}
