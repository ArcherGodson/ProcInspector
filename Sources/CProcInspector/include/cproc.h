// cproc.h — Low-level C wrappers over macOS system APIs for ProcInspector.
// All functions return 0 on success and set *err to errno on failure
// (KERN_* codes are mapped to errno-style values where applicable).
#ifndef CPROC_H
#define CPROC_H

#include <sys/types.h>
#include <stdint.h>
#include <stddef.h>
#include <mach/mach.h>
#include <libproc.h>
#include <sys/sysctl.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---------------- Process enumeration & info ---------------- */

/* Number of pids written. Returns count or -1 on error. */
int cp_list_all_pids(pid_t **out_pids);
void cp_free(void *ptr);

/* PROC_PIDTBSDINFO: name, ppid, uid/gid, start time. */
int cp_pid_bsdinfo(pid_t pid, struct proc_bsdinfo *out);
/* PROC_PIDTASKINFO: cpu times, faults, virtual size. */
int cp_pid_taskinfo(pid_t pid, struct proc_taskinfo *out);
/* RUSAGE_INFO_V4: footprint, rss, disk io, wakeups. */
int cp_pid_rusage_v4(pid_t pid, struct rusage_info_v4 *out);
/* Executable path (PROC_PIDPATHINFO). Returns length or -1. */
int cp_pid_path(pid_t pid, char *buf, uint32_t bufsize);
/* Signal a process. */
int cp_pid_signal(pid_t pid, int sig);
/* Set priority (renice). */
int cp_pid_set_priority(pid_t pid, int nice);

/* ---------------- File descriptors ---------------- */

typedef struct {
    int32_t proc_fd;
    uint32_t fd_type;
} cp_fd_t;

/* List FDs of pid. Returns count or -1. out must be freed with cp_free. */
int cp_pid_list_fds(pid_t pid, cp_fd_t **out_fds);
/* Vnode path info for a fd. */
int cp_pid_fd_vnode_info(pid_t pid, int fd, struct vnode_fdinfowithpath *out);
/* Socket info for a fd. */
int cp_pid_fd_socket_info(pid_t pid, int fd, struct socket_fdinfo *out);

/* Describe a socket fd as text: "TCP 127.0.0.1:8080 -> 1.2.3.4:443 [ESTABLISHED]".
   Writes into buf (size bufsize). Returns 0 on success. */
int cp_pid_fd_socket_desc(pid_t pid, int fd, char *buf, uint32_t bufsize);

/* ---------------- Regions / dylibs ---------------- */

typedef struct {
    uint64_t address;
    uint64_t size;
    char path[1024];
    int prot;
    int has_path;
} cp_region_t;

/* Region path info for a memory region. */
int cp_pid_region_path(pid_t pid, uint64_t address, cp_region_t *out);

/* ---------------- Threads ---------------- */

typedef struct {
    uint64_t user_time;   /* mach absolute time */
    uint64_t system_time; /* mach absolute time */
    int32_t  run_state;
    int32_t  flags;
    int32_t  suspend_count;
} cp_thread_info_t;

/* List thread ids for pid. Returns count or -1. */
int cp_pid_list_threads(pid_t pid, uint64_t **out_threads, uint32_t *count);
/* thread_info for a thread id (requires task port; best effort). */
int cp_pid_thread_basic(pid_t pid, uint64_t thread_id, cp_thread_info_t *out);

/* ---------------- Process arguments / environment ---------------- */

/* Returns malloc'd buffer + length containing KERN_PROCARGS2 data. */
int cp_procargs(pid_t pid, void **out_buf, size_t *out_len);

/* ---------------- Mach timebase ---------------- */

void cp_timebase(uint32_t *numer, uint32_t *denom);
uint64_t cp_mach_absolute_time(void);

/* ---------------- IOKit GPU ---------------- */

typedef struct {
    double gpu_utilization; /* percent, aggregate */
    uint64_t vram_bytes;    /* aggregate allocated */
    /* per-pid table: pid -> (util, vram). count entries filled. */
    pid_t *pids;
    double *utils;
    uint64_t *vrams;
    uint32_t count;
} cp_gpu_stats_t;

int cp_gpu_stats(cp_gpu_stats_t *out);
void cp_gpu_stats_free(cp_gpu_stats_t *s);

/* ---------------- NetworkStatistics (dynamic, optional) ---------------- */

/* Returns 1 if NStatManager class is available. */
int cp_nstat_available(void);
/* Snapshot per-pid network byte counters. Returns count or -1.
   out arrays must be freed by caller. */
int cp_nstat_snapshot(pid_t **out_pids, uint64_t **out_rx, uint64_t **out_tx, uint32_t *out_count);
void cp_nstat_free(void *p);

/* ---------------- Dyld / task introspection ---------------- */

/* Get task port for pid (best effort). */
int cp_task_for_pid(pid_t pid, mach_port_t *out_task);
/* Read dyld_all_image_infos via task port. Returns mach error or 0. */
int cp_dyld_image_count(mach_port_t task, uint64_t *out_count, uint64_t **out_addrs,
                        uint64_t **out_sizes, char ***out_paths, uint32_t max_images);
void cp_free_images(uint64_t *addrs, uint64_t *sizes, char **paths, uint32_t count);
/* Read raw memory region. */
int cp_task_read(mach_port_t task, uint64_t addr, void *buf, uint64_t size, uint64_t *out_read);

/* SIP / entitlement helpers. */
int cp_is_root(void);

#ifdef __cplusplus
}
#endif
#endif /* CPROC_H */
