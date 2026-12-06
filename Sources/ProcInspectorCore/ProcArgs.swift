import Foundation
import CProcInspector

/// Parses KERN_PROCARGS2 output: [argc(int32)][exec_path\0][padding][argv\0...][env\0...]
public enum ProcArgs {

    public struct Result: Sendable {
        public var executablePath: String
        public var arguments: [String]
        public var environment: [String: String]
    }

    /// Best-effort parse of a process's argv/envp. Returns nil if inaccessible.
    public static func parse(pid: pid_t) -> Result? {
        var buf: UnsafeMutableRawPointer?
        var len = 0
        guard cp_procargs(pid, &buf, &len) == 0, let base = buf, len > 0 else { return nil }
        defer { cp_free(base) }
        return parse(buffer: base.assumingMemoryBound(to: UInt8.self), length: len)
    }

    /// Parse a raw KERN_PROCARGS2 buffer (exposed for tests).
    public static func parse(buffer: UnsafePointer<UInt8>, length: Int) -> Result? {
        guard length > 4 else { return nil }
        var off = 0
        // argc (int32, native endian)
        let argc = buffer.withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }
        _ = argc
        off = MemoryLayout<Int32>.size

        func readCString(_ start: Int) -> (String, Int)? {
            var i = start
            while i < length && buffer[i] != 0 { i += 1 }
            guard i < length else { return nil }
            let s = String(bytes: UnsafeBufferPointer(start: buffer + start, count: i - start), encoding: .utf8) ?? ""
            return (s, i + 1)
        }

        // exec path
        guard let (execPath, afterPath) = readCString(off) else { return nil }
        off = afterPath
        // skip trailing NUL padding after exec path
        while off < length && buffer[off] == 0 { off += 1 }
        guard off < length else {
            return Result(executablePath: execPath, arguments: [], environment: [:])
        }

        // argv strings until we've collected argc entries (argc includes argv[0])
        var args: [String] = []
        let guardCount = argc > 0 ? Int(argc) : 64
        while off < length && args.count < guardCount {
            guard let (s, next) = readCString(off) else { break }
            off = next
            if s.isEmpty { break }
            args.append(s)
        }
        // skip NULs between argv and envp
        while off < length && buffer[off] == 0 { off += 1 }

        var env: [String: String] = [:]
        while off < length {
            guard let (s, next) = readCString(off) else { break }
            off = next
            if s.isEmpty { break }
            if let eq = s.firstIndex(of: "=") {
                let k = String(s[..<eq]); let v = String(s[s.index(after: eq)...])
                env[k] = v
            }
        }
        return Result(executablePath: execPath, arguments: args, environment: env)
    }
}
