import Testing
import Foundation
import CoreGraphics
@testable import AirStatKit
@testable import AirStatUI

/// What the details are built on: who a process belongs to, who is using the network
/// and the disk, and an hour's chart that holds still.
@MainActor
@Suite("Detail data")
struct DetailDataTests {
    @Test("a helper is filed under the app whose bundle holds it")
    func ownership() {
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        #expect(AppIdentity.bundlePath(forExecutable: helper) == "/Applications/Google Chrome.app")
        let owner = AppIdentity.owner(ofExecutable: helper, processName: "Google Chrome Helper (Renderer)")
        #expect(owner.name == "Google Chrome")
        #expect(owner.path == "/Applications/Google Chrome.app")

        let tool = AppIdentity.owner(ofExecutable: "/usr/local/bin/node", processName: "node")
        #expect(tool.name == "node")
        #expect(tool.path == "/usr/local/bin/node")

        #expect(AppIdentity.owner(ofExecutable: nil, processName: "kernel_task").name == "kernel_task")
        // Both of Spotlight's workers are Spotlight, on one row.
        #expect(AppIdentity.owner(ofExecutable: "/System/Library/Frameworks/CoreServices.framework/mds_stores", processName: "mds_stores").name == "Spotlight")
        #expect(AppIdentity.owner(ofExecutable: "/System/Library/Frameworks/CoreServices.framework/mds_stores", processName: "mds_stores").path == nil)
    }

    @Test("nettop's lines are read by pid, whatever the name holds")
    func nettop() {
        let reading = NetworkAppMonitor.parse("""
        ,bytes_in,bytes_out,
        launchd.1,0,0,
        Google Chrome H.4321,1048576,2048,
        com.apple.WebKi.77,10,20,
        not a line
        """)
        #expect(reading.count == 3)
        #expect(reading[4321]?.down == 1_048_576)
        #expect(reading[4321]?.up == 2048)
        #expect(reading[77]?.up == 20)
    }

    @Test("an hour's columns hold still as a sample arrives")
    func steadyColumns() {
        // A full ring of noise, which is where a column cut in a different place shows.
        var ring = SampleRing(capacity: 1802)
        var seed: UInt64 = 42
        func next() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(seed >> 40) / Float(1 << 24)
        }
        for _ in 0..<2500 { ring.append(next()) }
        let rect = CGRect(x: 0, y: 0, width: 306, height: 64)
        let scale = ChartScale(upperBound: 1, isDerived: false, peak: 1)
        let before = BandPlot(rect: rect, scale: scale, samples: ring).columns.compactMap { $0 }
        ring.append(next())
        let after = BandPlot(rect: rect, scale: scale, samples: ring).columns.compactMap { $0 }

        // All but the oldest and the newest column, which lose and gain the sample.
        let kept = before.filter { after.contains($0) }
        #expect(kept.count >= before.count - 2)
        #expect(abs(after.count - before.count) <= 1)
    }

    @Test("the disk's account starts with nothing and starts again after a gap")
    func ledger() {
        let ledger = ProcessDiskLedger()
        let start = Date()
        #expect(ledger.reading(at: start).apps.isEmpty)
        #expect(ledger.reading(at: start.addingTimeInterval(30)).span == 30)
        #expect(ledger.reading(at: start.addingTimeInterval(60)).span == 60)
        // Asleep, or paused: what was written meanwhile is not the last hour's.
        let later = ledger.reading(at: start.addingTimeInterval(1000))
        #expect(later.span == 0)
        #expect(later.apps.isEmpty)
    }
}
