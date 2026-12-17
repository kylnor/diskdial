import AppKit
import QuickLook
import QuickLookUI
import SwiftUI

extension DiskAnalysisView {
    func handleKey(_ event: NSEvent) -> NSEvent? {
        guard !event.isARepeat || isRepeatable(event) else { return event }
        // A sheet's own keys must not move or collect anything in the list behind it.
        if event.window?.isSheet == true { return event }
        if event.window?.firstResponder is NSTextView { return event }
        let inPreviewPanel = event.window is QLPreviewPanel
        if inPreviewPanel, !keyMatchesQuickLook(event) { return event }
        guard let match = keyBindings.match(event, includingSystemHandled: inPreviewPanel) else {
            return event
        }
        perform(match)
        return nil
    }

    func performShortcut(_ action: KeyAction) {
        let isRepeat = NSApp.currentEvent?.type == .keyDown && NSApp.currentEvent?.isARepeat == true
        guard !isRepeat || action == .moveDown || action == .moveUp else { return }
        perform(KeyBindingStore.Match(action: action, extendsSelection: false))
    }

    private func isRepeatable(_ event: NSEvent) -> Bool {
        guard let match = keyBindings.match(event) else { return false }
        return match.action == .moveDown || match.action == .moveUp
    }

    private func keyMatchesQuickLook(_ event: NSEvent) -> Bool {
        keyBindings.match(event)?.action == .quickLook
    }

    private func perform(_ match: KeyBindingStore.Match) {
        switch match.action {
        case .moveDown:
            moveFocus(by: 1, extending: match.extendsSelection)
        case .moveUp:
            moveFocus(by: -1, extending: match.extendsSelection)
        case .openSelected:
            openFocusedItem()
        case .enclosingFolder:
            goBack()
        case .addToCollector:
            collectSelection()
        case .quickLook:
            toggleQuickLook()
        case .showInFinder:
            showSelectionInFinder()
        case .selectAll:
            selectAllItems()
        }
    }

    private var focusedItem: FolderItem? {
        let items = visibleItems
        if let anchor = selectionAnchor, let item = items.first(where: { $0.path == anchor }) {
            return item
        }
        return items.first { selectedPaths.contains($0.path) }
    }

    private func moveFocus(by offset: Int, extending: Bool) {
        let items = visibleItems
        guard !items.isEmpty else { return }
        let currentIndex = focusedItem.flatMap { item in items.firstIndex { $0.path == item.path } }
        let nextIndex: Int
        if let currentIndex {
            nextIndex = min(max(currentIndex + offset, 0), items.count - 1)
        } else {
            nextIndex = offset > 0 ? 0 : items.count - 1
        }
        let next = items[nextIndex]
        let selectable = !next.path.hasPrefix("::")
        if extending, selectable {
            selectedPaths.insert(next.path)
            if let current = focusedItem, !current.path.hasPrefix("::") {
                selectedPaths.insert(current.path)
            }
        } else {
            selectedPaths = selectable ? [next.path] : []
        }
        selectionAnchor = next.path
        if quickLookURL != nil, selectable {
            quickLookURL = URL(fileURLWithPath: next.path)
        }
    }

    private func openFocusedItem() {
        guard let item = focusedItem else { return }
        if isSearchActive {
            openSearchResult(item)
        } else if item.isDirectory {
            navigateToFolder(item)
        } else {
            quickLook(item)
        }
    }

    private func collectSelection() {
        let items = visibleItems
        var files = items.filter { selectedPaths.contains($0.path) }.map(CollectedFile.init)
        if files.isEmpty, let item = focusedItem {
            files = [CollectedFile(item)]
        }
        guard !files.isEmpty else { return }
        let nextAnchor = nextFocus(after: files.map(\.path), in: items)
        guard collect(files) else { return }
        selectionAnchor = nextAnchor
        if let nextAnchor, !nextAnchor.hasPrefix("::") {
            selectedPaths = [nextAnchor]
        }
    }

    private func nextFocus(after removed: [String], in items: [FolderItem]) -> String? {
        let removedSet = Set(removed)
        guard let lastIndex = items.lastIndex(where: { removedSet.contains($0.path) }) else {
            return nil
        }
        if let after = items[lastIndex...].first(where: { !removedSet.contains($0.path) }) {
            return after.path
        }
        return items[..<lastIndex].last { !removedSet.contains($0.path) }?.path
    }

    private func toggleQuickLook() {
        if quickLookURL != nil {
            quickLookURL = nil
            return
        }
        guard let target = quickLookTarget else { return }
        quickLookURL = target
        centerQuickLookPanel()
    }

    private func showSelectionInFinder() {
        var paths = visibleItems.filter { selectedPaths.contains($0.path) }.map(\.path)
        if paths.isEmpty, let item = focusedItem, !item.path.hasPrefix("::") {
            paths = [item.path]
        }
        guard !paths.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
    }

    private func selectAllItems() {
        selectedPaths = Set(visibleItems.map(\.path).filter { !$0.hasPrefix("::") })
    }

    func quickLook(_ item: FolderItem) {
        guard !item.path.hasPrefix("::") else { return }
        selectedPaths = [item.path]
        selectionAnchor = item.path
        quickLookURL = URL(fileURLWithPath: item.path)
        centerQuickLookPanel()
    }

    private func centerQuickLookPanel(attempts: Int = 10) {
        guard quickLookURL != nil else { return }
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(), panel.isVisible,
              let window = NSApp.mainWindow else {
            if attempts > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                    centerQuickLookPanel(attempts: attempts - 1)
                }
            }
            return
        }
        var frame = panel.frame
        frame.origin = NSPoint(
            x: window.frame.midX - frame.width / 2,
            y: window.frame.midY - frame.height / 2
        )
        if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(
                max(frame.origin.x, screen.minX),
                max(screen.minX, screen.maxX - frame.width)
            )
            frame.origin.y = min(
                max(frame.origin.y, screen.minY),
                max(screen.minY, screen.maxY - frame.height)
            )
        }
        panel.setFrame(frame, display: true)
    }

    private var quickLookTarget: URL? {
        let items = visibleItems
        if let selected = items.first(where: {
            selectedPaths.contains($0.path) && !$0.path.hasPrefix("::")
        }) {
            return URL(fileURLWithPath: selected.path)
        }
        if let anchor = selectionAnchor, !anchor.hasPrefix("::"),
           items.contains(where: { $0.path == anchor }) {
            return URL(fileURLWithPath: anchor)
        }
        return nil
    }

    func selectRow(_ item: FolderItem) {
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        let selectable = !item.path.hasPrefix("::")

        if selectable && modifiers.contains(.shift) {
            let items = visibleItems
            if let anchor = selectionAnchor,
               let anchorIndex = items.firstIndex(where: { $0.path == anchor }),
               let clickedIndex = items.firstIndex(where: { $0.path == item.path }) {
                let range = min(anchorIndex, clickedIndex)...max(anchorIndex, clickedIndex)
                selectedPaths = Set(
                    items[range].map(\.path).filter { !$0.hasPrefix("::") }
                )
            } else {
                selectedPaths = [item.path]
                selectionAnchor = item.path
            }
            return
        }
        if selectable && modifiers.contains(.command) {
            if selectedPaths.contains(item.path) {
                selectedPaths.remove(item.path)
            } else {
                selectedPaths.insert(item.path)
            }
            selectionAnchor = item.path
            return
        }

        let wasSelected = selectable && selectedPaths == [item.path]
        selectedPaths = selectable ? [item.path] : []
        selectionAnchor = item.path
        // Going back leaves a folder marked but closed, so a click on it still has to open it.
        if wasSelected { previewSelection() }
    }

    func openRow(_ item: FolderItem) {
        selectionAnchor = item.path
        if isSearchActive {
            selectedPaths.removeAll()
            openSearchResult(item)
        } else if item.isDirectory {
            selectedPaths.removeAll()
            navigateToFolder(item)
        } else {
            quickLook(item)
        }
    }

    /// Selects an item listed in the details, opening the folder it is in when the list shows another one.
    func selectFromDetails(_ item: FolderItem) {
        if !visibleItems.contains(where: { $0.path == item.path }) { exitSearch() }
        if visibleItems.contains(where: { $0.path == item.path }) {
            drilledPath = item.path
            selectedPaths = [item.path]
            selectionAnchor = item.path
        } else if navigateToPath((item.path as NSString).deletingLastPathComponent) {
            pendingFocus = item.path
            drilledPath = item.path
        }
    }

    private func openSearchResult(_ item: FolderItem) {
        let destination = item.isDirectory
            ? item.path
            : (item.path as NSString).deletingLastPathComponent
        searchPresented = false
        searchText = ""
        navigateToPath(destination)
    }

    func reveal(_ path: String) {
        pendingReveal = nil
        dialHighlightPath = nil
        guard path != currentPath else { return }
        if path == rootPath {
            guard showContents(of: rootPath) else { return }
            history.reset()
            currentPath = rootPath
            return
        }
        if analyzer.navigateToPath(path) {
            history.didNavigate(to: path)
            currentPath = path
        } else if analyzer.isScanning {
            pendingReveal = path
            analyzer.prioritize(path)
        } else {
            navigateToPath(path)
        }
    }

    private func navigateToFolder(_ item: FolderItem) {
        guard item.isDirectory else { return }
        navigateToPath(item.path)
    }

    var parentPath: String? {
        NavigationHistory.parent(of: currentPath, root: rootPath)
    }

    func goBack() {
        guard let parentPath else { return }
        guard showContents(of: parentPath) else { return }
        dialHighlightPath = nil
        history.didGoBack(from: currentPath)
        pendingFocus = NavigationHistory.childLeading(to: currentPath, from: parentPath)
            ?? (currentPath.hasPrefix("::") ? currentPath : nil)
        currentPath = parentPath
    }

    func goForward() {
        guard let target = history.forwardTarget, target != currentPath else { return }
        guard showContents(of: target) else { return }
        dialHighlightPath = nil
        _ = history.goForward()
        currentPath = target
    }

    func exitSearch() {
        guard isSearchActive || searchPresented else { return }
        searchPresented = false
        searchText = ""
    }

    func navigateLeavingSearch(to path: String) {
        exitSearch()
        navigateToPath(path)
    }

    @discardableResult
    private func navigateToPath(_ path: String) -> Bool {
        guard path != currentPath else { return false }
        guard showContents(of: path) else { return false }
        dialHighlightPath = nil
        history.didNavigate(to: path)
        pendingFocus = NavigationHistory.childLeading(to: currentPath, from: path)
        currentPath = path
        return true
    }

    func handleNavigationEvent(_ event: NSEvent) -> NSEvent? {
        guard event.windowNumber == windowNumber, !isSearchActive else { return event }
        switch event.type {
        case .otherMouseUp:
            switch event.buttonNumber {
            case 3: goBack()
            case 4: goForward()
            default: return event
            }
            return nil
        case .swipe:
            if event.deltaX > 0 {
                goBack()
            } else if event.deltaX < 0 {
                goForward()
            } else {
                return event
            }
            return nil
        case .scrollWheel:
            return trackTwoFingerSwipe(event) ? nil : event
        default:
            return event
        }
    }

    private func trackTwoFingerSwipe(_ event: NSEvent) -> Bool {
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled,
              event.phase == .began, event.hasPreciseScrollingDeltas,
              abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        else { return false }
        let canGoBack = parentPath != nil
        let canGoForward = history.canGoForward
        if event.scrollingDeltaX > 0 ? !canGoBack : !canGoForward { return false }
        var handled = false
        event.trackSwipeEvent(
            options: [.lockDirection, .clampGestureAmount],
            dampenAmountThresholdMin: canGoForward ? -1 : 0,
            max: canGoBack ? 1 : 0
        ) { amount, phase, isComplete, _ in
            guard phase == .ended, !handled else { return }
            handled = true
            MainActor.assumeIsolated {
                if amount > 0 { goBack() } else if amount < 0 { goForward() }
            }
        }
        return true
    }

    private func showContents(of path: String) -> Bool {
        if analyzer.navigateToPath(path) { return true }
        guard !analyzer.isScanning, !path.hasPrefix("::"),
              FileManager.default.fileExists(atPath: path) else { return false }
        let isInside = path.hasPrefix(rootPath.directoryPrefix)
        Task { await analyzer.scanDirectory(isInside ? rootPath : path, stayingAt: path) }
        return true
    }
}
