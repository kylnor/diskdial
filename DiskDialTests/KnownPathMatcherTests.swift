import Foundation
import Testing
@testable import DiskDial

@Suite("Known locations and conservative path matching")
struct KnownPathMatcherTests {
    let mac = PathContext(platform: .macOS, home: UserHome.path, isRemote: false, caseSensitive: false)
    let linux = PathContext(platform: .linux, home: "/home/remote", isRemote: true)

    @Test("every existing cache-catalog entry is recognized without a duplicate path table")
    func catalogReuse() {
        for location in CleanableCacheCatalog.locations {
            let match = KnownPathMatcher.match(path: location.path, context: mac)
            #expect(match?.confidence == .known, "\(location.path)")
            #expect(match?.name == location.name)
        }
    }
    @Test("generic names in user projects are not system cache paths")
    func genericNames() {
        for path in ["~/Documents/cache", "~/Documents/Project/caches", "~/Desktop/logs", "~/Downloads/tmp", "~/Documents/Library/Caches", "~/node_modules_backup", "~/Documents/my.build.notes", "~/project/dist", "~/project/target"] {
            #expect(KnownPathMatcher.match(path: path, context: mac) == nil, "\(path)")
        }
    }
    @Test("anchoring, case, tilde and longest-match rules")
    func normalization() {
        #expect(KnownPathMatcher.match(path: "~/LIBRARY/CACHES/PIP/", context: mac)?.name == String(localized: "pip Cache"))
        #expect(KnownPathMatcher.match(path: "~/Library/Caches/com.example.App", context: mac)?.name == String(localized: "Application caches"))
        #expect(KnownPathMatcher.match(path: "~/Library/Caches", context: mac) != nil)
        #expect(KnownPathMatcher.match(path: "~/Library/Caches_backup", context: mac) == nil)
        #expect(KnownPathMatcher.match(path: "~/Library/../Documents", context: mac) == nil)
        var caseSensitive = mac; caseSensitive.caseSensitive = true
        #expect(KnownPathMatcher.match(path: "~/LIBRARY/CACHES", context: caseSensitive) == nil)
    }
    @Test("distinctive project names are labeled as name matches; target needs an observed Cargo manifest")
    func projectNames() {
        for path in ["~/Projects/App/node_modules", "~/Projects/App/.build", "~/Projects/App/node_modules/library/index.js", "/node_modules"] {
            #expect(KnownPathMatcher.match(path: path, context: mac)?.matchedByName == true)
        }
        var cargo = mac; cargo.projectMarkers = ["Cargo.toml"]
        #expect(KnownPathMatcher.match(path: "~/Projects/Rust/target", context: cargo)?.matchedByName == true)
    }
    @Test("a tool folder inside installed software is never called recreatable")
    func installedSoftware() {
        for path in ["/Applications/Asana.app/Contents/node_modules", "~/Applications/X.app/Contents/node_modules/a.js", "/opt/homebrew/lib/node_modules", "/usr/local/lib/node_modules/npm", "/Volumes/Clone/opt/mycli/node_modules"] {
            #expect(KnownPathMatcher.match(path: path, context: mac) == nil, "\(path)")
        }
        #expect(KnownPathMatcher.match(path: "~/Projects/mysite.app/node_modules", context: mac) != nil)
        #expect(KnownPathMatcher.match(path: "/Volumes/Work/site/node_modules", context: mac) != nil)
        #expect(KnownPathMatcher.match(path: "~/Projects/ruby/.bundle/node_modules", context: mac) != nil)
        #expect(KnownPathMatcher.match(path: "/usr/lib/node_modules", context: linux) == nil)
    }
    @Test("remote context uses the remote home and actual platform, never the local home")
    func remoteContext() {
        #expect(KnownPathMatcher.match(path: "/home/remote/.cache/pip", context: linux)?.creator == "pip")
        #expect(KnownPathMatcher.match(path: "/home/remote/.CACHE/pip", context: linux) == nil)
        #expect(KnownPathMatcher.match(path: "/var/lib/docker", context: linux)?.impact == .mayContainUserData)
        #expect(KnownPathMatcher.match(path: "/var/lib/docker", context: mac) == nil)
        #expect(KnownPathMatcher.match(path: "~/.cache", context: mac) == nil)
        let remoteMac = PathContext(platform: .macOS, home: "/Users/remote", isRemote: true)
        #expect(KnownPathMatcher.match(path: "/Users/remote/Library/Caches/pip", context: remoteMac) != nil)
        let unknown = PathContext(platform: .unknown, home: nil, isRemote: true)
        #expect(KnownPathMatcher.match(path: "/var/lib/docker", context: unknown) == nil)
    }
    @Test("recognized backups, archives and Docker storage never receive a regenerates guarantee")
    func userData() {
        for path in ["~/Library/Application Support/MobileSync/Backup", "~/Library/Developer/Xcode/Archives", "~/Library/Containers/com.docker.docker"] {
            let entry = KnownPathMatcher.match(path: path, context: mac)
            #expect(entry?.impact == .mayContainUserData)
            #expect(entry?.regenerates == false)
        }
    }
}
