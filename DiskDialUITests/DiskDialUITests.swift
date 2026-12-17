import XCTest

final class DiskDialUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testWelcomeAndSSHConnectionForm() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fda_show_prompt_at_startup", "NO"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room."].waitForExistence(timeout: 20))
        capture(app, name: "DiskDial-Welcome")
        app.buttons["Connect over SSH…"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["Connect over SSH"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["SSH host"].exists)
        capture(app, name: "DiskDial-SSH-Connection")
        app.buttons["Cancel"].click()
        XCTAssertTrue(app.staticTexts["Make room."].exists)
    }

    @MainActor
    func testLocalFolderScan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DiskDial-UI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        try Data(count: 2_000_000).write(to: root.appendingPathComponent("Archive/project.bin"))
        try Data(count: 600_000).write(to: root.appendingPathComponent("download.bin"))
        defer { try? FileManager.default.removeItem(at: root) }
        let app = XCUIApplication()
        app.launchArguments = ["--scan-path", root.path, "-fda_show_prompt_at_startup", "NO"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Archive"].firstMatch.waitForExistence(timeout: 25))
        XCTAssertTrue(app.staticTexts["download.bin"].firstMatch.waitForExistence(timeout: 10))
        capture(app, name: "DiskDial-Local-Scan")
    }

    @MainActor
    func testWhatIsThisDoesNotSelectOrCollect() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DiskDial-Explain-UI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        try Data(count: 8_192).write(to: root.appendingPathComponent("Archive/tomato-1.jpg"))
        try Data(count: 8_192).write(to: root.appendingPathComponent("Archive/tomato-2.jpg"))
        try Data(count: 4_096).write(to: root.appendingPathComponent("download.bin"))
        defer { try? FileManager.default.removeItem(at: root) }
        let app = XCUIApplication()
        app.launchArguments = ["--scan-path", root.path, "-fda_show_prompt_at_startup", "NO"]
        app.launch()
        let row = app.descendants(matching: .any).matching(identifier: "item-row-Archive").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 25))
        let sibling = app.descendants(matching: .any).matching(identifier: "item-row-download.bin").firstMatch
        XCTAssertTrue(sibling.waitForExistence(timeout: 10))
        let button = row.buttons["whatIsThisButton"]
        XCTAssertTrue(button.exists)
        let details = app.descendants(matching: .any).matching(identifier: "detailsDrawer").firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        XCTAssertFalse(row.isSelected)
        button.click()
        XCTAssertTrue(app.staticTexts["What is this?"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Newest file change"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Latest recorded open"].exists)
        XCTAssertTrue(app.staticTexts["Latest recorded open"].isHittable, "Activity should be visible without scrolling past a compressed popover")
        capture(app, name: "DiskDial-What-Is-This")
        app.buttons["Close explanation"].click()
        XCTAssertFalse(row.isSelected, "Explanation must not change row selection")
        XCTAssertTrue(app.staticTexts["Drop files to collect"].exists, "Collector must stay empty")
        XCTAssertTrue(row.exists, "Explanation must leave the original folder row in the list")
        XCTAssertTrue(sibling.exists, "Explanation must not navigate away from the sibling file")
    }

    @MainActor
    func testSSHScanAndCleanupReviewRequiresHost() throws {
        let env = ProcessInfo.processInfo.environment
        guard let sshHost = env["DISKDIAL_TEST_SSH_HOST"], !sshHost.isEmpty,
              let sshRoot = env["DISKDIAL_TEST_SSH_ROOT"], !sshRoot.isEmpty else {
            throw XCTSkip("Set DISKDIAL_TEST_SSH_HOST and DISKDIAL_TEST_SSH_ROOT to run the disposable SSH fixture UI test.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--ssh-host", sshHost, "--ssh-root", sshRoot,
                               "-fda_show_prompt_at_startup", "NO"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Archives"].firstMatch.waitForExistence(timeout: 40))
        XCTAssertTrue(app.buttons["Review Selected"].exists)
        capture(app, name: "DiskDial-SSH-Scan")
        app.staticTexts["Downloads"].firstMatch.click()
        app.buttons["Review Selected"].click()
        app.buttons["Review Cleanup…"].click()
        XCTAssertTrue(app.staticTexts["Delete selected items on \(sshHost)?"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Permanently Delete"].isEnabled)
        capture(app, name: "DiskDial-Remote-Cleanup-Review")
        app.buttons["Cancel"].click()
        XCTAssertTrue(app.staticTexts["Archives"].firstMatch.exists)
    }
}
