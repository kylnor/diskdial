import Foundation
import Testing
@testable import DiskDial

/// A made-up Mac in a temporary folder. Nothing here looks at or touches the real Library.
struct FakeMac {
    let root: URL
    var places: RelatedFiles.Places

    init() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("FakeMac-\(UUID().uuidString)", isDirectory: true)
        root = base
        places = RelatedFiles.Places(
            userLibrary: base.path + "/Home/Library",
            systemLibrary: base.path + "/Library",
            caches: base.path + "/var/C",
            temporary: base.path + "/var/T",
            host: "HOST",
            otherCopy: { _, _ in nil },
            signing: { _ in RelatedFiles.Signing() }
        )
        for folder in [places.userLibrary, places.systemLibrary, places.caches!, places.temporary!] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func folder(_ path: String, bytes: Int = 4) throws -> String {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url.appendingPathComponent("data.bin"))
        return url.path
    }

    @discardableResult
    func file(_ path: String, _ data: Data = Data(count: 4)) throws -> String {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url.path
    }

    @discardableResult
    func plist(_ path: String, _ value: [String: Any]) throws -> String {
        try file(path, PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0))
    }

    @discardableResult
    func app(_ path: String = "Applications/Sketchy.app", id: String = "com.example.sketchy", name: String? = nil) throws -> String {
        var info: [String: Any] = ["CFBundleIdentifier": id]
        info["CFBundleName"] = name
        try plist(path + "/Contents/Info.plist", info)
        return root.appendingPathComponent(path).path
    }

    func found(_ app: String) -> [String: RelatedFiles.Kind] {
        let discovery = RelatedFiles.discover(appAt: app, in: places)
        return Dictionary(uniqueKeysWithValues: discovery.candidates.map {
            (String($0.path.dropFirst(root.path.count + 1)), $0.kind)
        })
    }
}

@Suite("Files that belong to an app")
struct RelatedFilesTests {
    @Test("finds every place an app keeps files by its identifier")
    func findsByIdentifier() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let id = "com.example.sketchy"
        let library = "Home/Library"
        var expected: [String: RelatedFiles.Kind] = [:]
        for (path, kind) in [
            ("\(library)/Application Support/\(id)", .applicationSupport),
            ("\(library)/Caches/\(id)", .caches),
            ("\(library)/Logs/\(id)", .logs),
            ("\(library)/Containers/\(id)", .container),
            ("\(library)/Application Scripts/\(id)", .scripts),
            ("\(library)/Saved Application State/\(id).savedState", .savedState),
            ("\(library)/HTTPStorages/\(id)", .webData),
            ("\(library)/WebKit/\(id)", .webData),
            ("var/C/\(id)", .caches),
            ("var/T/\(id)", .temporary),
        ] as [(String, RelatedFiles.Kind)] {
            try mac.folder(path)
            expected[path] = kind
        }
        for (path, kind) in [
            ("\(library)/Preferences/\(id).plist", .preferences),
            ("\(library)/Preferences/ByHost/\(id).HOST.plist", .preferences),
            ("\(library)/HTTPStorages/\(id).binarycookies", .cookies),
            ("\(library)/Cookies/\(id).binarycookies", .cookies),
        ] as [(String, RelatedFiles.Kind)] {
            try mac.file(path)
            expected[path] = kind
        }
        #expect(mac.found(app) == expected)
    }

    @Test("leaves neighbours with similar names alone")
    func ignoresNeighbours() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        try mac.folder("Home/Library/Caches/com.example.sketchy2")
        try mac.folder("Home/Library/Caches/com.example")
        try mac.folder("Home/Library/Application Support/Sketchy Pro")
        try mac.folder("Home/Library/Application Support/Example")
        try mac.file("Home/Library/Preferences/com.example.other.plist")
        try mac.plist("Home/Library/LaunchAgents/com.example.other.plist", ["Program": "/usr/bin/true"])
        #expect(mac.found(app).isEmpty)
    }

    @Test("finds folders by the app's name, but never by a very short one")
    func findsByName() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app(name: "Drawing Desk")
        try mac.folder("Home/Library/Application Support/Sketchy")
        try mac.folder("Home/Library/Caches/Drawing Desk")
        #expect(mac.found(app) == [
            "Home/Library/Application Support/Sketchy": .applicationSupport,
            "Home/Library/Caches/Drawing Desk": .caches,
        ])

        let short = try mac.app("Applications/Go.app", id: "com.example.go")
        try mac.folder("Home/Library/Application Support/Go")
        #expect(mac.found(short).isEmpty)
    }

    @Test("lists a folder once when two names differ only in case")
    func listsOnce() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app(name: "sketchy")
        try mac.folder("Home/Library/Application Support/Sketchy")
        #expect(mac.found(app).count == 1)
    }

    @Test("names taken from the app cannot lead out of the Library", arguments: [
        "../../Documents", "..", ".", "", "a/../../../Documents",
    ])
    func rejectsPathsAsNames(_ hostile: String) throws {
        var mac = try FakeMac()
        defer { mac.remove() }
        try mac.folder("Home/Documents")
        try mac.folder("Home/Library/Application Support/a")
        try mac.folder("Home/Library/Group Containers/real")
        let byID = try mac.app("Applications/One.app", id: hostile)
        #expect(mac.found(byID).isEmpty)
        let byName = try mac.app("Applications/Two.app", id: "com.example.two", name: hostile)
        mac.places.signing = { _ in RelatedFiles.Signing(groups: [hostile], team: nil) }
        #expect(mac.found(byName).isEmpty)
    }

    @Test("helpers inside the app count as the app, other bundles do not")
    func nestedHelpers() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        try mac.app("Applications/Sketchy.app/Contents/Library/LoginItems/Helper.app", id: "com.example.sketchy.helper")
        try mac.app("Applications/Sketchy.app/Contents/Frameworks/Updater.app", id: "org.updater.Updater")
        try mac.folder("Home/Library/Containers/com.example.sketchy.helper")
        try mac.folder("Home/Library/Caches/org.updater.Updater")
        #expect(mac.found(app) == ["Home/Library/Containers/com.example.sketchy.helper": .container])
    }

    @Test("takes the app's own shared container, and only its part of one it shares")
    func groupContainers() throws {
        var mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        mac.places.signing = { _ in
            RelatedFiles.Signing(groups: ["group.com.example.sketchy", "TEAM.com.example.suite"], team: "TEAM")
        }
        let groups = "Home/Library/Group Containers"
        try mac.folder("\(groups)/group.com.example.sketchy")
        try mac.folder("\(groups)/TEAM.com.example.suite/Library/Caches/com.example.sketchy")
        try mac.folder("\(groups)/TEAM.com.example.suite/Library/Caches/com.example.painter")
        #expect(mac.found(app) == [
            "\(groups)/group.com.example.sketchy": .groupContainer,
            "\(groups)/TEAM.com.example.suite/Library/Caches/com.example.sketchy": .caches,
        ])
    }

    @Test("finds background helpers by name, by owner and by the program they start")
    func launchAgents() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let agents = "Home/Library/LaunchAgents"
        try mac.plist("\(agents)/com.example.sketchy.plist", ["Program": "/usr/bin/true"])
        try mac.plist("\(agents)/sync.plist", ["AssociatedBundleIdentifiers": ["com.example.sketchy"]])
        try mac.plist("\(agents)/update.plist", ["ProgramArguments": [app + "/Contents/MacOS/update", "-q"]])
        try mac.plist("\(agents)/near.plist", ["Program": app + "2/Contents/MacOS/update"])
        try mac.plist("Library/LaunchDaemons/daemon.plist", ["Program": app + "/Contents/MacOS/daemon"])
        #expect(mac.found(app) == [
            "\(agents)/com.example.sketchy.plist": .launchAgent,
            "\(agents)/sync.plist": .launchAgent,
            "\(agents)/update.plist": .launchAgent,
            "Library/LaunchDaemons/daemon.plist": .launchAgent,
        ])
    }

    @Test("a background helper that also serves another app stays")
    func sharedLaunchAgent() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let agents = "Home/Library/LaunchAgents"
        let both = ["com.example.sketchy", "com.example.painter"]
        try mac.plist("\(agents)/updater.plist", ["AssociatedBundleIdentifiers": both, "Program": "/usr/bin/true"])
        try mac.plist("\(agents)/com.example.sketchy.plist", ["AssociatedBundleIdentifiers": both, "Program": "/usr/bin/true"])
        try mac.plist("\(agents)/inside.plist", ["AssociatedBundleIdentifiers": both, "Program": app + "/Contents/MacOS/sync"])
        #expect(mac.found(app) == ["\(agents)/inside.plist": .launchAgent])
    }

    @Test("knows one app by every path that leads to it")
    func sameItem() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let other = try mac.app("Applications/Painter.app", id: "com.example.painter")
        let link = mac.root.appendingPathComponent("Linked").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: mac.root.path + "/Applications")
        #expect(RelatedFiles.isSameItem(app, app))
        #expect(RelatedFiles.isSameItem(link + "/Sketchy.app", app))
        #expect(!RelatedFiles.isSameItem(other, app))
        #expect(RelatedFiles.isSameItem("/nowhere/A.app", "/nowhere/A.app"))
        #expect(!RelatedFiles.isSameItem("/nowhere/A.app", app))
    }

    @Test("what needs an administrator is named and kept apart")
    func restricted() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        let locked = try mac.folder("Library/Application Support/com.example.sketchy")
        let inside = try mac.file("Library/Preferences/com.example.sketchy.plist")
        let preferences = (inside as NSString).deletingLastPathComponent
        chmod(locked, 0o555)
        chmod(preferences, 0o555)
        defer {
            chmod(locked, 0o755)
            chmod(preferences, 0o755)
        }
        let discovery = RelatedFiles.discover(appAt: app, in: mac.places)
        #expect(discovery.candidates.isEmpty)
        #expect(discovery.restricted == [locked, inside])
        #expect(RelatedFiles.needsAdministrator(locked))
        #expect(!RelatedFiles.needsAdministrator(app))
    }

    @Test("another installed copy keeps all the files")
    func otherCopy() throws {
        var mac = try FakeMac()
        defer { mac.remove() }
        let app = try mac.app()
        try mac.folder("Home/Library/Caches/com.example.sketchy")
        mac.places.otherCopy = { id, _ in id == "com.example.sketchy" ? "/Elsewhere/Sketchy.app" : nil }
        let discovery = RelatedFiles.discover(appAt: app, in: mac.places)
        #expect(discovery.otherCopy == "/Elsewhere/Sketchy.app")
        #expect(discovery.candidates.isEmpty)
    }

    @Test("a folder that only looks like an app has no files")
    func notAnApp() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let path = try mac.folder("Applications/Sketchy.app")
        try mac.folder("Home/Library/Caches/Sketchy")
        #expect(mac.found(path).isEmpty)
    }
}
