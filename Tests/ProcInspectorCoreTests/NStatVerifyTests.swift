import Testing
import Foundation
@testable import ProcInspectorCore

@Suite struct NStatVerifyTests {
    @Test func netCountersFlow() async throws {
        print("NSTAT available=\(NetCounters.isAvailable)")
        let t = TelemetryEngine()
        var s = await t.sampleOnce()
        for i in 0..<7 {
            try await Task.sleep(nanoseconds: 700_000_000)
            s = await t.sampleOnce()
        }
        var nz = 0
        var top: [(String, Double, Double)] = []
        for (_, r) in s.processes {
            guard let l = r.latest else { continue }
            let v = l.netRxBps + l.netTxBps
            if v > 0 { nz += 1; top.append((r.info.name, l.netRxBps, l.netTxBps)) }
        }
        top.sort { $0.1 + $0.2 > $1.1 + $1.2 }
        print("NSTAT global rx=\(s.netRxBps) tx=\(s.netTxBps) procsWithNet=\(nz)")
        for x in top.prefix(8) { print("  \(x.0) rx=\(x.1) tx=\(x.2)") }
        #expect(NetCounters.isAvailable)
    }
}
