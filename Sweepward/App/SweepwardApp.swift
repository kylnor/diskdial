import SwiftUI


@main
struct SweepwardApp: App {
    @AppStorage("fda_show_prompt_at_startup") private var showPromptAtStartup = false
    @State private var hasCheckedFullDiskAccess = false



    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .onAppear {
                    checkFullDiskAccessAtStartup()
                    #if DEBUG
                    DevelopmentCapture.scheduleIfRequested()
                    #endif
                }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.presented)
        .commands {
            ToolbarCommands()
            TextSizeCommands()
            CommandGroup(after: .toolbar) {
                Divider()
                Menu("Columns") {
                    FileListColumnToggles()
                }
                Divider()
            }

        }

        Settings {
            SettingsView()
        }
    }

    private func checkFullDiskAccessAtStartup() {
        guard !ScanAccess.isSandboxed else { return }
        guard !hasCheckedFullDiskAccess else { return }
        hasCheckedFullDiskAccess = true

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.5))

            guard showPromptAtStartup else { return }
            FullDiskAccess.promptIfNotGranted(
                title: String(localized: "Full Disk Access Required"),
                message: String(localized: "Sweepward needs Full Disk Access to analyze all files and folders on your system. You can grant this permission in System Settings > Privacy & Security > Full Disk Access.")
            )
        }
    }
}

private struct TextSizeCommands: Commands {
    @AppStorage(ListScale.defaultsKey) private var level = ListScale.defaultLevel

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Divider()
            Button("Make Text Bigger") { level = ListScale(level: level + 1).level }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(level >= ListScale.fontSizes.count - 1)
            Button("Make Text Smaller") { level = ListScale(level: level - 1).level }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(level <= 0)
            Button("Actual Size") { level = ListScale.defaultLevel }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(level == ListScale.defaultLevel)
        }
    }
}
