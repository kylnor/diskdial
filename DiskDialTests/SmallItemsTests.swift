import CoreGraphics
import Foundation
import Testing
@testable import DiskDial

@Suite("Items too small for a wedge of their own")
@MainActor
struct SmallItemsTests {
    private let size = CGSize(width: 480, height: 480)
    private let dt = 1.0 / 120.0
    private let free = 120 * DialFixture.gigabyte

    /// The test disk with many small files in four folders, one of them made of nothing else.
    private static func files() -> [(String, Int64)] {
        var files = DialFixture.disk()
        func add(_ count: Int, to folder: String, megabytes: Int64) {
            for index in 0..<count { files.append(("\(folder)small\(index).dat", megabytes * 1_000_000)) }
        }
        add(60, to: "", megabytes: 150)
        add(80, to: "Users/kyle/", megabytes: 200)
        add(50, to: "Users/kyle/Movies/", megabytes: 300)
        add(90, to: "Library/Mail/", megabytes: 100)
        return files
    }

    private func layout(_ files: [(String, Int64)], at folder: String = "") -> RingsChartLayout.Layout {
        RingsChartLayout.layout(root: DialFixture.item(files, at: folder), in: size)
    }

    private func gray(_ owner: String, in layout: RingsChartLayout.Layout) -> RingsChartLayout.Segment? {
        layout.segments.first { $0.smallItems?.owner == owner }
    }

    @Test("small items share one gray wedge with their real number, size and place")
    func wedgeStandsForTheRest() throws {
        let layout = layout(Self.files())
        for (owner, count, bytes, depth) in [
            ("/V", 60, 9_000_000_000, 1), ("/V/Users/kyle", 80, 16_000_000_000, 3),
            ("/V/Users/kyle/Movies", 50, 15_000_000_000, 4), ("/V/Library/Mail", 90, 9_000_000_000, 3),
        ] as [(String, Int, Int64, Int)] {
            let wedge = try #require(gray(owner, in: layout), "\(owner)")
            let folder = try #require(layout.segments.first { $0.path == owner })
            #expect(wedge.smallItems?.count == count && wedge.size == bytes && wedge.depth == depth, "\(owner)")
            #expect(wedge.kind == .synthetic && wedge.name == SmallItemsInfo.name)
            #expect(abs(wedge.sweep - folder.sweep * Double(bytes) / Double(folder.size)) < 1e-6)
            #expect(abs(wedge.startAngle + wedge.sweep - folder.startAngle - folder.sweep) < 1e-6)
            #expect(abs(wedge.fractionOfRoot - Double(bytes) / Double(layout.segments[0].size)) < 1e-6)
            #expect(DialItem(wedge).opacity == 1 && DialItem(wedge).labelOpacity == 1)
        }
    }

    @Test("every folder is filled to its edge, and files stay empty outside")
    func foldersAreFull() {
        let layout = layout(Self.files())
        for folder in layout.segments where folder.depth < ChartItem.maxDepth {
            let inside = layout.segments.filter {
                $0.depth == folder.depth + 1 && $0.path.hasPrefix(folder.path.directoryPrefix)
            }
            let filled = inside.reduce(0) { $0 + $1.sweep }
            let missing = folder.sweep - filled
            if folder.kind == .directory {
                #expect(abs(missing) < RingsChartLayout.smallItemsMinAngle, "\(folder.path)")
            } else {
                #expect(inside.isEmpty, "\(folder.path)")
            }
        }
        #expect(layout.segments.allSatisfy { $0.depth <= ChartItem.maxDepth })
    }

    @Test("a folder that shows everything gets no gray wedge")
    func nothingMissing() {
        #expect(layout(DialFixture.disk()).segments.allSatisfy { $0.smallItems == nil })
    }

    @Test("a click on small items opens the folder they are in, and the center is open already")
    func clickOpensOwner() throws {
        let item = DialFixture.item(Self.files())
        let stage = DialStage()
        stage.resize(to: size.width)
        stage.show(item, freeBytes: nil, isLive: false, animated: false)
        let layout = try #require(stage.settledLayout)
        func point(_ segment: RingsChartLayout.Segment) -> CGPoint {
            let angle = segment.startAngle + segment.sweep / 2
            let radius = (segment.innerRadius + segment.outerRadius) / 2
            return CGPoint(x: layout.center.x + cos(angle) * radius, y: layout.center.y + sin(angle) * radius)
        }
        let deep = try #require(gray("/V/Users/kyle", in: layout))
        #expect(stage.segment(at: point(deep)) == deep)
        #expect(deep.folderToOpen == "/V/Users/kyle")
        #expect(stage.pressFolder(at: point(deep)) != nil)
        for _ in 0..<30 { stage.step(dt: dt) }
        let items = stage.frame(isInteracting: false)?.items ?? []
        #expect(items.first { $0.segment.path == "/V/Users/kyle" }?.shade ?? 0 > 0.05)
        #expect(items.first { $0.segment.path == deep.path }?.shade ?? 0 > 0.05)

        let top = try #require(gray("/V", in: layout))
        #expect(top.folderToOpen == nil && stage.pressFolder(at: point(top)) == nil)
    }

    @Test("under the pawl, small items read with their own size and share")
    func readout() throws {
        let item = DialFixture.item(Self.files())
        let layout = RingsChartLayout.layout(root: item, in: size, freeBytes: free)
        let wedge = try #require(gray("/V", in: layout))
        let turn = RingsChartLayout.topIndexAngle - wedge.startAngle - wedge.sweep / 2
        guard case .indexed(let name, let bytes, let share, let isFree) = layout.centerReadout(
            rotation: turn, isInteracting: true, isTransitioning: false
        ) else {
            Issue.record("no wedge under the pawl")
            return
        }
        #expect(name == SmallItemsInfo.name && bytes == 9_000_000_000 && !isFree)
        #expect(abs(share - 9e9 / Double(item.size + free)) < 1e-6)
    }

    /// Points of gray in each ring that no other wedge lies over.
    private func grayOpen(_ stage: DialStage) -> [Double] {
        var shown = [Double](repeating: 0, count: ChartItem.maxDepth + 1)
        let items = (stage.frame(isInteracting: false)?.items ?? []).filter { $0.hub == .none }
        for gray in items where gray.segment.smallItems != nil {
            let end = gray.segment.startAngle + gray.segment.sweep
            var open = gray.segment.sweep
            for item in items where item.segment.depth == gray.segment.depth && item.segment.smallItems == nil {
                let from = max(item.segment.startAngle, gray.segment.startAngle)
                open -= max(min(item.segment.startAngle + item.segment.sweep, end) - from, 0) * item.opacity
            }
            shown[gray.segment.depth] += open * Double(gray.segment.outerRadius) * gray.opacity
        }
        return shown
    }

    /// How strongly each gray wedge shows. A narrow one counts for less, one that is not there for zero.
    private func grayStrength(_ stage: DialStage) -> [String: Double] {
        (stage.frame(isInteracting: false)?.items ?? []).reduce(into: [:]) { strength, item in
            guard item.segment.smallItems != nil else { return }
            let points = item.segment.sweep * Double(item.segment.outerRadius)
            let own = item.opacity * min(points / 12, 1)
            // While a folder opens, its gray wedge is on the dial twice, one over the other.
            strength[item.segment.path] = 1 - (1 - (strength[item.segment.path] ?? 0)) * (1 - own)
        }
    }

    private func settle(_ stage: DialStage, _ see: () -> Void) {
        var frames = 0
        while frames < 800, stage.isDrilling || stage.isRearranging {
            stage.step(dt: dt)
            see()
            frames += 1
        }
        #expect(frames < 800)
    }

    @Test("the gray wedges never pop while a scan runs")
    func loadingIsSmooth() async {
        // Small files in folders that grow at different times, between large ones.
        let files = Self.files().enumerated().sorted { ($0.offset * 37) % 101 < ($1.offset * 37) % 101 }.map(\.element)
        func snapshot(_ tick: Int) -> ChartItem {
            DialFixture.item(files.enumerated().compactMap { index, file in
                let part = min(max((Double(tick) - Double(index) / 16) / 6, 0), 1)
                return part > 0 ? (file.0, Int64(Double(file.1) * part)) : nil
            })
        }
        let stage = DialStage()
        stage.resize(to: size.width)
        stage.show(snapshot(1), freeBytes: free, isLive: true, animated: false)
        // Motion bends, a pop is a spike, so this looks for the largest change of speed in points.
        var last = grayOpen(stage)
        var speed = last.map { _ in 0.0 }
        var worst = 0.0
        func see() {
            let next = grayOpen(stage)
            let now = zip(next, last).map { $0 - $1 }
            worst = max(worst, zip(now, speed).map { abs($0 - $1) }.max() ?? 0)
            last = next
            speed = now
        }
        for tick in 2...30 {
            stage.show(snapshot(tick), freeBytes: free, isLive: true, animated: true)
            for _ in 0..<38 { stage.step(dt: dt); see() }
            await Task.yield() // Other suites need the main actor too.
        }
        stage.show(snapshot(40), freeBytes: free, isLive: false, animated: true)
        settle(stage, see)
        #expect(worst < 8, "\(worst)")
        let final = RingsChartLayout.layout(root: snapshot(40), in: size, freeBytes: free)
        #expect(stage.settledLayout?.segments == final.segments)
    }

    @Test("opening and unwinding folders with small items never pops, even one with no wedge")
    func drillIsSmooth() async {
        let files = Self.files() + [("Users/kyle/tiny/a.bin", 400_000_000), ("Users/kyle/tiny/b.bin", 90_000_000)]
        let disk = DialFixture.item(files)
        let stage = DialStage()
        stage.resize(to: size.width)
        stage.show(disk, freeBytes: free, isLive: false, animated: false)
        for folder in ["Users", "Users/kyle", "Users/kyle/tiny"] {
            let inside = DialFixture.item(files, at: folder)
            var last = grayStrength(stage)
            var worst = 0.0
            func see() {
                let next = grayStrength(stage)
                for path in Set(next.keys).union(last.keys) {
                    worst = max(worst, abs((next[path] ?? 0) - (last[path] ?? 0)))
                }
                last = next
            }
            stage.show(inside, freeBytes: nil, isLive: false, animated: true)
            settle(stage, see)
            await Task.yield()
            stage.show(disk, freeBytes: free, isLive: false, animated: true)
            settle(stage, see)
            // The quickest fade on the dial takes about a dozen frames.
            #expect(worst < 0.2, "\(folder) \(worst)")
        }
    }
}
