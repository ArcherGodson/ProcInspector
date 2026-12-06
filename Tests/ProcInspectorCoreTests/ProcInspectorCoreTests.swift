import Testing
import Foundation
@testable import ProcInspectorCore
import CProcInspector

@Suite struct RingBufferTests {
    @Test func pushAndOrder() {
        var buf = CircularBuffer<Int>(capacity: 3)
        buf.push(1); buf.push(2); buf.push(3)
        #expect(buf.elements == [1, 2, 3])
        #expect(buf.latest == 3)
        #expect(buf.isFull)
    }
    @Test func overflowKeepsNewest() {
        var buf = CircularBuffer<Int>(capacity: 3)
        for i in 1...5 { buf.push(i) }
        #expect(buf.count == 3)
        #expect(buf.elements == [3, 4, 5])
    }
    @Test func latestNilWhenEmpty() {
        var buf = CircularBuffer<String>(capacity: 2)
        #expect(buf.latest == nil)
        buf.push("a")
        #expect(buf.latest == "a")
    }
}

@Suite struct ProcInfoTests {
    @Test func findsSelf() { #expect(ProcInfo.allPids().contains(getpid())) }
    @Test func selfInfoAndMetrics() {
        let pid = getpid()
        let info = ProcInfo.bsdInfo(pid)
        #expect(info != nil)
        #expect(!(info!.name.isEmpty))
        let ru = ProcInfo.rusage(pid)
        #expect(ru != nil)
        #expect(ru!.ri_phys_footprint > 0)
        #expect(!ProcInfo.path(pid).isEmpty)
    }
}

@Suite struct ProcArgsTests {
    @Test func parsesSelfArgsAndEnv() {
        let result = ProcArgs.parse(pid: getpid())
        #expect(result != nil)
        #expect(!(result!.executablePath.isEmpty))
        #expect(!result!.environment.isEmpty)
    }
    @Test func parsesBuffer() {
        var bytes: [UInt8] = []
        var argc: Int32 = 2
        bytes.append(contentsOf: withUnsafeBytes(of: &argc) { Array($0) })
        bytes.append(contentsOf: Array("/bin/echo".utf8)); bytes.append(0)
        bytes.append(0)
        bytes.append(contentsOf: Array("/bin/echo".utf8)); bytes.append(0)
        bytes.append(contentsOf: Array("hi".utf8)); bytes.append(0)
        bytes.append(contentsOf: Array("A=1".utf8)); bytes.append(0)
        bytes.append(contentsOf: Array("B=2".utf8)); bytes.append(0)
        bytes.withUnsafeBufferPointer { buf in
            let r = ProcArgs.parse(buffer: buf.baseAddress!, length: buf.count)
            #expect(r != nil)
            #expect(r?.executablePath == "/bin/echo")
            #expect(r?.arguments == ["/bin/echo", "hi"])
            #expect(r?.environment["A"] == "1")
            #expect(r?.environment["B"] == "2")
        }
    }
}

@Suite struct SigningTests {
    @Test func binLSAppleSignature() {
        #expect(CodeSigning.inspect(path: "/bin/ls").status == .apple)
    }
    @Test func unsignedFileNotApple() {
        let tmp = NSTemporaryDirectory() + "procinspector_unsigned_\(UUID().uuidString)"
        try? "#!/bin/sh\necho hi\n".write(toFile: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        #expect(CodeSigning.inspect(path: tmp).status != .apple)
    }
}

@Suite struct TelemetryEngineTests {
    @Test func sampleOnceFindsSelfWithMetrics() async {
        let engine = TelemetryEngine()
        // two ticks so deltas produce rates
        _ = await engine.sampleOnce()
        try? await Task.sleep(nanoseconds: 100_000_000)
        let state = await engine.sampleOnce()
        let selfPid = getpid()
        let rec = state.processes[selfPid]
        #expect(rec != nil)
        #expect(rec?.latest != nil)
        #expect((rec?.latest?.footprint ?? 0) > 0)
        #expect(state.processes.count > 50)
    }

    @Test func processTreeBuildsHierarchy() {
        var recs: [pid_t: ProcessRecord] = [:]
        func mk(_ pid: pid_t, _ ppid: pid_t, _ name: String) -> ProcessRecord {
            ProcessRecord(info: ProcessInfo(pid: pid, ppid: ppid, name: name, path: "/x", uid: 0, gid: 0, startTime: nil))
        }
        recs[1] = mk(1, 0, "launchd")
        recs[100] = mk(100, 1, "a")
        recs[101] = mk(101, 100, "b")
        recs[102] = mk(102, 1, "c")
        let tree = ProcessTree.build(records: recs)
        #expect(tree.count == 1)
        #expect(tree[0].children.count == 2)
        let flat = ProcessTree.flatten(tree)
        #expect(flat.count == 4)
        #expect(ProcessTree.descendants(of: 1, in: recs).count == 3)
    }

    @Test func subtreeTotalsAggregateDescendants() {
        var recs: [pid_t: ProcessRecord] = [:]
        func mk(_ pid: pid_t, _ ppid: pid_t, _ name: String, _ mem: UInt64) -> ProcessRecord {
            var r = ProcessRecord(info: ProcessInfo(pid: pid, ppid: ppid, name: name, path: "/x", uid: 0, gid: 0, startTime: nil))
            var s = MetricSample()
            s.footprint = mem
            s.cpuTotal = Double(mem) / 1e6
            r.latest = s
            return r
        }
        recs[1] = mk(1, 0, "launchd", 100)
        recs[100] = mk(100, 1, "a", 200)
        recs[101] = mk(101, 100, "b", 300)
        recs[102] = mk(102, 1, "c", 400)
        let tree = ProcessTree.build(records: recs)
        let totals = ProcessTree.subtreeTotals(tree)
        // launchd subtree = 100+200+300+400 = 1000
        #expect(totals[1]?.footprint == 1000)
        // node "a" subtree = 200+300 = 500
        #expect(totals[100]?.footprint == 500)
        #expect(totals[101]?.footprint == 300)
        #expect(totals[102]?.footprint == 400)
        // cpu aggregates too
        #expect(abs((totals[1]?.cpuTotal ?? 0) - 0.001) < 1e-9)
    }
}
