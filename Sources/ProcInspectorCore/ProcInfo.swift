import Foundation
import CProcInspector

/// Thin Swift wrapper over libproc process enumeration and per-pid info.
public enum ProcInfo {

    /// All pids currently alive.
    public static func allPids() -> [pid_t] {
        var pids: UnsafeMutablePointer<pid_t>?
        let n = cp_list_all_pids(&pids)
        guard n > 0, let p = pids else { return [] }
        defer { cp_free(p) }
        return Array(UnsafeBufferPointer(start: p, count: Int(n)))
    }

    /// PROC_PIDTBSDINFO for a pid; nil if inaccessible (SIP/permission).
    public static func bsdInfo(_ pid: pid_t) -> (name: String, ppid: pid_t, uid: uid_t, gid: gid_t, startSec: Int, startUsec: Int32)? {
        var bi = proc_bsdinfo()
        guard cp_pid_bsdinfo(pid, &bi) == 0 else { return nil }
        let name = withUnsafeBytes(of: bi.pbi_name) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }.map { UInt8($0) }
            return String(bytes: bytes, encoding: .utf8) ?? "?"
        }
        return (name, pid_t(bi.pbi_ppid), uid_t(bi.pbi_uid), gid_t(bi.pbi_gid),
                Int(bi.pbi_start_tvsec), Int32(bi.pbi_start_tvusec))
    }

    /// PROC_PIDTASKINFO.
    public static func taskInfo(_ pid: pid_t) -> proc_taskinfo? {
        var ti = proc_taskinfo()
        guard cp_pid_taskinfo(pid, &ti) == 0 else { return nil }
        return ti
    }

    /// RUSAGE_INFO_V4.
    public static func rusage(_ pid: pid_t) -> rusage_info_v4? {
        var ru = rusage_info_v4()
        guard cp_pid_rusage_v4(pid, &ru) == 0 else { return nil }
        return ru
    }

    /// Executable path.
    public static func path(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let n = cp_pid_path(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return "" }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func signal(_ pid: pid_t, _ sig: Int32) -> Bool {
        cp_pid_signal(pid, sig) == 0
    }

    public static func setPriority(_ pid: pid_t, nice: Int32) -> Bool {
        cp_pid_set_priority(pid, nice) == 0
    }

    /// Total CPU time (user+system) in mach absolute-time ticks from taskinfo.
    public static func cpuTimeTicks(_ pid: pid_t) -> (user: UInt64, system: UInt64)? {
        guard let ti = taskInfo(pid) else { return nil }
        return (UInt64(ti.pti_total_user), UInt64(ti.pti_total_system))
    }

    public static func faults(_ pid: pid_t) -> UInt64? {
        taskInfo(pid).map { UInt64($0.pti_faults) }
    }

    public static func virtualSize(_ pid: pid_t) -> UInt64? {
        taskInfo(pid).map { UInt64($0.pti_virtual_size) }
    }

    /// PTY/tty name etc not needed. Socket count helper via fd list.
    public static func socketCount(_ pid: pid_t) -> Int {
        var fds: UnsafeMutablePointer<cp_fd_t>?
        let n = cp_pid_list_fds(pid, &fds)
        guard n > 0, let f = fds else { return 0 }
        defer { cp_free(f) }
        let buf = UnsafeBufferPointer(start: f, count: Int(n))
        return buf.reduce(0) { $0 + ($1.fd_type == UInt32(bitPattern: Int32(PROX_FDTYPE_SOCKET)) ? 1 : 0) }
    }
}
