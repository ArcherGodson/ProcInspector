// cproc.c — implementation
#include "cproc.h"
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <signal.h>
#include <sys/proc_info.h>
#include <sys/proc.h>
#include <libproc.h>
#include <sys/sysctl.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <mach/thread_act.h>
#include <mach/thread_info.h>
#include <mach-o/dyld_images.h>
#include <dlfcn.h>
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#import <objc/message.h>
#include <mach/task_info.h>
#include <stdlib.h>

static int map_kern(int kr) {
    if (kr == KERN_SUCCESS) return 0;
    return -1;
}

int cp_is_root(void) { return geteuid() == 0; }

int cp_list_all_pids(pid_t **out_pids) {
    int cap = proc_listallpids(NULL, 0);
    if (cap <= 0) { *out_pids = NULL; return cap; }
    pid_t *pids = malloc(sizeof(pid_t) * (size_t)cap);
    if (!pids) { *out_pids = NULL; return -1; }
    int n = proc_listallpids(pids, (int)(sizeof(pid_t) * (size_t)cap));
    if (n <= 0) { free(pids); *out_pids = NULL; return n; }
    *out_pids = pids;
    return n;
}

void cp_free(void *ptr) { free(ptr); }

int cp_pid_bsdinfo(pid_t pid, struct proc_bsdinfo *out) {
    int r = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, out, (int)sizeof(*out));
    return r == (int)sizeof(*out) ? 0 : -1;
}

int cp_pid_taskinfo(pid_t pid, struct proc_taskinfo *out) {
    int r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, out, (int)sizeof(*out));
    return r == (int)sizeof(*out) ? 0 : -1;
}

int cp_pid_rusage_v4(pid_t pid, struct rusage_info_v4 *out) {
    int r = proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)out);
    return r == 0 ? 0 : -1;
}

int cp_pid_path(pid_t pid, char *buf, uint32_t bufsize) {
    return proc_pidpath(pid, buf, bufsize);
}

int cp_pid_signal(pid_t pid, int sig) {
    return kill(pid, sig) == 0 ? 0 : -1;
}

int cp_pid_set_priority(pid_t pid, int nice) {
    return setpriority(PRIO_PROCESS, pid, nice) == 0 ? 0 : -1;
}

/* ---------------- FDs ---------------- */

int cp_pid_list_fds(pid_t pid, cp_fd_t **out_fds) {
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (bytes <= 0) { *out_fds = NULL; return -1; }
    struct proc_fdinfo *raw = malloc((size_t)bytes);
    if (!raw) { *out_fds = NULL; return -1; }
    int n = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw, bytes);
    if (n <= 0) { free(raw); *out_fds = NULL; return -1; }
    int count = n / (int)sizeof(struct proc_fdinfo);
    cp_fd_t *fds = malloc(sizeof(cp_fd_t) * (size_t)count);
    if (!fds) { free(raw); *out_fds = NULL; return -1; }
    for (int i = 0; i < count; i++) {
        fds[i].proc_fd = raw[i].proc_fd;
        fds[i].fd_type = raw[i].proc_fdtype;
    }
    free(raw);
    *out_fds = fds;
    return count;
}

int cp_pid_fd_vnode_info(pid_t pid, int fd, struct vnode_fdinfowithpath *out) {
    int r = proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, out, (int)sizeof(*out));
    return r > 0 ? 0 : -1;
}

int cp_pid_fd_socket_info(pid_t pid, int fd, struct socket_fdinfo *out) {
    int r = proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, out, (int)sizeof(*out));
    return r > 0 ? 0 : -1;
}

static void fmt_insi_addr(struct in_sockinfo *ini, int isLocal, char *out, size_t outsz) {
    int v6 = ini->insi_vflag == INI_IPV6;
    int port = isLocal ? ini->insi_lport : ini->insi_fport;
    if (v6) {
        char abuf[INET6_ADDRSTRLEN];
        inet_ntop(AF_INET6, isLocal ? &ini->insi_laddr.ina_6 : &ini->insi_faddr.ina_6, abuf, sizeof(abuf));
        snprintf(out, outsz, "[%s]:%d", abuf, port);
    } else {
        char abuf[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, isLocal ? &ini->insi_laddr.ina_46.i46a_addr4 : &ini->insi_faddr.ina_46.i46a_addr4,
                  abuf, sizeof(abuf));
        snprintf(out, outsz, "%s:%d", abuf, port);
    }
}

int cp_pid_fd_socket_desc(pid_t pid, int fd, char *buf, uint32_t bufsize) {
    struct socket_fdinfo si;
    memset(&si, 0, sizeof(si));
    int r = proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &si, (int)sizeof(si));
    if (r <= 0) { snprintf(buf, bufsize, "socket"); return -1; }
    const char *proto = (si.psi.soi_protocol == IPPROTO_TCP) ? "TCP" :
                         (si.psi.soi_protocol == IPPROTO_UDP) ? "UDP" : "IP";
    struct in_sockinfo *ini = (si.psi.soi_protocol == IPPROTO_TCP)
        ? &si.psi.soi_proto.pri_tcp.tcpsi_ini
        : &si.psi.soi_proto.pri_in;
    char local[128] = "?", remote[128] = "?";
    const char *state = "-";
    if (ini) {
        fmt_insi_addr(ini, 1, local, sizeof(local));
        fmt_insi_addr(ini, 0, remote, sizeof(remote));
    }
    if (si.psi.soi_protocol == IPPROTO_TCP) {
        switch (si.psi.soi_proto.pri_tcp.tcpsi_state) {
            case TSI_S_CLOSED: state = "CLOSED"; break;
            case TSI_S_LISTEN: state = "LISTEN"; break;
            case TSI_S_SYN_SENT: state = "SYN_SENT"; break;
            case TSI_S_SYN_RECEIVED: state = "SYN_RCVD"; break;
            case TSI_S_ESTABLISHED: state = "ESTABLISHED"; break;
            case TSI_S__CLOSE_WAIT: state = "CLOSE_WAIT"; break;
            case TSI_S_FIN_WAIT_1: state = "FIN_WAIT_1"; break;
            case TSI_S_CLOSING: state = "CLOSING"; break;
            case TSI_S_LAST_ACK: state = "LAST_ACK"; break;
            case TSI_S_FIN_WAIT_2: state = "FIN_WAIT_2"; break;
            case TSI_S_TIME_WAIT: state = "TIME_WAIT"; break;
            default: state = "?"; break;
        }
    } else {
        state = "-";
    }
    snprintf(buf, bufsize, "%s %s -> %s [%s]", proto, local, remote, state);
    return 0;
}

/* ---------------- Regions ---------------- */

int cp_pid_region_path(pid_t pid, uint64_t address, cp_region_t *out) {
    memset(out, 0, sizeof(*out));
    struct proc_regionwithpathinfo info;
    int r = proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, (uint64_t)address, &info, (int)sizeof(info));
    if (r <= 0) return -1;
    out->address = info.prp_prinfo.pri_address;
    out->size = info.prp_prinfo.pri_size;
    out->prot = (int)info.prp_prinfo.pri_protection;
    strncpy(out->path, info.prp_vip.vip_path, sizeof(out->path) - 1);
    out->has_path = out->path[0] != '\0';
    return 0;
}

/* ---------------- Threads ---------------- */

int cp_pid_list_threads(pid_t pid, uint64_t **out_threads, uint32_t *out_count) {
    int bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, NULL, 0);
    if (bytes <= 0) { *out_threads = NULL; *out_count = 0; return -1; }
    uint64_t *tids = malloc((size_t)bytes);
    if (!tids) { *out_threads = NULL; *out_count = 0; return -1; }
    int n = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, tids, bytes);
    if (n <= 0) { free(tids); *out_threads = NULL; *out_count = 0; return -1; }
    uint32_t count = (uint32_t)(n / (int)sizeof(uint64_t));
    *out_threads = tids;
    *out_count = count;
    return 0;
}

int cp_pid_thread_basic(pid_t pid, uint64_t thread_id, cp_thread_info_t *out) {
    memset(out, 0, sizeof(*out));
    mach_port_t task = MACH_PORT_NULL;
    if (cp_task_for_pid(pid, &task) != 0) return -1;
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t nthreads = 0;
    kern_return_t kr = task_threads(task, &threads, &nthreads);
    if (kr != KERN_SUCCESS) { mach_port_deallocate(mach_task_self(), task); return -1; }
    int found = -1;
    for (mach_msg_type_number_t i = 0; i < nthreads; i++) {
        thread_identifier_info_data_t tid;
        mach_msg_type_number_t cnt = THREAD_IDENTIFIER_INFO_COUNT;
        kr = thread_info(threads[i], THREAD_IDENTIFIER_INFO, (thread_info_t)&tid, &cnt);
        if (kr != KERN_SUCCESS) continue;
        if ((uint64_t)tid.thread_id == thread_id) { found = (int)i; break; }
    }
    if (found < 0) {
        for (unsigned i = 0; i < nthreads; i++)
            mach_port_deallocate(mach_task_self(), threads[i]);
        vm_deallocate(mach_task_self(), (vm_address_t)threads, nthreads * sizeof(thread_t));
        mach_port_deallocate(mach_task_self(), task);
        return -1;
    }
    thread_basic_info_data_t bi;
    mach_msg_type_number_t cnt = THREAD_BASIC_INFO_COUNT;
    kr = thread_info(threads[found], THREAD_BASIC_INFO, (thread_info_t)&bi, &cnt);
    if (kr == KERN_SUCCESS) {
        /* thread_basic_info times are time_value_t (sec + usec) */
        out->user_time = (uint64_t)bi.user_time.seconds * 1000000ULL + (uint64_t)bi.user_time.microseconds;
        out->system_time = (uint64_t)bi.system_time.seconds * 1000000ULL + (uint64_t)bi.system_time.microseconds;
        out->run_state = (int32_t)bi.run_state;
        out->flags = (int32_t)bi.flags;
        out->suspend_count = (int32_t)bi.suspend_count;
    }
    for (unsigned i = 0; i < nthreads; i++)
        mach_port_deallocate(mach_task_self(), threads[i]);
    vm_deallocate(mach_task_self(), (vm_address_t)threads, nthreads * sizeof(thread_t));
    mach_port_deallocate(mach_task_self(), task);
    return kr == KERN_SUCCESS ? 0 : -1;
}

/* ---------------- Process args ---------------- */

int cp_procargs(pid_t pid, void **out_buf, size_t *out_len) {
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size == 0) return -1;
    void *buf = malloc(size);
    if (!buf) return -1;
    if (sysctl(mib, 3, buf, &size, NULL, 0) != 0) { free(buf); return -1; }
    *out_buf = buf;
    *out_len = size;
    return 0;
}

/* ---------------- Timebase ---------------- */

void cp_timebase(uint32_t *numer, uint32_t *denom) {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    *numer = tb.numer;
    *denom = tb.denom;
}

uint64_t cp_mach_absolute_time(void) { return mach_absolute_time(); }

/* ---------------- IOKit GPU ---------------- */

#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

static void extract_pid_dict(CFDictionaryRef dict, pid_t *pids, double *utils,
                             uint64_t *vrams, uint32_t *count, uint32_t cap) {
    /* PerformanceStatistics / AppUsage dicts: keys may be pid strings or CFNumber. */
    CFIndex n = CFDictionaryGetCount(dict);
    CFTypeRef *keys = malloc(sizeof(CFTypeRef) * (size_t)n);
    CFTypeRef *vals = malloc(sizeof(CFTypeRef) * (size_t)n);
    CFDictionaryGetKeysAndValues(dict, keys, vals);
    for (CFIndex i = 0; i < n && *count < cap; i++) {
        pid_t pid = -1;
        if (CFGetTypeID(keys[i]) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)keys[i], kCFNumberIntType, &pid);
        } else if (CFGetTypeID(keys[i]) == CFStringGetTypeID()) {
            char kb[64];
            if (CFStringGetCString((CFStringRef)keys[i], kb, sizeof(kb), kCFStringEncodingUTF8))
                pid = (pid_t)atoi(kb);
        }
        if (pid <= 0) continue;
        double util = 0; uint64_t vram = 0;
        if (CFGetTypeID(vals[i]) == CFDictionaryGetTypeID()) {
            CFDictionaryRef vd = (CFDictionaryRef)vals[i];
            CFTypeRef u = CFDictionaryGetValue(vd, CFSTR("gpu-util"));
            if (!u) u = CFDictionaryGetValue(vd, CFSTR("utilization"));
            if (u && CFGetTypeID(u) == CFNumberGetTypeID())
                CFNumberGetValue((CFNumberRef)u, kCFNumberDoubleType, &util);
            CFTypeRef m = CFDictionaryGetValue(vd, CFSTR("vram"));
            if (!m) m = CFDictionaryGetValue(vd, CFSTR("memory"));
            if (m && CFGetTypeID(m) == CFNumberGetTypeID()) {
                double dv; CFNumberGetValue((CFNumberRef)m, kCFNumberDoubleType, &dv);
                vram = (uint64_t)dv;
            }
        } else if (CFGetTypeID(vals[i]) == CFNumberGetTypeID()) {
            double dv; CFNumberGetValue((CFNumberRef)vals[i], kCFNumberDoubleType, &dv);
            util = dv;
        }
        pids[*count] = pid; utils[*count] = util; vrams[*count] = vram;
        (*count)++;
    }
    free(keys); free(vals);
}

int cp_gpu_stats(cp_gpu_stats_t *out) {
    memset(out, 0, sizeof(*out));
    io_iterator_t it = 0;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault,
        IOServiceMatching("IOAccelerator"), &it);
    if (kr != KERN_SUCCESS) return -1;
    io_object_t svc;
    double total_util = 0; uint64_t total_vram = 0;
    uint32_t cap = 512, count = 0;
    pid_t *pids = malloc(sizeof(pid_t) * cap);
    double *utils = malloc(sizeof(double) * cap);
    uint64_t *vrams = malloc(sizeof(uint64_t) * cap);
    while ((svc = IOIteratorNext(it)) != 0) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS) {
            /* aggregate */
            CFTypeRef ps = CFDictionaryGetValue(props, CFSTR("PerformanceStatistics"));
            if (ps && CFGetTypeID(ps) == CFDictionaryGetTypeID()) {
                CFDictionaryRef pd = (CFDictionaryRef)ps;
                CFTypeRef u = CFDictionaryGetValue(pd, CFSTR("Device Utilization %"));
                if (u && CFGetTypeID(u) == CFNumberGetTypeID()) {
                    double dv; CFNumberGetValue((CFNumberRef)u, kCFNumberDoubleType, &dv);
                    total_util += dv;
                }
                CFTypeRef mem = CFDictionaryGetValue(pd, CFSTR("In use system memory"));
                if (mem && CFGetTypeID(mem) == CFNumberGetTypeID()) {
                    double dv; CFNumberGetValue((CFNumberRef)mem, kCFNumberDoubleType, &dv);
                    total_vram += (uint64_t)dv;
                }
                CFTypeRef au = CFDictionaryGetValue(pd, CFSTR("AppUsage"));
                if (au && CFGetTypeID(au) == CFDictionaryGetTypeID())
                    extract_pid_dict((CFDictionaryRef)au, pids, utils, vrams, &count, cap);
            }
            CFRelease(props);
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(it);
    out->gpu_utilization = total_util;
    out->vram_bytes = total_vram;
    out->pids = pids; out->utils = utils; out->vrams = vrams;
    out->count = count;
    return 0;
}

void cp_gpu_stats_free(cp_gpu_stats_t *s) {
    free(s->pids); free(s->utils); free(s->vrams);
    memset(s, 0, sizeof(*s));
}

/* ---------------- NetworkStatistics (private C API) ---------------- */
/*
 * The legacy ObjC `NStatManager` class no longer exists; the live API is a
 * set of C functions in the private NetworkStatistics.framework:
 *   NStatManagerCreate(allocator, queue, ^(source, event))
 *   NStatManagerAddAllTCP / AddAllUDP / QueryAllSources(+Descriptions)
 *   NStatSourceSet{Description,Counts,Removed}Block
 * Descriptions carry the owning pid; counts carry cumulative rx/tx bytes.
 * We keep a persistent manager and aggregate counts per pid; the snapshot
 * function returns the latest accumulated counters (non-blocking).
 */

typedef void *(*NStatMgrCreateFn)(CFAllocatorRef, dispatch_queue_t, void (^)(void *, int));
typedef void (*NStatMgrVoidFn)(void *);
typedef void (*NStatMgrFlagsFn)(void *, uint32_t);
typedef int  (*NStatMgrIntFn)(void *);
typedef void (*NStatMgrQueryFn)(void *, void (^)(void));
typedef void (*NStatSrcDescBlockFn)(void *, void (^)(NSDictionary *));
typedef void (*NStatSrcCountsBlockFn)(void *, void (^)(NSDictionary *));
typedef void (*NStatSrcVoidBlockFn)(void *, void (^)(void));
typedef void (*NStatSrcQueryFn)(void *);

static struct {
    NStatMgrCreateFn create;
    NStatMgrVoidFn destroy;
    NStatMgrFlagsFn setFlags;
    NStatMgrIntFn addTCP, addUDP;
    NStatMgrQueryFn queryAll, queryAllDesc;
    NStatSrcDescBlockFn setDescBlock;
    NStatSrcCountsBlockFn setCountsBlock;
    NStatSrcVoidBlockFn setRemovedBlock;
    NStatSrcQueryFn queryDesc, queryCounts;
} nstat = {0};

static dispatch_queue_t nstatQ;
static void *nstatMgr;
static NSMutableDictionary *nstatSources; /* src ptr -> @{desc, counts} */
static BOOL nstatBooted;
static NSString *nstatKeyPID, *nstatKeyRX, *nstatKeyTX;

static NSString *nstat_resolve_key(const char *sym, NSString *fallback) {
    CFStringRef *p = dlsym(RTLD_DEFAULT, sym);
    return (p && *p) ? (__bridge NSString *)*p : fallback;
}

static void nstat_boot(void) {
    if (nstatBooted) return;
    nstatBooted = YES;
    void *h = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics",
                     RTLD_LAZY | RTLD_GLOBAL);
    if (!h) h = dlopen("/System/Library/Frameworks/NetworkStatistics.framework/NetworkStatistics",
                      RTLD_LAZY | RTLD_GLOBAL);
    if (!h) return;
#define NSYM(field, name) field = (void *)dlsym(h, name)
    NSYM(nstat.create, "NStatManagerCreate");
    NSYM(nstat.destroy, "NStatManagerDestroy");
    NSYM(nstat.setFlags, "NStatManagerSetFlags");
    NSYM(nstat.addTCP, "NStatManagerAddAllTCP");
    NSYM(nstat.addUDP, "NStatManagerAddAllUDP");
    NSYM(nstat.queryAll, "NStatManagerQueryAllSources");
    NSYM(nstat.queryAllDesc, "NStatManagerQueryAllSourcesDescriptions");
    NSYM(nstat.setDescBlock, "NStatSourceSetDescriptionBlock");
    NSYM(nstat.setCountsBlock, "NStatSourceSetCountsBlock");
    NSYM(nstat.setRemovedBlock, "NStatSourceSetRemovedBlock");
    NSYM(nstat.queryDesc, "NStatSourceQueryDescription");
    NSYM(nstat.queryCounts, "NStatSourceQueryCounts");
#undef NSYM
    if (!nstat.create || !nstat.addTCP || !nstat.addUDP ||
        !nstat.setDescBlock || !nstat.setCountsBlock || !nstat.setRemovedBlock) return;

    nstatKeyPID = nstat_resolve_key("kNStatSrcKeyPID", @"pid");
    nstatKeyRX = nstat_resolve_key("kNStatSrcKeyRxBytes", @"rxBytes");
    nstatKeyTX = nstat_resolve_key("kNStatSrcKeyTxBytes", @"txBytes");

    nstatQ = dispatch_queue_create("procinspector.nstat", DISPATCH_QUEUE_SERIAL);
    nstatSources = [NSMutableDictionary dictionary];

    nstatMgr = nstat.create(kCFAllocatorDefault, nstatQ, ^(void *src, int event) {
        NSValue *key = [NSValue valueWithPointer:src];
        @synchronized(nstatSources) {
            nstatSources[key] = [NSMutableDictionary dictionary];
        }
        nstat.setDescBlock(src, ^(NSDictionary *desc) {
            @synchronized(nstatSources) {
                NSMutableDictionary *e = nstatSources[key];
                if (e) e[@"desc"] = desc;
            }
        });
        nstat.setCountsBlock(src, ^(NSDictionary *counts) {
            @synchronized(nstatSources) {
                NSMutableDictionary *e = nstatSources[key];
                if (e) e[@"counts"] = counts;
            }
        });
        nstat.setRemovedBlock(src, ^{
            @synchronized(nstatSources) {
                [nstatSources removeObjectForKey:key];
            }
        });
        if (nstat.queryDesc) nstat.queryDesc(src);
        if (nstat.queryCounts) nstat.queryCounts(src);
    });
    if (!nstatMgr) return;
    if (nstat.setFlags) nstat.setFlags(nstatMgr, 0);
    nstat.addTCP(nstatMgr);
    nstat.addUDP(nstatMgr);
}

int cp_nstat_available(void) {
    static int avail = -1;
    if (avail < 0) {
        nstat_boot();
        avail = nstatMgr ? 1 : 0;
    }
    return avail;
}

int cp_nstat_snapshot(pid_t **out_pids, uint64_t **out_rx, uint64_t **out_tx, uint32_t *out_count) {
    *out_pids = NULL; *out_rx = NULL; *out_tx = NULL; *out_count = 0;
    if (cp_nstat_available() != 1) return -1;

    /* Ask the kernel for fresh counts; results arrive via the blocks above
       on nstatQ and are picked up on the next snapshot. */
    if (nstat.queryAll) nstat.queryAll(nstatMgr, ^{});
    if (nstat.queryAllDesc) nstat.queryAllDesc(nstatMgr, ^{});

    @synchronized(nstatSources) {
        NSUInteger n = nstatSources.count;
        if (n == 0 || n > 200000) return -1;
        pid_t *pids = calloc(n, sizeof(pid_t));
        uint64_t *rx = calloc(n, sizeof(uint64_t));
        uint64_t *tx = calloc(n, sizeof(uint64_t));
        if (!pids || !rx || !tx) { free(pids); free(rx); free(tx); return -1; }
        uint32_t count = 0;
        for (NSValue *key in nstatSources) {
            NSDictionary *e = nstatSources[key];
            NSDictionary *desc = e[@"desc"];
            NSDictionary *counts = e[@"counts"];
            NSNumber *pn = desc[nstatKeyPID];
            long pid = pn ? [pn longValue] : 0;
            if (pid <= 0) continue;
            uint64_t rxv = [counts[nstatKeyRX] unsignedLongLongValue];
            uint64_t txv = [counts[nstatKeyTX] unsignedLongLongValue];
            int found = -1;
            for (uint32_t j = 0; j < count; j++) if (pids[j] == (pid_t)pid) { found = (int)j; break; }
            if (found < 0 && count < n) { found = (int)count++; pids[found] = (pid_t)pid; }
            if (found >= 0) { rx[found] += rxv; tx[found] += txv; }
        }
        *out_pids = pids; *out_rx = rx; *out_tx = tx; *out_count = count;
        return 0;
    }
}

void cp_nstat_free(void *p) { free(p); }

/* ---------------- Dyld introspection ---------------- */

int cp_task_for_pid(pid_t pid, mach_port_t *out_task) {
    kern_return_t kr = task_for_pid(mach_task_self(), pid, out_task);
    return map_kern(kr);
}

int cp_task_read(mach_port_t task, uint64_t addr, void *buf, uint64_t size, uint64_t *out_read) {
    mach_vm_size_t got = 0;
    kern_return_t kr = mach_vm_read_overwrite(task, addr, (mach_vm_size_t)size,
                                            (mach_vm_address_t)buf, &got);
    if (out_read) *out_read = (uint64_t)got;
    return map_kern(kr);
}

int cp_dyld_image_count(mach_port_t task, uint64_t *out_count, uint64_t **out_addrs,
                        uint64_t **out_sizes, char ***out_paths, uint32_t max_images) {
    struct task_dyld_info dyld;
    mach_msg_type_number_t cnt = TASK_DYLD_INFO_COUNT;
    kern_return_t kr = task_info(task, TASK_DYLD_INFO, (task_info_t)&dyld, &cnt);
    if (kr != KERN_SUCCESS) return -1;
    uint64_t all_addr = dyld.all_image_info_addr;
    (void)dyld.all_image_info_size;
    if (all_addr == 0) return -1;
    struct dyld_all_image_infos infos;
    uint64_t read = 0;
    if (cp_task_read(task, all_addr, &infos, sizeof(infos), &read) != 0) return -1;
    uint32_t n = (uint32_t)infos.infoArrayCount;
    if (n > max_images) n = max_images;
    struct dyld_image_info *arr = calloc(n, sizeof(struct dyld_image_info));
    if (!arr) return -1;
    if (cp_task_read(task, (uint64_t)infos.infoArray, arr, (uint64_t)n * sizeof(struct dyld_image_info), &read) != 0) {
        free(arr); return -1;
    }
    uint64_t *addrs = malloc(sizeof(uint64_t) * n);
    uint64_t *sizes = malloc(sizeof(uint64_t) * n);
    char **paths = calloc(n, sizeof(char *));
    for (uint32_t i = 0; i < n; i++) {
        addrs[i] = (uint64_t)arr[i].imageLoadAddress;
        /* path address */
        char pbuf[4096];
        memset(pbuf, 0, sizeof(pbuf));
        uint64_t got = 0;
        if (cp_task_read(task, (uint64_t)arr[i].imageFilePath, pbuf, sizeof(pbuf) - 1, &got) == 0) {
            paths[i] = strdup(pbuf);
        }
        sizes[i] = 0;
    }
    free(arr);
    *out_count = n; *out_addrs = addrs; *out_sizes = sizes; *out_paths = paths;
    return 0;
}

void cp_free_images(uint64_t *addrs, uint64_t *sizes, char **paths, uint32_t count) {
    for (uint32_t i = 0; i < count; i++) free(paths[i]);
    free(addrs); free(sizes); free(paths);
}
