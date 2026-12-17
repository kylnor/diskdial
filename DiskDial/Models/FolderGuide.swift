import AppKit

/// What the folders on a Mac are for, in plain words.
///
/// It only explains. Cleanup never reads it, so an entry here cannot put a folder on the Safe to clear list.
/// `entry` names an exact path or the items directly inside one. `inherited` is the weaker answer for what sits deeper.
struct FolderGuide: Sendable {
    /// Names whose presence says what a folder is. The caller reports which of them the folder holds.
    static let projectMarkers: Set<String> = [
        ".git", "package.json", "Cargo.toml", "Package.swift", "pyproject.toml", "go.mod",
    ]
    static let appMarker = "Contents"
    static let markers = projectMarkers.union([appMarker])

    static let personalNote = String(localized: "These can be your own files. Nothing recreates them.")

    private let home: String
    private let appNames: AppNames
    private let exact: [String: KnownPathEntry]

    /// Nil for another computer or platform: the rules describe the folders of this Mac.
    init?(context: PathContext, appNames: AppNames = .shared) {
        guard context.platform == .macOS, !context.isRemote, let home = context.home else { return nil }
        self.home = Self.canonical(home)
        self.appNames = appNames
        exact = Self.exactEntries(home: self.home)
    }

    /// `contents` is the subset of `markers` found directly inside the folder.
    func entry(at path: String, isDirectory: Bool, contents: Set<String> = []) -> KnownPathEntry? {
        guard path.hasPrefix("/") else { return nil }
        let path = Self.canonical(path)
        if let entry = exact[path.lowercased()] { return entry }
        let name = (path as NSString).lastPathComponent
        return bundle(path: path, name: name, isDirectory: isDirectory, contents: contents)
            ?? child(path: path, name: name, isDirectory: isDirectory)
            ?? project(path: path, isDirectory: isDirectory, contents: contents)
    }

    /// What an item belongs to, for items that have no entry of their own: an app, or a folder in a Library.
    func inherited(at path: String) -> KnownPathEntry? {
        guard path.hasPrefix("/") else { return nil }
        let parts = Self.canonical(path).split(separator: "/").map(String.init)
        if let index = parts.firstIndex(of: Self.appMarker), index > 0, parts[index - 1].lowercased().hasSuffix(".app") {
            return parts[0] == "System" ? Entry.macOS : Entry.partOfApp((parts[index - 1] as NSString).deletingPathExtension)
        }
        for root in [home + "/Library", "/Library"] {
            let depth = root.split(separator: "/").count
            guard parts.count > depth + 1,
                  "/" + parts.prefix(depth).joined(separator: "/").lowercased() == root.lowercased() else { continue }
            let area = parts[depth].lowercased()
            if area == "application support" || area.hasSuffix("containers"), parts.count > depth + 2 {
                let owner = appName(area == "application support" ? parts[depth + 1] : Self.containerOwner(parts[depth + 1]))
                return root == "/Library" ? Entry.partOfSharedAppData(owner) : Entry.partOfAppData(owner)
            }
            return exact[(root + "/" + area).lowercased()] ?? (root == "/Library" ? Entry.sharedSupport : Entry.libraryData)
        }
        return nil
    }

    /// Whether the path is somewhere people keep their own work: a home folder without its Library, or another disk.
    func isPersonal(_ path: String) -> Bool {
        let parts = Self.canonical(path).lowercased().split(separator: "/").map(String.init)
        if parts.count > 2, parts[0] == "volumes" { return true }
        let home = home.lowercased().split(separator: "/").map(String.init)
        let inside = parts.count > home.count && Array(parts.prefix(home.count)) == home
            ? parts.dropFirst(home.count) : (parts.first == "users" ? parts.dropFirst(2) : [])
        return !inside.isEmpty && inside.first != "library"
    }

    /// One spelling for a folder macOS shows in two places.
    private static func canonical(_ path: String) -> String {
        var path = "/" + path.split(separator: "/").joined(separator: "/")
        let data = "/System/Volumes/Data/"
        if path.hasPrefix(data) { path = "/" + path.dropFirst(data.count) }
        for link in ["/etc", "/tmp", "/var"] where path == link || path.hasPrefix(link + "/") {
            path = "/private" + path
        }
        return path
    }

    // MARK: Rules for what sits directly inside a folder

    private func child(path: String, name: String, isDirectory: Bool) -> KnownPathEntry? {
        let parent = ((path as NSString).deletingLastPathComponent).lowercased()
        let lower = path.lowercased()
        let home = home.lowercased()
        let library = home + "/library"

        switch parent {
        case "/":
            return name.hasPrefix(".") ? Entry.diskWorkingFiles : nil
        case "/users":
            return isDirectory ? Entry.otherAccount : nil
        case "/volumes":
            return Entry.disk
        case "/applications", home + "/applications":
            return isDirectory ? Entry.appFolder : nil
        case "/library":
            return Entry.sharedSupport
        case "/library/application support":
            return Entry.sharedAppData(appName(name))
        case home:
            return name.hasPrefix(".") ? Entry.hiddenSettings(name, isDirectory: isDirectory) : nil
        case library:
            return Entry.libraryData
        case library + "/application support":
            return Entry.appData(appName(name))
        case library + "/containers", library + "/daemon containers", library + "/group containers":
            return Entry.appData(appName(Self.containerOwner(name)))
        case library + "/caches":
            return Entry.appCache(appName(name))
        case library + "/preferences":
            return Entry.appSettings(appName((name as NSString).deletingPathExtension))
        case library + "/mobile documents":
            let owner = name.replacingOccurrences(of: "~", with: ".")
            if owner == "com.apple.CloudDocs" { return Entry.cloudDrive }
            return Entry.cloudAppFiles(appName(Self.containerOwner(owner)))
        case library + "/cloudstorage":
            return Entry.cloudStorage
        default:
            break
        }

        // These hold one kind of thing all the way down.
        if ["/system/", "/usr/", "/bin/", "/sbin/", "/private/etc/"].contains(where: lower.hasPrefix), !lower.hasPrefix("/usr/local/") {
            return Entry.macOS
        }
        if lower.hasPrefix("/usr/local/") || lower.hasPrefix("/opt/") { return Entry.addedSoftware }
        // Each user gets a folder two levels down. What is inside that belongs to apps and says nothing by its path.
        if lower.hasPrefix("/private/var/folders/") {
            return path.split(separator: "/").count <= 6 ? Entry.temporaryFolders : nil
        }
        if parent == "/private/var" || parent == "/private" { return Entry.serviceFiles }
        return nil
    }

    private static let libraryFormats: Set<String> = [
        "photoslibrary", "tvlibrary", "musiclibrary", "imovielibrary", "fcpbundle", "logicx", "band",
    ]

    /// Folders that Finder shows as one item.
    private func bundle(path: String, name: String, isDirectory: Bool, contents: Set<String>) -> KnownPathEntry? {
        guard isDirectory else { return nil }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "photoslibrary" { return Entry.photosLibrary }
        if Self.libraryFormats.contains(ext) { return Entry.mediaLibrary }
        // A folder can be named after a .app web address. Only a real app holds "Contents".
        guard ext == "app", contents.contains(Self.appMarker) else { return nil }
        return path.lowercased().hasPrefix("/system/") ? Entry.includedApp : Entry.app
    }

    private func project(path: String, isDirectory: Bool, contents: Set<String>) -> KnownPathEntry? {
        guard isDirectory, isPersonal(path), !contents.isDisjoint(with: Self.projectMarkers) else { return nil }
        return Entry.project
    }

    /// "ABCDE12345.group.com.example.app" belongs to "com.example.app".
    private static func containerOwner(_ name: String) -> String {
        var parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if let team = parts.first, parts.count > 1, team.count == 10,
           team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            parts.removeFirst()
        }
        if parts.count > 1, ["group", "iCloud"].contains(parts[0]) { parts.removeFirst() }
        return parts.joined(separator: ".")
    }

    private func appName(_ name: String) -> String { appNames.name(for: name) }

    // MARK: Exact folders

    private static func exactEntries(home: String) -> [String: KnownPathEntry] {
        let library = home + "/Library"
        let rules: [(String, KnownPathEntry)] = [
            ("/", Entry.mixed(String(localized: "The top level of this disk: macOS, your apps and every user's files."))),
            ("/Applications", Entry.mixed(String(localized: "Apps that everyone on this Mac can use."))),
            ("/Library", Entry.mixed(String(localized: "Settings, fonts and support files shared by everyone on this Mac."))),
            ("/Users", Entry.mixed(String(localized: "A home folder for each person who uses this Mac."))),
            ("/Users/Shared", Entry.personal(String(localized: "Files that everyone on this Mac can open."))),
            ("/Volumes", Entry.mixed(String(localized: "Disks and disk images connected to this Mac."))),
            ("/System", Entry.system(String(localized: "macOS itself."))),
            ("/System/Applications", Entry.system(String(localized: "The apps that come with macOS."))),
            ("/System/Volumes", Entry.system(String(localized: "The hidden volumes macOS splits this disk into."))),
            ("/System/Volumes/Data", Entry.mixed(String(localized: "Everything on this disk that can change: your files, apps and settings."))),
            ("/usr", Entry.commandLine), ("/bin", Entry.commandLine), ("/sbin", Entry.commandLine),
            ("/usr/local", Entry.addedTools),
            ("/opt", Entry.addedTools),
            ("/opt/homebrew", Entry.software(String(localized: "Command-line tools and apps installed with Homebrew."), "Homebrew")),
            ("/dev", Entry.system(String(localized: "Connections to devices. These are not real files."))),
            ("/cores", Entry.system(String(localized: "Where macOS saves crash records for developers."))),
            ("/private", Entry.system(String(localized: "Working files macOS needs while it runs."))),
            ("/private/etc", Entry.system(String(localized: "Settings for macOS and its services."))),
            ("/private/tmp", Entry.managed(String(localized: "Temporary files. macOS clears them out by itself."))),
            ("/private/var", Entry.system(String(localized: "Logs, databases and temporary files that macOS writes."))),
            ("/private/var/db", Entry.managed(String(localized: "Databases that macOS keeps about this Mac."))),
            ("/private/var/folders", Entry.temporaryFolders),
            ("/private/var/log", Entry.logs),
            ("/private/var/vm", Entry.managed(String(localized: "Overflow memory. macOS writes here when the built-in memory is full or your Mac sleeps."))),

            ("/Library/Application Support", Entry.support(String(localized: "Data that apps share between everyone on this Mac."))),
            ("/Library/Apple", Entry.macOS),
            ("/Library/Audio", Entry.support(String(localized: "Audio plug-ins, presets and loops."))),
            ("/Library/Developer", Entry.developer),
            ("/Library/Extensions", Entry.support(String(localized: "Drivers that let macOS work with extra hardware or software."))),
            ("/Library/Fonts", Entry.fonts),
            ("/Library/LaunchAgents", Entry.backgroundServices),
            ("/Library/LaunchDaemons", Entry.backgroundServices),
            ("/Library/Logs", Entry.logs),
            ("/Library/Preferences", Entry.support(String(localized: "Settings that apply to everyone on this Mac."))),
            ("/Library/Printers", Entry.support(String(localized: "Printer drivers."))),
            ("/Library/Updates", Entry.managed(String(localized: "macOS updates waiting to be installed."))),

            (home, Entry.mixed(String(localized: "Your home folder: your files, settings and app data."))),
            (home + "/Applications", Entry.mixed(String(localized: "Apps that only you can use."))),
            (home + "/Desktop", Entry.personal(String(localized: "Everything on your desktop."))),
            (home + "/Documents", Entry.personal(String(localized: "Files that you or your apps saved here."))),
            (home + "/Downloads", Entry.personal(String(localized: "Files you downloaded. Old installers and archives tend to pile up here."))),
            (home + "/Movies", Entry.personal(String(localized: "Videos, and the libraries of apps like TV, iMovie and Final Cut Pro."))),
            (home + "/Music", Entry.personal(String(localized: "Music, and the libraries of apps like Music, GarageBand and Logic Pro."))),
            (home + "/Pictures", Entry.personal(String(localized: "Pictures, including your Photos library."))),
            (home + "/Public", Entry.personal(String(localized: "Files you share with others on your network."))),
            (home + "/.ssh", Entry.keys(String(localized: "Keys and settings for connecting to other computers."))),
            (home + "/.config", Entry.settings(String(localized: "Settings for command-line tools and some apps."))),
            (home + "/.local", Entry.settings(String(localized: "Programs and data that command-line tools installed for you."))),
            (home + "/.cache", Entry.cache(String(localized: "Working files that help command-line tools run faster."))),

            (library, Entry.mixed(String(localized: "Settings, data and caches that macOS and your apps keep for you."))),
            (library + "/Application Support", Entry.settings(String(localized: "Where apps keep their data. Each folder usually belongs to one app."))),
            (library + "/CloudStorage", Entry.cloudStorage),
            (library + "/Containers", Entry.settings(String(localized: "A private storage area for each app."))),
            (library + "/Developer", Entry.developer),
            (library + "/Fonts", Entry.fonts),
            (library + "/Group Containers", Entry.settings(String(localized: "Storage shared between apps from the same developer."))),
            (library + "/HTTPStorages", Entry.websiteData),
            (library + "/Keychains", Entry.keys(String(localized: "Your saved passwords and keys."))),
            (library + "/LaunchAgents", Entry.backgroundServices),
            (library + "/Messages", Entry.personal(String(localized: "Your messages and their attachments."))),
            (library + "/Metadata", Entry.managed(String(localized: "The index that makes searching your Mac fast."))),
            (library + "/Mobile Documents", Entry.cloud(String(localized: "Files stored in iCloud, by you and by your apps."))),
            (library + "/Preferences", Entry.settings(String(localized: "Settings for macOS and your apps."))),
            (library + "/Safari", Entry.settings(String(localized: "Your bookmarks, history and Safari settings."))),
            (library + "/WebKit", Entry.websiteData),
        ]
        return Dictionary(rules.map { ($0.0.lowercased(), $0.1) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Entries

    private enum Entry {
        private static func make(
            _ explanation: String, _ creator: String, _ note: String, _ impact: DeletionImpact, byName: Bool = false
        ) -> KnownPathEntry {
            KnownPathEntry(name: "", explanation: explanation, creator: creator,
                           regenerates: impact == .usuallyRecreated, deletionNote: note, impact: impact, matchedByName: byName)
        }

        private static let apps = String(localized: "Applications")
        private static let notAvailable = String(localized: "Not available")

        static func system(_ text: String) -> KnownPathEntry {
            make(text, "macOS", String(localized: "It is part of macOS. Removing it could stop your Mac from working."), .systemManaged)
        }
        static func managed(_ text: String) -> KnownPathEntry {
            make(text, "macOS", String(localized: "macOS looks after this by itself. Removing it by hand can cause problems."), .systemManaged)
        }
        static func mixed(_ text: String) -> KnownPathEntry {
            make(text, notAvailable, String(localized: "It holds many different things. Open it and decide about each one."), .mayContainUserData)
        }
        static func personal(_ text: String) -> KnownPathEntry {
            make(text, notAvailable, FolderGuide.personalNote, .mayContainUserData)
        }
        static func cloud(_ text: String) -> KnownPathEntry {
            make(text, notAvailable, String(localized: "Deleting files here can also delete them from the cloud and your other devices."), .mayContainUserData)
        }
        static func settings(_ text: String, _ creator: String = apps, byName: Bool = false) -> KnownPathEntry {
            make(text, creator, String(localized: "The app would lose its settings and anything it stores only here."), .mayContainUserData, byName: byName)
        }
        static func support(_ text: String, _ creator: String = apps) -> KnownPathEntry {
            make(text, creator, String(localized: "Apps that rely on these files may stop working properly."), .installedSoftware)
        }
        static func software(_ text: String, _ creator: String = apps) -> KnownPathEntry {
            make(text, creator, String(localized: "The software would stop working until you install it again."), .installedSoftware)
        }
        static func keys(_ text: String) -> KnownPathEntry {
            make(text, notAvailable, String(localized: "You could lose access to accounts or computers that rely on these keys."), .mayContainUserData)
        }
        static func cache(_ text: String, _ creator: String = apps) -> KnownPathEntry {
            make(text, creator, String(localized: "Applications commonly rebuild caches, which can require downloads or temporarily slower startup. A path alone cannot confirm every file's purpose."), .usuallyRecreated)
        }

        static let macOS = system(String(localized: "Part of macOS."))
        static let includedApp = system(String(localized: "An app that comes with macOS."))
        static let commandLine = system(String(localized: "Command-line tools that macOS depends on."))
        static let diskWorkingFiles = managed(String(localized: "Working files that macOS keeps for this disk."))
        static let serviceFiles = managed(String(localized: "Working files for macOS or one of its services."))
        static let temporaryFolders = managed(String(localized: "Temporary files and caches that apps use while they run."))
        static let logs = managed(String(localized: "Records of what macOS and its services have been doing."))
        static let otherAccount = mixed(String(localized: "The home folder of another user on this Mac."))
        static let disk = mixed(String(localized: "A disk or disk image connected to this Mac."))
        static let app = software(String(localized: "An app. Its settings and data are usually kept in your Library."))
        static let appFolder = software(String(localized: "A folder that belongs to your installed apps."))
        static let addedTools = software(String(localized: "Command-line tools and other software added to this Mac."))
        static let addedSoftware = software(String(localized: "Part of software that was added to this Mac."))
        static let sharedSupport = support(String(localized: "Support files shared by apps on this Mac."))
        static let backgroundServices = support(String(localized: "Instructions that start background services."))
        static let fonts = support(String(localized: "Fonts installed on this Mac."))
        static let developer = support(String(localized: "Files for Xcode and other developer tools."), "Xcode")
        static let libraryData = settings(String(localized: "Data that macOS or an app keeps in your Library."))
        static let websiteData = settings(String(localized: "Website data that Safari and other apps keep."))
        static let cloudDrive = cloud(String(localized: "Your files in iCloud Drive."))
        static let cloudStorage = cloud(String(localized: "Files from cloud services such as Dropbox, Google Drive and OneDrive."))
        static let photosLibrary = personal(String(localized: "A Photos library: your pictures, videos and the edits you made."))
        static let mediaLibrary = personal(String(localized: "A library or project that one app keeps as a single item."))

        static let project = make(
            String(localized: "A code project, recognized by the files in it."), notAvailable,
            String(localized: "Work that isn't saved anywhere else would be lost."), .mayContainUserData, byName: true
        )

        static func appData(_ app: String) -> KnownPathEntry {
            settings(String(localized: "Settings and data saved by \(app)."), app)
        }
        static func sharedAppData(_ app: String) -> KnownPathEntry {
            support(String(localized: "Settings and data saved by \(app)."), app)
        }
        static func appSettings(_ app: String) -> KnownPathEntry {
            settings(String(localized: "Settings for \(app)."), app)
        }
        static func appCache(_ app: String) -> KnownPathEntry {
            cache(String(localized: "A cache kept by \(app)."), app)
        }
        static func partOfAppData(_ app: String) -> KnownPathEntry {
            settings(String(localized: "Part of the data saved by \(app)."), app)
        }
        static func partOfSharedAppData(_ app: String) -> KnownPathEntry {
            support(String(localized: "Part of the data saved by \(app)."), app)
        }
        static func partOfApp(_ app: String) -> KnownPathEntry {
            software(String(localized: "Part of the app \(app)."), app)
        }
        static func cloudAppFiles(_ app: String) -> KnownPathEntry {
            cloud(String(localized: "Files that \(app) keeps in iCloud."))
        }
        static func hiddenSettings(_ name: String, isDirectory: Bool) -> KnownPathEntry {
            guard isDirectory else {
                return settings(String(localized: "A hidden settings file, often for a command-line tool."), notAvailable, byName: true)
            }
            let tool = String(name.drop { $0 == "." })
            return settings(String(localized: "A hidden folder with settings or data for \(tool)."), tool, byName: true)
        }
    }
}

/// Turns the identifier an app signs its folders with into the name people know it by.
final class AppNames: Sendable {
    static let shared = AppNames { identifier in
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return nil }
        return url.deletingPathExtension().lastPathComponent
    }

    private let lookup: @Sendable (String) -> String?
    private let cache = Mutex<[String: String]>([:])

    init(lookup: @escaping @Sendable (String) -> String?) { self.lookup = lookup }

    /// The app's name, or the text unchanged when it is not an identifier or the app is not installed.
    func name(for text: String) -> String {
        guard text.split(separator: ".").count >= 3, !text.contains(" ") else { return text }
        if let known = cache.withLock({ $0[text] }) { return known }
        let name = lookup(text) ?? text
        cache.withLock { $0[text] = name }
        return name
    }
}
