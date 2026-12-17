import Foundation
import Testing
@testable import DiskDial

@Suite("What folders are for")
struct FolderGuideTests {
    private let home = "/Users/me"
    private let names = AppNames { $0 == "com.example.notes" ? "Notes" : nil }

    private func guide(remote: Bool = false, platform: PathPlatform = .macOS) -> FolderGuide? {
        FolderGuide(context: PathContext(platform: platform, home: home, isRemote: remote), appNames: names)
    }

    private func entry(_ path: String, isDirectory: Bool = true, contents: Set<String> = []) -> KnownPathEntry? {
        guide()?.entry(at: path, isDirectory: isDirectory, contents: contents)
    }

    @Test("another computer gets no answers about this Mac")
    func onlyThisMac() {
        #expect(guide(remote: true) == nil)
        #expect(guide(platform: .linux) == nil)
    }

    @Test("the folders at the top of a Mac are all explained")
    func topLevel() {
        for path in ["/", "/Users", "/Applications", "/Library", "/System", "/private", "/usr", "/opt", "/Volumes", home, "/Users/other", home + "/Downloads", home + "/Library", home + "/.ssh"] {
            #expect(entry(path) != nil, "\(path)")
        }
        #expect(entry("/users") == entry("/Users"))
        #expect(entry("/System/Volumes/Data/Users") == entry("/Users"))
        #expect(entry("/tmp") == entry("/private/tmp"))
    }

    @Test("an answer does not spread to what sits deeper")
    func exactOnly() {
        for path in [home + "/Downloads/thing", home + "/Documents/Projects", "/Volumes/Disk/Library", "/unrecognized", "relative/path", "::caches"] {
            #expect(entry(path) == nil, "\(path)")
            #expect(guide()?.inherited(at: path) == nil, "\(path)")
        }
        #expect(entry("/private/var/folders/ab/cdef/T/UUID/sample.bin", isDirectory: false) == nil)
        #expect(guide()?.inherited(at: "/private/var/folders/ab/cdef/T/UUID/sample.bin") == nil)
    }

    @Test("folders named after an identifier use the app's name, or the identifier when the app is gone")
    func appNames() {
        let support = home + "/Library/Application Support/"
        #expect(entry(support + "com.example.notes")?.creator == "Notes")
        #expect(entry(support + "com.example.gone")?.creator == "com.example.gone")
        #expect(entry(home + "/Library/Group Containers/ABCDE12345.group.com.example.notes")?.creator == "Notes")
        #expect(entry(home + "/Library/Containers/com.example.notes")?.creator == "Notes")
        #expect(guide()?.inherited(at: support + "com.example.notes/Cache/x")?.creator == "Notes")
        #expect(guide()?.inherited(at: home + "/Library/Safari/Databases")?.explanation == entry(home + "/Library/Safari")?.explanation)
    }

    @Test("only a real app is called an app")
    func apps() {
        #expect(entry("/Applications/Maker.app", contents: ["Contents"])?.impact == .installedSoftware)
        #expect(entry(home + "/Projects/mysite.app") == nil)
        #expect(entry("/System/Applications/Mail.app", contents: ["Contents"])?.impact == .systemManaged)
        #expect(guide()?.inherited(at: "/Applications/Maker.app/Contents/MacOS")?.impact == .installedSoftware)
    }

    @Test("a project is recognized by what it holds")
    func projects() {
        #expect(entry(home + "/Code/thing", contents: ["package.json"])?.impact == .mayContainUserData)
        #expect(entry(home + "/Code/thing") == nil)
    }

    @Test("personal places are home folders and other disks, never a Library")
    func personal() throws {
        let guide = try #require(guide())
        for path in [home + "/Code", "/Users/other/Desktop", "/Volumes/Disk/Photos"] { #expect(guide.isPersonal(path), "\(path)") }
        for path in [home, home + "/Library", home + "/Library/X", "/Users/other/Library/X", "/Volumes/Disk", "/opt/x", "/Users"] {
            #expect(!guide.isPersonal(path), "\(path)")
        }
    }
}

@Suite("Details of a folder")
struct FolderDetailsTests {
    private static let home = UserHome.path

    /// Adds `path` under a tree that starts at "/", creating the folders on the way.
    private static func tree(_ files: [(String, Int64)]) -> FileTree {
        var tree = FileTree(rootName: "/")
        for (path, size) in files {
            let parts = path.split(separator: "/").map(String.init)
            var node = FileTree.rootID
            for (index, part) in parts.enumerated() {
                let isLast = index == parts.count - 1
                node = tree.child(of: node, named: part)
                    ?? tree.addNode(name: part, parent: node, size: isLast ? size : 0, isDirectory: !isLast)
            }
        }
        tree.rollUpDirectorySizes()
        return tree
    }

    private static let files: [(String, Int64)] = [
        (home + "/Trip/a.jpg", 900_000), (home + "/Trip/b.mov", 90_000),
        (home + "/Mixed/a.jpg", 50_000), (home + "/Mixed/b.mp3", 50_000),
        (home + "/Downloads/x.dmg", 400_000),
        (home + "/Tiny/x", 10),
        (home + "/Code/node_modules/a.js", 30_000), (home + "/Code/package.json", 2_000),
        (home + "/Library/Caches/com.example.a/blob", 70_000),
        ("/mystery/a.jpg", 9_000),
    ]

    private func details(of path: String, readsContents: Bool = true) -> FolderDetails {
        let source = ExplanationSource(tree: Self.tree(Self.files), rootPath: "/", isPartial: false)
        let item = FolderItem(name: (path as NSString).lastPathComponent, path: path, size: 1, isDirectory: true, itemCount: 0)
        return FolderDetailsBuilder(source: source, appNames: AppNames { _ in nil })
            .details(of: DetailsSubject(item: item), readsContents: readsContents)
    }

    private func row(_ name: String, in path: String) throws -> FolderDetails.Row {
        try #require(details(of: path).rows.first { $0.item.name == name })
    }

    @Test("a clicked folder says what it is and lists what is inside, largest first")
    func users() throws {
        let users = details(of: "/Users")
        #expect(users.meaning == String(localized: "A home folder for each person who uses this Mac."))
        #expect(users.verdict == .protected)
        #expect(users.rows.map(\.item.path) == [Self.home])
        let home = details(of: Self.home)
        #expect(home.rows.map(\.item.name) == ["Trip", "Downloads", "Mixed", "Library", "Code"])
        #expect(home.smallerItems == 1)
        #expect(home.rows.allSatisfy { $0.meaning?.isEmpty == false })
    }

    @Test("folders no rule knows are described by what they hold")
    func contents() throws {
        #expect(try row("Trip", in: Self.home).meaning == String(localized: "Mostly images"))
        #expect(try row("Trip", in: Self.home).verdict == .impact(.mayContainUserData))
        #expect(try row("Mixed", in: Self.home).meaning == String(localized: "\(2) items"))
        #expect(details(of: Self.home + "/Trip").isRecognized == false)
        #expect(details(of: Self.home + "/Trip").note == FolderGuide.personalNote)
        let quick = details(of: Self.home, readsContents: false)
        #expect(quick.rows.first?.meaning == String(localized: "\(2) items"))
    }

    @Test("what nobody can identify is never called safe")
    func unknown() throws {
        #expect(try row("mystery", in: "/").verdict == .impact(.unknown))
        #expect(details(of: "/mystery").note == ItemExplanation.unknown.deletionNote)
    }

    @Test("cleanup rules win, and each cache is named after its app")
    func caches() throws {
        #expect(try row("node_modules", in: Self.home + "/Code").verdict == .impact(.usuallyRecreated))
        let cache = try row("com.example.a", in: Self.home + "/Library/Caches")
        #expect(cache.verdict == .impact(.usuallyRecreated))
        #expect(cache.meaning?.contains("com.example.a") == true)
    }

    @Test("several selected items are listed with their own answers")
    func selection() {
        let source = ExplanationSource(tree: Self.tree(Self.files), rootPath: "/", isPartial: false)
        let members = ["Trip", "Downloads"].map {
            FolderItem(name: $0, path: Self.home + "/" + $0, size: 5, isDirectory: true, itemCount: 1)
        }
        let item = FolderItem(name: "2", path: "::selection", size: 10, isDirectory: true, itemCount: 2)
        let details = FolderDetailsBuilder(source: source).details(of: DetailsSubject(item: item, members: members), readsContents: true)
        #expect(details.verdict == nil)
        #expect(details.rows.count == 2)
        #expect(details.rows[1].meaning?.isEmpty == false)
    }
}
