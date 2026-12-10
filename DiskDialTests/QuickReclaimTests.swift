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
        let nodeModules = tree.addNode(name: "node_modules", parent: web, size: 0, isDirectory: true)
        let nested = tree.addNode(name: "node_modules", parent: nodeModules, size: 0, isDirectory: true)
        tree.addNode(name: "pkg.js", parent: nested, size: 800_000_000, isDirectory: false)

        // ~/Projects/rust/target (400 MB) with sibling Cargo.toml -> matched
        let rust = tree.addNode(name: "rust", parent: projects, size: 0, isDirectory: true)
        tree.addNode(name: "Cargo.toml", parent: rust, size: 1_000, isDirectory: false)
        let target = tree.addNode(name: "target", parent: rust, size: 0, isDirectory: true)
        tree.addNode(name: "bin", parent: target, size: 400_000_000, isDirectory: false)

        // ~/Projects/swiftapp/build (300 MB) with sibling Package.swift -> matched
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
        #expect(regenPaths.contains("\(home)/Projects/swiftapp/build"))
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
}
