import CoreGraphics
import Foundation
import Testing
@testable import DiskDial

/// Builds chart folders by hand, so a test can grow one the way a scan does.
enum DialFixture {
    static let gigabyte: Int64 = 1_000_000_000

    /// `sizes` maps file paths like "Users/kyle/a.mov" to bytes.
    static func item(_ sizes: [(String, Int64)], at folder: String = "") -> ChartItem {
        var tree = FileTree(rootName: "/V")
        var ids: [String: FileTree.NodeID] = ["": FileTree.rootID]
        for (path, size) in sizes {
            let parts = path.split(separator: "/").map(String.init)
            var parent = ""
            for (index, part) in parts.enumerated() {
                let here = parent.isEmpty ? part : parent + "/" + part
                let isFile = index == parts.count - 1
                if ids[here] == nil {
                    ids[here] = tree.addNode(
                        name: part, parent: ids[parent]!, size: isFile ? size : 0, isDirectory: !isFile
                    )
                }
                parent = here
            }
        }
        tree.rollUpDirectorySizes()
        let path = folder.isEmpty ? "/V" : "/V/" + folder
        return ChartItem.build(
            from: tree, at: ids[folder]!, name: path.split(separator: "/").last.map(String.init)!, path: path
        )
    }

    /// A disk with a heavy folder, a light one and several levels in each.
    static func disk(scale: Double = 1) -> [(String, Int64)] {
        func gb(_ value: Double) -> Int64 { Int64(value * scale * Double(gigabyte)) }
        return [
            ("Users/kyle/Movies/trip.mov", gb(90)), ("Users/kyle/Movies/cut.mov", gb(40)),
            ("Users/kyle/Pictures/library.db", gb(45)), ("Users/kyle/Dev/build.o", gb(22)),
            ("Users/kyle/Dev/cache.bin", gb(13)), ("Users/shared/vm.img", gb(30)),
            ("Applications/Xcode.app", gb(34)), ("Applications/Logic.app", gb(18)),
            ("Library/Caches/a.cache", gb(16)), ("Library/Developer/sim.img", gb(24)),
            ("System/core.dyld", gb(15)), ("opt/homebrew/llvm.a", gb(5)), ("opt/homebrew/rust.a", gb(3)),
        ]
    }
}

@Suite("Dial motion: live sizes, opening, unwinding and weight")
@MainActor
struct DialMotionTests {
    private let size = CGSize(width: 480, height: 480)
    private let dt = 1.0 / 120.0

    private func stage(_ item: ChartItem, freeBytes: Int64? = nil, isLive: Bool = false) -> DialStage {
        let stage = DialStage()
        stage.resize(to: size.width)
        stage.show(item, freeBytes: freeBytes, isLive: isLive, animated: false)
        return stage
    }

    /// Plays until everything rests and returns the seconds it took.
    @discardableResult
    private func settle(_ stage: DialStage, limit: Double = 6, each: () -> Void = {}) -> Double {
        var time = 0.0
        while time < limit, stage.isDrilling || stage.isRearranging {
            stage.step(dt: dt)
            time += dt
            each()
        }
        return time
    }

    /// Watches consecutive frames for anything a viewer would see as a jump.
    @MainActor
    private final class JumpWatch {
        struct Look {
            var start, end: Double
            var inner, outer: CGFloat
            var opacity: Double

            /// Points across the thinner side, up to a limit where a wedge counts as large.
            var width: Double {
                let arc = end > start ? (end - start) * Double(outer) : Double(outer)
                return min(arc, Double(outer - inner), 40)
            }
        }
        private var last: [String: Look]?
        private(set) var worstEdge = 0.0
        private(set) var worstFade = 0.0
        private(set) var worstPath = ""

        func see(_ stage: DialStage) {
            guard let frame = stage.frame(isInteracting: false) else { return }
            var looks: [String: Look] = [:]
            let hubs = frame.items.filter { $0.hub == .disc }
            for item in frame.items {
                let segment = item.segment
                // The hub is one disc whatever it says. A folder may show in two rings while it moves up.
                let key = item.hub == .disc ? "hub" : "\(segment.depth):\(segment.path)"
                // A hub hides what lies under it as far as it is solid.
                let cover = item.hub == .none ? hubs
                    .filter { $0.segment.outerRadius + 0.5 >= segment.outerRadius }
                    .map(\.opacity).max() ?? 0 : 0
                let isRing = item.hub == .none && segment.sweep < 2 * .pi - 1e-6
                looks[key] = Look(
                    start: isRing ? segment.startAngle + frame.rotation : 0,
                    end: isRing ? segment.startAngle + segment.sweep + frame.rotation : 0,
                    inner: segment.innerRadius, outer: segment.outerRadius,
                    opacity: item.opacity * (1 - cover)
                )
            }
            defer { last = looks }
            guard let last else { return }
            for (key, look) in looks {
                guard let before = last[key] else {
                    note(fade: look.opacity * look.width, key)
                    continue
                }
                note(fade: abs(look.opacity - before.opacity) * min(look.width, before.width), key)
                guard min(look.opacity, before.opacity) > 0.02 else { continue }
                let reach = Double(max(look.outer, before.outer))
                note(edge: max(
                    abs(Self.turn(look.start - before.start)) * reach,
                    abs(Self.turn(look.end - before.end)) * reach,
                    Double(abs(look.inner - before.inner)), Double(abs(look.outer - before.outer))
                ), key)
            }
            for (key, before) in last where looks[key] == nil {
                note(fade: before.opacity * before.width, key)
            }
        }

        /// A whole number of turns looks the same.
        private static func turn(_ angle: Double) -> Double { remainder(angle, 2 * .pi) }

        private func note(edge: Double, _ key: String) {
            if edge > worstEdge { worstEdge = edge; worstPath = key }
        }

        private func note(fade: Double, _ key: String) {
            if fade > worstFade { worstFade = fade; worstPath = key }
        }
    }

    // MARK: - Loading

    @Test("a settled dial has exactly the layout of a fresh one")
    func settledMatchesStatic() {
        let item = DialFixture.item(DialFixture.disk())
        let dial = LiveDial(root: item, freeBytes: 120 * DialFixture.gigabyte)
        let expected = RingsChartLayout.layout(root: item, in: size, freeBytes: 120 * DialFixture.gigabyte)
        let layout = dial.layout(in: size, settled: true)
        #expect(layout.segments.map(\.path) == expected.segments.map(\.path))
        for (a, b) in zip(layout.segments, expected.segments) {
            #expect(abs(a.startAngle - b.startAngle) < 1e-6 && abs(a.sweep - b.sweep) < 1e-6)
            #expect(abs(a.innerRadius - b.innerRadius) < 1e-6 && abs(a.outerRadius - b.outerRadius) < 1e-6)
        }
    }

    @Test("scan results every 320 ms never make a wedge jump or pop")
    func loadingIsContinuous() {
        // Folders arrive one after another and overtake each other, which used to reshuffle the dial.
        let files = DialFixture.disk()
        func snapshot(_ tick: Int) -> ChartItem {
            DialFixture.item(files.enumerated().compactMap { index, file in
                let part = min(max(Double(tick - index) / 9, 0), 1)
                return part > 0 ? (file.0, Int64(Double(file.1) * part)) : nil
            })
        }
        let stage = stage(snapshot(1), freeBytes: 120 * DialFixture.gigabyte, isLive: true)
        let watch = JumpWatch()
        for tick in 2...24 {
            stage.show(snapshot(tick), freeBytes: 120 * DialFixture.gigabyte, isLive: true, animated: true)
            for _ in 0..<38 {
                stage.step(dt: dt)
                watch.see(stage)
            }
        }
        stage.show(snapshot(40), freeBytes: 120 * DialFixture.gigabyte, isLive: false, animated: true)
        settle(stage) { watch.see(stage) }
        #expect(watch.worstEdge < 6, "\(watch.worstPath) \(watch.worstEdge)")
        #expect(watch.worstFade < 6, "\(watch.worstPath) \(watch.worstFade)")

        let final = RingsChartLayout.layout(root: snapshot(40), in: size, freeBytes: 120 * DialFixture.gigabyte)
        #expect(stage.settledLayout?.segments.map(\.path) == final.segments.map(\.path))
        #expect(!stage.isRearranging)
    }

    @Test("wedges keep their places while a scan runs and sort once when it ends")
    func orderHoldsWhileLive() {
        func item(_ a: Int64, _ b: Int64) -> ChartItem {
            DialFixture.item([("a/x", a * DialFixture.gigabyte), ("b/x", b * DialFixture.gigabyte)])
        }
        func order(_ dial: LiveDial) -> [String] {
            dial.layout(in: size, settled: true).segments.filter { $0.depth == 1 }.map(\.name)
        }
        var dial = LiveDial(root: item(10, 5), isLive: true)
        #expect(order(dial) == ["a", "b"])
        dial.retarget(item(10, 30), freeBytes: nil, isLive: true)
        for _ in 0..<400 { dial.advance(dt: dt) }
        #expect(order(dial) == ["a", "b"])
        dial.retarget(item(10, 30), freeBytes: nil, isLive: false)
        #expect(order(dial) == ["b", "a"])
    }

    // MARK: - Opening and unwinding

    private func camera() -> DrillCamera {
        let files = DialFixture.disk()
        let outer = RingsChartLayout.layout(root: DialFixture.item(files), in: size)
        let inner = RingsChartLayout.layout(root: DialFixture.item(files, at: "Users"), in: size)
        return DrillCamera(
            outer: outer, inner: inner, anchor: DrillCamera.anchor(for: "/V/Users", in: outer)!
        )
    }

    @Test("the path starts as the outer dial and ends as the inner one")
    func cameraEndpoints() {
        let camera = camera()
        for (layout, progress) in [(camera.outer, 0.0), (camera.inner, 1.0)] {
            let shown = camera.items(at: progress).filter {
                $0.opacity > 0.01 && $0.segment.sweep > 1e-6 && $0.segment.outerRadius - $0.segment.innerRadius > 1e-6
            }
            for segment in layout.segments {
                let match = shown.last { $0.segment.path == segment.path }
                #expect(match != nil, "\(segment.path) at \(progress)")
                guard let match else { continue }
                #expect(abs(match.segment.startAngle - segment.startAngle) < 1e-6)
                #expect(abs(match.segment.sweep - segment.sweep) < 1e-6)
                #expect(abs(match.segment.innerRadius - segment.innerRadius) < 1e-6)
                #expect(abs(match.segment.outerRadius - segment.outerRadius) < 1e-6)
                #expect(abs(match.opacity - DialItem(segment).opacity) < 1e-6)
            }
        }
    }

    @Test("every disc keeps its exact size: loading, pressed, opening, turning back and unwinding")
    func discsNeverChangeSize() {
        let files = DialFixture.disk()
        let free = 120 * DialFixture.gigabyte
        let disk = DialFixture.item(files)
        // Folders with five, three and one level under them.
        let folders = ["Users", "Users/kyle", "Users/kyle/Movies"].map { DialFixture.item(files, at: $0) }
        // Measured once on a dial at rest. Every frame after that has to match it.
        let rest = RingsChartLayout.layout(root: DialFixture.item([("a/b/c/d/e", 1_000_000)]), in: size)
        let radii = rest.segments.map { [$0.innerRadius, $0.outerRadius] }
        #expect(radii.count == 6 && radii[5][1] == rest.maxRadius)
        var frames = 0
        func check(_ stage: DialStage) {
            guard let frame = stage.frame(isInteracting: false) else { return }
            frames += 1
            let hubs = frame.items.filter { $0.hub == .disc }
            #expect(hubs.count == 1 && hubs.first?.opacity == 1)
            let wrong = frame.items.first {
                abs($0.segment.innerRadius - radii[$0.segment.depth][0]) > 1e-9
                    || abs($0.segment.outerRadius - radii[$0.segment.depth][1]) > 1e-9
            }
            #expect(wrong == nil, "\(wrong?.segment.path ?? "")")
        }
        func play(_ stage: DialStage, _ item: ChartItem, frames: Int? = nil) {
            stage.show(item, freeBytes: item.path == "/V" ? free : nil, isLive: false, animated: true)
            if let frames {
                for _ in 0..<frames { stage.step(dt: dt); check(stage) }
            } else {
                settle(stage) { check(stage) }
            }
        }

        // The first folder found has one level, and the dial grows from there.
        let stage = DialStage()
        stage.resize(to: size.width)
        for count in 1...files.count {
            stage.show(DialFixture.item(Array(files.prefix(count))), freeBytes: free, isLive: true, animated: true)
            for _ in 0..<38 { stage.step(dt: dt); check(stage) }
        }
        play(stage, disk)
        stage.pressFolder(at: CGPoint(x: 240, y: 240 + (radii[1][0] + radii[1][1]) / 2))
        for _ in 0..<30 { stage.step(dt: dt); check(stage) }
        stage.releasePress()
        for folder in folders { play(stage, folder) }
        for folder in folders.dropLast().reversed() { play(stage, folder) }
        play(stage, disk)
        play(stage, folders[1], frames: 25)
        play(stage, disk)
        #expect(stage.folderPath == "/V" && frames > 900)
    }

    @Test("first-ring wedges stay edge to edge the whole way")
    func cameraTiles() {
        let camera = camera()
        for step in 0...40 {
            let ring = camera.items(at: Double(step) / 40)
                .filter { $0.segment.depth == 1 && camera.outer.segments.map(\.path).contains($0.segment.path)
                    && !$0.segment.path.hasPrefix("/V/Users/") || $0.segment.path == "/V/Users" && $0.hub == .none }
                .map(\.segment).sorted { $0.startAngle < $1.startAngle }
            for (a, b) in zip(ring, ring.dropFirst()) {
                #expect(abs(a.startAngle + a.sweep - b.startAngle) < 0.02)
            }
        }
    }

    @Test("unwinding retraces the opening, frame for frame")
    func unwindMirrorsOpening() {
        let files = DialFixture.disk()
        let disk = DialFixture.item(files)
        let users = DialFixture.item(files, at: "Users")
        let stage = stage(disk)

        func play(_ destination: ChartItem) -> [Double] {
            var radii: [Double] = []
            stage.show(destination, freeBytes: nil, isLive: false, animated: true)
            settle(stage) {
                let folder = stage.frame(isInteracting: false)?.items
                    .first { $0.segment.path == "/V/Users" && $0.hub == .none }
                if let folder { radii.append(folder.segment.sweep) }
            }
            return radii
        }
        let opening = play(users)
        let unwinding = play(disk)
        let full = 2 * Double.pi
        let base = RingsChartLayout.layout(root: disk, in: size).segments.first { $0.path == "/V/Users" }!.sweep
        for index in stride(from: 0, to: 60, by: 6) {
            let opened = (opening[index] - base) / (full - base)
            let closed = (full - unwinding[index]) / (full - base)
            #expect(abs(opened - closed) < 0.01, "frame \(index)")
        }
    }

    @Test("opening, turning back halfway and unwinding never jump")
    func drillIsContinuous() {
        let files = DialFixture.disk()
        let disk = DialFixture.item(files)
        let users = DialFixture.item(files, at: "Users")
        let kyle = DialFixture.item(files, at: "Users/kyle")
        let stage = stage(disk, freeBytes: 120 * DialFixture.gigabyte)
        let watch = JumpWatch()
        func play(_ item: ChartItem, frames: Int? = nil) {
            stage.show(item, freeBytes: item.path == "/V" ? 120 * DialFixture.gigabyte : nil,
                       isLive: false, animated: true)
            if let frames {
                for _ in 0..<frames { stage.step(dt: dt); watch.see(stage) }
            } else {
                settle(stage) { watch.see(stage) }
            }
        }
        watch.see(stage)
        play(users)
        play(disk)
        play(users, frames: 24)
        play(disk, frames: 10)
        play(users)
        play(kyle, frames: 18)
        play(disk)
        #expect(stage.folderPath == "/V")
        #expect(!stage.isDrilling)
        #expect(watch.worstEdge < 24, "\(watch.worstPath) \(watch.worstEdge)")
        #expect(watch.worstFade < 6, "\(watch.worstPath) \(watch.worstFade)")
    }

    @Test("unwinding returns the dial to where it was turned before")
    func rotationIsRemembered() {
        let files = DialFixture.disk()
        let stage = stage(DialFixture.item(files))
        stage.flywheel.setRotation(1.1)
        stage.show(DialFixture.item(files, at: "Users"), freeBytes: nil, isLive: false, animated: true)
        settle(stage)
        stage.show(DialFixture.item(files), freeBytes: nil, isLive: false, animated: true)
        settle(stage)
        #expect(abs(remainder(stage.flywheel.visualRotation - 1.1, 2 * .pi)) < 1e-6)
    }

    @Test("a folder picked in the middle of a move is reached")
    func queuedFolderArrives() {
        let files = DialFixture.disk()
        let stage = stage(DialFixture.item(files))
        stage.show(DialFixture.item(files, at: "Users"), freeBytes: nil, isLive: false, animated: true)
        for _ in 0..<12 { stage.step(dt: dt) }
        stage.show(DialFixture.item(files, at: "Library"), freeBytes: nil, isLive: false, animated: true)
        settle(stage)
        #expect(stage.folderPath == "/V/Library")
        #expect(!stage.isDrilling)
    }

    // MARK: - Weight

    @Test("a heavy folder takes longer to break loose and rocks the dial more")
    func weightIsFelt() {
        func play(scale: Double) -> (moved: Double, sway: Double, seconds: Double) {
            let files = DialFixture.disk(scale: scale)
            let stage = stage(DialFixture.item(files))
            stage.show(DialFixture.item(files, at: "Users"), freeBytes: nil, isLive: false, animated: true)
            var seconds = 0.0
            while stage.isDrilling { stage.step(dt: dt); seconds += dt }
            var motion = DrillMotion(
                opening: true,
                mass: RingsChartMotion.weight(bytes: Int64(240e9 * scale), share: 0.67)
            )
            for _ in 0..<8 { motion.advance(dt: dt) }
            var sway = DialSway()
            var widest = 0.0
            var full = DrillMotion(opening: true, mass: motion.mass)
            while !full.isDone {
                full.advance(dt: dt)
                sway.push(pull: 1, mass: full.mass, relativeSpeed: full.relativeSpeed, dt: dt)
                sway.advance(dt: dt)
                widest = max(widest, abs(sway.angle))
            }
            return (motion.progress, widest, seconds)
        }
        let light = play(scale: 0.0001)
        let heavy = play(scale: 1)
        #expect(heavy.moved < light.moved * 0.5)
        #expect(heavy.sway > light.sway * 2)
        #expect(heavy.sway < 0.12)
        #expect(heavy.seconds > light.seconds)
        #expect(heavy.seconds < 1.3)
    }

    @Test("a pressed folder darkens and comes back")
    func pressDarkens() {
        let stage = stage(DialFixture.item(DialFixture.disk()))
        let rest = stage.settledLayout!.segments.first { $0.path == "/V/Users" }!
        let angle = rest.startAngle + rest.sweep / 2
        let radius = (rest.innerRadius + rest.outerRadius) / 2
        stage.pressFolder(at: CGPoint(x: 240 + cos(angle) * radius, y: 240 + sin(angle) * radius))
        for _ in 0..<60 { stage.step(dt: dt) }
        func shade() -> Double {
            stage.frame(isInteracting: false)!.items.first { $0.segment.path == "/V/Users" }!.shade
        }
        #expect(shade() > 0.15)
        stage.releasePress()
        for _ in 0..<240 { stage.step(dt: dt) }
        #expect(shade() == 0)
        #expect(!stage.isDrilling)
    }
}
