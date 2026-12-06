import Foundation
import CProcInspector

/// On-demand deep inspection of a single process.
/// All queries are best-effort: SIP-protected processes return partial/empty data.
public enum DeepInspector {

    // MARK: - File descriptors

    public enum FDType: String, Sendable {
        case vnode, socket, pipe, kqueue, shm, event, channel, nexus, atalk, netpolicy, psem, unknown
        public init(raw: UInt32) {
            switch raw {
            case UInt32(PROX_FDTYPE_VNODE): self = .vnode
            case UInt32(PROX_FDTYPE_SOCKET): self = .socket
            case UInt32(PROX_FDTYPE_PIPE): self = .pipe
            case UInt32(PROX_FDTYPE_KQUEUE): self = .kqueue
            case UInt32(PROX_FDTYPE_PSHM): self = .shm
            case UInt32(PROX_FDTYPE_PSEM): self = .psem
            case UInt32(PROX_FDTYPE_FSEVENTS): self = .event
            case UInt32(PROX_FDTYPE_CHANNEL): self = .channel
            case UInt32(PROX_FDTYPE_NEXUS): self = .nexus
            case UInt32(PROX_FDTYPE_ATALK): self = .atalk
            case UInt32(PROX_FDTYPE_NETPOLICY): self = .netpolicy
            default: self = .unknown
            }
        }
    }

    public struct FileDescriptor: Sendable, Identifiable {
        public var id: Int32 { fd }
        public var fd: Int32
        public var type: FDType
        public var detail: String      // path or socket description
        public var socketInfo: SocketDetail?

        public struct SocketDetail: Sendable {
            public var proto: String      // "TCP"/"UDP"
            public var local: String      // "ip:port"
            public var remote: String
            public var state: String
        }
    }

    /// Enumerate all open FDs of a process.
    public static func fileDescriptors(pid: pid_t) -> [FileDescriptor] {
        var fds: UnsafeMutablePointer<cp_fd_t>?
        let n = cp_pid_list_fds(pid, &fds)
        guard n > 0, let f = fds else { return [] }
        defer { cp_free(f) }
        let buf = UnsafeBufferPointer(start: f, count: Int(n))
        var result: [FileDescriptor] = []
        result.reserveCapacity(Int(n))
        for item in buf {
            let fd = item.proc_fd
            let type = FDType(raw: item.fd_type)
            var detail = ""
            switch type {
            case .vnode:
                var vi = vnode_fdinfowithpath()
                if cp_pid_fd_vnode_info(pid, fd, &vi) == 0 {
                    detail = withUnsafeBytes(of: vi.pvip.vip_path) { raw in
                        let bytes = raw.prefix { $0 != 0 }.map { UInt8($0) }
                        return String(bytes: bytes, encoding: .utf8) ?? ""
                    }
                }
            case .socket:
                var sbuf = [CChar](repeating: 0, count: 512)
                if cp_pid_fd_socket_desc(pid, fd, &sbuf, UInt32(sbuf.count)) == 0 {
                    detail = String(decoding: sbuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                } else {
                    detail = "socket"
                }
            case .pipe: detail = "pipe"
            case .kqueue: detail = "kqueue"
            case .shm: detail = "shared memory"
            case .event: detail = "file events"
            case .channel: detail = "channel"
            case .nexus: detail = "nexus"
            case .atalk: detail = "appletalk"
            case .netpolicy: detail = "netpolicy"
            case .psem: detail = "semaphore"
            case .unknown: detail = "fd type \(item.fd_type)"
            }
            result.append(FileDescriptor(fd: fd, type: type, detail: detail, socketInfo: nil))
        }
        return result.sorted { $0.fd < $1.fd }
    }

    // MARK: - Memory regions / dylibs

    public struct Region: Sendable, Identifiable {
        public var id: UInt64 { address }
        public var address: UInt64
        public var size: UInt64
        public var path: String
        public var prot: Int
        public var isDyld: Bool { !path.isEmpty }
    }

    /// Enumerate memory regions that have a file backing (dylibs/frameworks/executables).
    /// Walks vm regions via the task port (when permitted) and resolves each region's
    /// backing path via PROC_PIDREGIONPATHINFO. Falls back to executable path only.
    public static func regions(pid: pid_t) -> [Region] {
        var task: mach_port_t = 0
        guard cp_task_for_pid(pid, &task) == 0 else {
            let path = ProcInfo.path(pid)
            guard !path.isEmpty else { return [] }
            return [Region(address: 0, size: 0, path: path, prot: 0)]
        }
        defer { mach_port_deallocate(mach_task_self_, task) }
        return walkRegions(task: task, pid: pid)
    }

    /// Walk all VM regions of `task`; for each region try PROC_PIDREGIONPATHINFO
    /// and keep regions with a backing path.
    static func walkRegions(task: mach_port_t, pid: pid_t) -> [Region] {
        var result: [Region] = []
        var address = mach_vm_address_t(0)
        var size = mach_vm_size_t(0)
        var info = vm_region_basic_info_data_64_t()
        var count = mach_msg_type_number_t(mach_msg_type_number_t(MemoryLayout<vm_region_basic_info_data_64_t>.size / MemoryLayout<integer_t>.size))
        var iterations = 0
        while iterations < 100_000 {
            iterations += 1
            count = mach_msg_type_number_t(mach_msg_type_number_t(MemoryLayout<vm_region_basic_info_data_64_t>.size / MemoryLayout<integer_t>.size))
            var objName = mach_port_t(0)
            let kr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { ib in
                    mach_vm_region(task, &address, &size, VM_REGION_BASIC_INFO_64,
                                   ib, &count, &objName)
                }
            }
            if kr != KERN_SUCCESS { break }
            if size > 0 {
                var rp = cp_region_t()
                if cp_pid_region_path(pid, UInt64(address), &rp) == 0 && rp.has_path != 0 {
                    let path = withUnsafeBytes(of: rp.path) { raw in
                        let bytes = raw.prefix { $0 != 0 }.map { UInt8($0) }
                        return String(bytes: bytes, encoding: .utf8) ?? ""
                    }
                    result.append(Region(address: UInt64(address), size: UInt64(size),
                                         path: path, prot: Int(rp.prot)))
                }
                let next = UInt64(address) &+ UInt64(size)
                if next <= UInt64(address) { break }
                address = mach_vm_address_t(next)
            } else {
                break
            }
        }
        return result
    }

    // MARK: - Threads

    public struct ThreadInfo: Sendable, Identifiable {
        public var id: UInt64 { threadId }
        public var threadId: UInt64
        public var userTime: UInt64   // mach ticks
        public var systemTime: UInt64
        public var runState: Int32
        public var suspendCount: Int32
        public var stateName: String {
            switch runState {
            case 1: return "Running"
            case 2: return "Stopped"
            case 3: return "Waiting"
            case 4: return "Suspended"
            case 5: return "Uninterruptible"
            default: return "state \(runState)"
            }
        }
    }

    public static func threads(pid: pid_t) -> [ThreadInfo] {
        var tids: UnsafeMutablePointer<UInt64>?
        var count: UInt32 = 0
        guard cp_pid_list_threads(pid, &tids, &count) == 0, let t = tids else { return [] }
        defer { cp_free(t) }
        let buf = UnsafeBufferPointer(start: t, count: Int(count))
        var result: [ThreadInfo] = []
        result.reserveCapacity(buf.count)
        for tid in buf {
            var ti = cp_thread_info_t()
            if cp_pid_thread_basic(pid, tid, &ti) == 0 {
                result.append(ThreadInfo(threadId: tid, userTime: ti.user_time,
                                         systemTime: ti.system_time, runState: ti.run_state,
                                         suspendCount: ti.suspend_count))
            } else {
                result.append(ThreadInfo(threadId: tid, userTime: 0, systemTime: 0,
                                         runState: -1, suspendCount: 0))
            }
        }
        return result
    }

    // MARK: - Strings

    /// Extract printable strings (min length 4) from a file.
    public static func strings(fromFile path: String, minLength: Int = 4, maxResults: Int = 50_000) -> [String] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return [] }
        return extractStrings(data: data, minLength: minLength, maxResults: maxResults)
    }

    /// Extract printable strings from raw memory data.
    public static func strings(from data: Data, minLength: Int = 4, maxResults: Int = 50_000) -> [String] {
        extractStrings(data: data, minLength: minLength, maxResults: maxResults)
    }

    private static func extractStrings(data: Data, minLength: Int, maxResults: Int) -> [String] {
        var result: [String] = []
        result.reserveCapacity(min(maxResults, 4096))
        var current = [UInt8]()
        current.reserveCapacity(256)
        for byte in data {
            if byte >= 0x20 && byte < 0x7F {
                current.append(byte)
            } else {
                if current.count >= minLength {
                    if let s = String(bytes: current, encoding: .utf8) {
                        result.append(s)
                        if result.count >= maxResults { return result }
                    }
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.count >= minLength, let s = String(bytes: current, encoding: .utf8) {
            result.append(s)
        }
        return result
    }

    /// Read process memory via task port and extract strings (requires permissions).
    public static func stringsFromMemory(pid: pid_t, maxBytes: UInt64 = 64 * 1024 * 1024) -> [String] {
        var task: mach_port_t = 0
        guard cp_task_for_pid(pid, &task) == 0 else { return [] }
        defer { mach_port_deallocate(mach_task_self_, task) }

        // Walk regions via mach_vm_region and read readable ones up to maxBytes.
        var result: [String] = []
        var address = mach_vm_address_t(0)
        var size = mach_vm_size_t(0)
        var info = vm_region_basic_info_data_64_t()
        var count = mach_msg_type_number_t(mach_msg_type_number_t(MemoryLayout<vm_region_basic_info_data_64_t>.size / MemoryLayout<integer_t>.size))
        var readTotal: UInt64 = 0
        var iterations = 0
        var seenAddrs = Set<UInt64>()
        while iterations < 20_000 && readTotal < maxBytes {
            iterations += 1
            count = mach_msg_type_number_t(mach_msg_type_number_t(MemoryLayout<vm_region_basic_info_data_64_t>.size / MemoryLayout<integer_t>.size))
            var objName = mach_port_t(0)
            let kr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { ib in
                    mach_vm_region(task, &address, &size, VM_REGION_BASIC_INFO_64,
                                   ib, &count, &objName)
                }
            }
            if kr != KERN_SUCCESS { break }
            let prot = info.protection
            let readable = (prot & VM_PROT_READ) != 0
            let key = UInt64(address)
            if readable && size > 0 && size <= 16 * 1024 * 1024 && !seenAddrs.contains(key) {
                seenAddrs.insert(key)
                let want = min(UInt64(size), maxBytes - readTotal)
                var buf = [UInt8](repeating: 0, count: Int(want))
                var got: UInt64 = 0
                if cp_task_read(task, UInt64(address), &buf, want, &got) == 0 && got > 0 {
                    let chunk = Data(bytes: buf, count: Int(got))
                    result.append(contentsOf: extractStrings(data: chunk, minLength: 6, maxResults: 20_000))
                    readTotal += got
                    if result.count > 200_000 { break }
                }
            }
            if size == 0 { break }
            let next = UInt64(address) &+ UInt64(size)
            if next <= UInt64(address) { break }
            address = mach_vm_address_t(next)
        }
        return result
    }
}
