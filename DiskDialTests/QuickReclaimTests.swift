import Foundation
import Testing
@testable import DiskDial

@Suite("Quick Reclaim Scanner")
struct QuickReclaimTests {
    @Test("detects regeneratable caches, project build folders, and review-first installers without double-counting")
    func detectsTiersAndDeduplicates() {
        let home = "/Users/tester"
        var tree = FileTree(rootName: home)

        // ~/Library/Caches/com.example.App (200 MB) -> regenerates automatically
        let library = tree.addNode(name: "Library", parent: FileTree.rootID, size: 0, isDirectory: true)
        let caches = tree.addNode(name: "Caches", parent: library, size: 0, isDirectory: true)
        let appCache = tree.addNode(name: "com.example.App", parent: caches, size: 0, isDirectory: true)
        tree.addNode(name: "blob.cache", parent: appCache, size: 200_000_000, isDirectory: false)

        // ~/Library/Developer/Xcode/DerivedData (3 GB) + Archives (1.5 GB)
        let developer = tree.addNode(name: "Developer", parent: library, size: 0, isDirectory: true)
        let xcode = tree.addNode(name: "Xcode", parent: developer, size: 0, isDirectory: true)
        let derived = tree.addNode(name: "DerivedData", parent: xcode, size: 0, isDirectory: true)
        tree.addNode(name: "index.dat", parent: derived, size: 3_000_000_000, isDirectory: false)
        let archives = tree.addNode(name: "Archives", parent: xcode, size: 0, isDirectory: true)
        tree.addNode(name: "App.xcarchive", parent: archives, size: 1_500_000_000, isDirectory: false)

        // ~/Library/Mail (500 MB) and Mail Downloads (200 MB) -> must NEVER appear in Safe to Clear
        let mail = tree.addNode(name: "Mail", parent: library, size: 0, isDirectory: true)
        tree.addNode(name: "inbox.mbox", parent: mail, size: 500_000_000, isDirectory: false)
        let containers = tree.addNode(name: "Containers", parent: library, size: 0, isDirectory: true)
        let mailContainer = tree.addNode(name: "com.apple.mail", parent: containers, size: 0, isDirectory: true)
        let mailData = tree.addNode(name: "Data", parent: mailContainer, size: 0, isDirectory: true)
        let mailLib = tree.addNode(name: "Library", parent: mailData, size: 0, isDirectory: true)
        let mailDownloads = tree.addNode(name: "Mail Downloads", parent: mailLib, size: 0, isDirectory: true)
        tree.addNode(name: "contract.pdf", parent: mailDownloads, size: 200_000_000, isDirectory: false)

        // ~/.gradle with user gradle.properties + large init.d + ~/.gradle/caches -> ONLY ~/.gradle/caches may match
        let gradleHome = tree.addNode(name: ".gradle", parent: FileTree.rootID, size: 0, isDirectory: true)
        tree.addNode(name: "gradle.properties", parent: gradleHome, size: 4_096, isDirectory: false)
        let gradleInit = tree.addNode(name: "init.d", parent: gradleHome, size: 0, isDirectory: true)
        tree.addNode(name: "custom.gradle", parent: gradleInit, size: 5_000_000, isDirectory: false)
        let gradleCaches = tree.addNode(name: "caches", parent: gradleHome, size: 0, isDirectory: true)
        tree.addNode(name: "modules.jar", parent: gradleCaches, size: 150_000_000, isDirectory: false)

        // ~/Projects/web/node_modules (800 MB) with nested node_modules inside -> must count ONCE
        let projects = tree.addNode(name: "Projects", parent: FileTree.rootID, size: 0, isDirectory: true)
        let web = tree.addNode(name: "web", parent: projects, size: 0, isDirectory: true)
        tree.addNode(name: "package.json", parent: web, size: 900, isDirectory: false)
        let nodeModules = tree.addNode(name: "node_modules", parent: web, size: 0, isDirectory: true)
        let nested = tree.addNode(name: "node_modules", parent: nodeModules, size: 0, isDirectory: true)
        tree.addNode(name: "pkg.js", parent: nested, size: 800_000_000, isDirectory: false)

        // ~/Projects/rust/target (400 MB) with sibling Cargo.toml -> matched
        let rust = tree.addNode(name: "rust", parent: projects, size: 0, isDirectory: true)
        tree.addNode(name: "Cargo.toml", parent: rust, size: 1_000, isDirectory: false)
        let target = tree.addNode(name: "target", parent: rust, size: 0, isDirectory: true)
        tree.addNode(name: "bin", parent: target, size: 400_000_000, isDirectory: false)

        // ~/Projects/swiftapp/build (300 MB) with sibling Package.swift -> review first
        let swiftApp = tree.addNode(name: "swiftapp", parent: projects, size: 0, isDirectory: true)
        tree.addNode(name: "Package.swift", parent: swiftApp, size: 500, isDirectory: false)
        let buildDir = tree.addNode(name: "build", parent: swiftApp, size: 0, isDirectory: true)
        tree.addNode(name: "out.o", parent: buildDir, size: 300_000_000, isDirectory: false)

        // ~/Documents/cache (900 MB) and ~/Documents/build (900 MB, no manifest) -> must NOT match
        let docs = tree.addNode(name: "Documents", parent: FileTree.rootID, size: 0, isDirectory: true)
        let docCache = tree.addNode(name: "cache", parent: docs, size: 0, isDirectory: true)
        tree.addNode(name: "keep.pdf", parent: docCache, size: 900_000_000, isDirectory: false)
        let docBuild = tree.addNode(name: "build", parent: docs, size: 0, isDirectory: true)
        tree.addNode(name: "plans.pdf", parent: docBuild, size: 900_000_000, isDirectory: false)

        // ~/Downloads/Tool.dmg (250 MB) -> review first; ~/Downloads/notes.pdf (250 MB) -> ignored
        let downloads = tree.addNode(name: "Downloads", parent: FileTree.rootID, size: 0, isDirectory: true)
        tree.addNode(name: "Tool.dmg", parent: downloads, size: 250_000_000, isDirectory: false)
        tree.addNode(name: "notes.pdf", parent: downloads, size: 250_000_000, isDirectory: false)

        tree.rollUpDirectorySizes()

        let report = QuickReclaimScanner.scan(tree: tree, home: home)
        let regenPaths = Set(report.regeneratesItems.map(\.path))
        let reviewPaths = Set(report.reviewItems.map(\.path))

        #expect(regenPaths.contains("\(home)/Library/Developer/Xcode/DerivedData"))
        #expect(regenPaths.contains("\(home)/Library/Caches/com.example.App"))
        #expect(regenPaths.contains("\(home)/.gradle/caches"))
        #expect(!regenPaths.contains("\(home)/.gradle"))
        #expect(regenPaths.contains("\(home)/Projects/web/node_modules"))
        #expect(regenPaths.contains("\(home)/Projects/rust/target"))
        #expect(reviewPaths.contains("\(home)/Projects/swiftapp/build"))
        #expect(!regenPaths.contains("\(home)/Projects/web/node_modules/node_modules"))

        #expect(reviewPaths.contains("\(home)/Library/Developer/Xcode/Archives"))
        #expect(reviewPaths.contains("\(home)/Downloads/Tool.dmg"))

        let allPaths = Set(report.items.map(\.path))
        #expect(!allPaths.contains("\(home)/.gradle"))
        #expect(!allPaths.contains("\(home)/.gradle/init.d"))
        #expect(!allPaths.contains("\(home)/Library/Mail"))
        #expect(!allPaths.contains("\(home)/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"))
        #expect(!allPaths.contains("\(home)/Documents/cache"))
        #expect(!allPaths.contains("\(home)/Documents/build"))
        #expect(!allPaths.contains("\(home)/Downloads/notes.pdf"))

        // Total bytes must equal exact sum without double counting.
        let expectedBytes: Int64 = 3_000_000_000 + 200_000_000 + 150_000_000 + 800_000_000 + 400_000_000 + 300_000_000 + 1_500_000_000 + 250_000_000
        #expect(report.totalBytes == expectedBytes)
    }

    @Test("ignores protected system roots and tiny items below threshold")
    func respectsProtectedRootsAndThreshold() {
        var tree = FileTree(rootName: "/")
        let system = tree.addNode(name: "System", parent: FileTree.rootID, size: 0, isDirectory: true)
        tree.addNode(name: "kernel", parent: system, size: 5_000_000_000, isDirectory: false)
        let users = tree.addNode(name: "Users", parent: FileTree.rootID, size: 0, isDirectory: true)
        let tester = tree.addNode(name: "tester", parent: users, size: 0, isDirectory: true)
        let downloads = tree.addNode(name: "Downloads", parent: tester, size: 0, isDirectory: true)
        tree.addNode(name: "tiny.dmg", parent: downloads, size: 50_000, isDirectory: false)
        tree.rollUpDirectorySizes()

        let report = QuickReclaimScanner.scan(tree: tree, home: "/Users/tester")
        #expect(report.items.isEmpty)
    }

    /// Builds a tree from file paths, giving every file the same size.
    private func makeTree(root: String = "/", files: [String], bytes: Int64 = 50_000_000) -> FileTree {
        var tree = FileTree(rootName: root)
        var folders: [String: FileTree.NodeID] = ["": FileTree.rootID]
        for file in files {
            var parts = file.split(separator: "/").map(String.init)
            let name = parts.removeLast()
            var path = ""
            for part in parts {
                let next = path + "/" + part
                if folders[next] == nil {
                    folders[next] = tree.addNode(name: part, parent: folders[path]!, size: 0, isDirectory: true)
                }
                path = next
            }
            tree.addNode(name: name, parent: folders[path]!, size: bytes, isDirectory: false)
        }
        tree.rollUpDirectorySizes()
        return tree
    }

    @Test("never offers pieces of installed software", arguments: [
        "/Applications/Asana.app/Contents/Resources/app/node_modules/pkg.js",
        "/Applications/Asana.app/Contents/Resources/app/package.json",
        "/Users/tester/Applications/Tool.app/Contents/Resources/app/node_modules/pkg.js",
        "/opt/homebrew/lib/node_modules/npm/index.js",
        "/usr/local/lib/node_modules/npm/index.js",
        "/Users/tester/.local/share/whisper/venv/lib/torch.so",
        "/Users/tester/.codex/plugins/tool/node_modules/pkg.js",
        "/Users/tester/Library/Application Support/Tool/node_modules/pkg.js",
        "/Volumes/Clone/Applications/Asana.app/Contents/node_modules/pkg.js",
        "/Volumes/Clone/opt/mycli/node_modules/pkg.js",
        "/Volumes/Clone/usr/local/lib/node_modules/npm/index.js",
        "/Volumes/Clone/Library/Tool/node_modules/pkg.js",
        "/Volumes/Clone/Users/tester/Library/Tool/node_modules/pkg.js",
        "/Users/other/Projects/web/node_modules/pkg.js",
    ])
    func installedSoftwareIsLeftAlone(file: String) {
        // Every project file is present, so only the location can keep the folder off the list.
        var files = [file]
        let parts = file.components(separatedBy: "/")
        if let index = parts.firstIndex(where: { $0 == "node_modules" || $0 == "venv" }) {
            let parent = parts[..<index].joined(separator: "/")
            files += [parent + "/package.json", parent + "/requirements.txt"]
        }
        let report = QuickReclaimScanner.scan(tree: makeTree(files: files), home: "/Users/tester")
        #expect(report.items.isEmpty, "\(report.items.map(\.path))")
    }

    @Test("a tool folder needs its project file beside it", arguments: [
        ("node_modules", "package.json", ReclaimTier.regeneratesAutomatically),
        (".next", "package.json", .regeneratesAutomatically),
        (".build", "Package.swift", .regeneratesAutomatically),
        ("Pods", "Podfile", .regeneratesAutomatically),
        (".gradle", "settings.gradle.kts", .regeneratesAutomatically),
        ("__pycache__", "main.py", .regeneratesAutomatically),
        ("target", "Cargo.toml", .regeneratesAutomatically),
        ("build", "Package.swift", .reviewFirst),
        ("build", "build.gradle", .reviewFirst),
        ("build", "App.xcodeproj/project.pbxproj", .reviewFirst),
        ("build", "Makefile", .reviewFirst),
        (".venv", "pyproject.toml", .reviewFirst),
        ("venv", "requirements.txt", .reviewFirst),
    ])
    func projectFolderNeedsEvidence(folder: String, evidence: String, tier: ReclaimTier) {
        let project = "/Users/tester/Projects/thing"
        let bare = QuickReclaimScanner.scan(
            tree: makeTree(files: ["\(project)/\(folder)/out.bin"]), home: "/Users/tester"
        )
        #expect(bare.items.isEmpty)

        let real = QuickReclaimScanner.scan(
            tree: makeTree(files: ["\(project)/\(folder)/out.bin", "\(project)/\(evidence)"]), home: "/Users/tester"
        )
        #expect(real.items.map(\.path) == ["\(project)/\(folder)"])
        #expect(real.items.first?.tier == tier)
    }

    @Test("a folder named like a project file proves nothing")
    func folderIsNotEvidence() {
        let project = "/Users/tester/Projects/thing"
        let report = QuickReclaimScanner.scan(tree: makeTree(files: [
            "\(project)/node_modules/a.js", "\(project)/package.json/notes.txt",
            "\(project)/build/release.sh", "\(project)/Makefile/notes.txt",
        ]), home: "/Users/tester")
        #expect(report.items.isEmpty)
    }

    @Test("finds projects on other disks")
    func externalDiskProjects() {
        let tree = makeTree(root: "/Volumes/Work", files: ["site/node_modules/a.js", "site/package.json"])
        let report = QuickReclaimScanner.scan(tree: tree, home: "/Users/tester")
        #expect(report.items.map(\.path) == ["/Volumes/Work/site/node_modules"])
    }

    @Test("offers the caches inside the shared cache folder, never the folder itself")
    func sharedCacheFolder() {
        let report = QuickReclaimScanner.scan(
            tree: makeTree(files: ["/Library/Caches/com.example/blob"]), home: "/Users/tester"
        )
        #expect(report.items.map(\.path) == ["/Library/Caches/com.example"])
    }

    @Test("keeps every item, and the headline counts only what comes back by itself")
    func headlineAndTotals() {
        let home = "/Users/tester"
        var files = (0..<60).map { "\(home)/Library/Caches/app\($0)/blob" }
        files.append("\(home)/Downloads/Tool.dmg")
        let report = QuickReclaimScanner.scan(tree: makeTree(files: files, bytes: 2_000_000), home: home)
        #expect(report.items.count == 61)
        #expect(report.headline.count == 60)
        #expect(report.headline.bytes == 120_000_000)
        #expect(report.headline.reviewCount == 1)

        let reviewOnly = QuickReclaimReport(items: report.reviewItems)
        #expect(reviewOnly.headline.title == ReclaimTier.reviewFirst.title)
        #expect(reviewOnly.headline.bytes == 2_000_000)
        #expect(reviewOnly.headline.reviewCount == 0)
    }

    @Test("the one-drag purgeable bundle leaves out everything that needs a look first")
    func purgeableBundle() {
        let names = Set(CleanableCacheCatalog.purgeable.map { ($0.path as NSString).lastPathComponent })
        #expect(names.isDisjoint(with: ["Archives", ".Trash", "Logs"]))
        #expect(!CleanableCacheCatalog.purgeable.contains { ProtectedPaths.isProtected($0.path) })
        #expect(names.contains("DerivedData"))
    }
}
