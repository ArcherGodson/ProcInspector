# ProcInspector — Process Inspector

A high-performance, native macOS system monitor and deep process inspector inspired by
Windows Process Explorer. Written in Swift + C/ObjC, zero third-party dependencies,
targeting **Apple Silicon (arm64)** and **macOS 14.0+**.

![ProcInspector screenshot](https://raw.githubusercontent.com/ArcherGodson/ProcInspector/main/docs/screenshot.png?v=2)

## Features

- **Live telemetry** for every process, sampled by a dedicated `TelemetryEngine` actor
  (0.5s / 1s / 2s / 5s / paused): CPU (user/system split), physical footprint, RSS,
  virtual size, page faults, disk I/O, GPU utilization + VRAM (IOKit `IOAccelerator`),
  network I/O (per-process via `NStatManager` with socket-count fallback), idle wakeups
  and context switches. 120-sample ring-buffer history per PID.
- **Process table** with hierarchical tree view (collapsible) or flat mode, instant
  search filter, new/terminated process highlighting, system-process tinting.
- **Sortable by any column** — click any header to sort (asc/desc with arrow indicator).
  In tree mode, metric columns sort by the **aggregated subtree total** (process + all
  descendants), so the biggest memory/CPU consumer tree floats to the top.
- **Customizable columns** — show/hide any of 19 columns via the *Columns* menu;
  reorder columns by **dragging headers**. Layout persists in `UserDefaults`.
- **Inline sparklines** rendered with SwiftUI `Canvas` for CPU (user/kernel stacked),
  memory, disk, GPU and network — smooth at 500+ processes.
- **Context menu**: SIGKILL / SIGTERM / SIGSTOP / SIGCONT, kill process tree, renice,
  reveal in Finder, copy PID/path.
- **Process Inspector Card** — non-modal per-process window (multiple can be open) with
  6 tabs: live performance histograms, open file descriptors & sockets (TCP/UDP
  endpoints and state), loaded dylibs & memory regions, Mach threads, environment /
  argv / code-signing details (entitlements XML), and strings extraction.
- **Global handle/dylib search** (`Cmd+F`) — find which processes hold a file, port or
  library.
- **Privilege escalation** — "Relaunch as Root" via `osascript` admin privileges,
  `[ROOT]` badge when elevated. SIP-protected processes degrade gracefully to
  `<Protected by SIP>` / `<Access Denied - Run as Root>` instead of crashing.
- **System header strip** — global CPU/memory/disk/network/GPU sparklines and counters.

## Architecture

Pure SwiftPM package, three targets, no external dependencies:

| Target | Language | Role |
|---|---|---|
| `CProcInspector` | C / ObjC | Thin wrappers over `libproc`, `sysctl`, `mach`, `IOKit`, `Security`, `NStatManager` |
| `ProcInspectorCore` | Swift | Telemetry engine actor, ring buffers, process tree, deep inspector, signing |
| `ProcInspectorApp` | SwiftUI | AppKit-driven GUI (`NSApplication` lifecycle in `main.swift`) |

- Process enumeration & metrics: `proc_pidinfo` (`PROC_PIDTBSDINFO`, `PROC_PIDTASKINFO`,
  `PROC_PID_RUSAGE` V4), `proc_pid_rusage`, `proc_pidinfo(PROC_PIDLISTFDS/FDSOCKETINFO/
  FDVNODEPATHINFO/REGIONPATHINFO/LISTTHREADS)`, `KERN_PROCARGS2`, `task_for_pid` +
  `mach_vm_read`/`mach_vm_region`, `task_threads`/`thread_info`.
- GPU stats via IOKit `IOAccelerator` registry; network via `NetworkStatistics.framework`
  (`NStatManager` through the ObjC runtime) with per-socket fallback.
- Code signing via `SecStaticCode` / `SecCodeCopySigningInformation`
  (Apple / Signed / Ad-hoc / Unsigned + entitlements).

## Install

**Homebrew (recommended):**

```sh
brew tap ArcherGodson/tap
brew install --cask procinspector
```

**DMG:** download `ProcInspector-<version>-arm64.dmg` from
[GitHub Releases](https://github.com/ArcherGodson/ProcInspector/releases),
open it and drag `ProcInspector.app` to Applications.

**Build from source:** see [Build & Run](#build--run) below.

The app is ad-hoc signed. If Gatekeeper blocks it, right-click → Open, or run:

```sh
xattr -dr com.apple.quarantine /Applications/ProcInspector.app
```

## Build & Run

```sh
make build     # swift build (debug)
make run       # swift run ProcInspectorApp
make test      # swift test
make app       # release build + dist/ProcInspector.app bundle
```

`make app` produces `dist/ProcInspector.app` — a self-contained, ad-hoc signed
`.app` bundle that runs by double-clicking or `open dist/ProcInspector.app`.
No Xcode, SwiftPM or Command Line Tools needed on the target machine: the
binary links only against `/usr/lib/swift` (the OS Swift runtime) and system
frameworks. To share it, zip the `.app` (`ditto -c -k --sequesterRsrc
ProcInspector.app ProcInspector.zip`) or copy the folder.

The plain release binary is also usable standalone:
`.build/out/Products/Release/ProcInspectorApp`.

To regenerate `docs/screenshot.png` without screen-recording permission:

```sh
PROCINSPECTOR_SNAPSHOT=docs/screenshot.png .build/out/Products/Debug/ProcInspectorApp
```

> **Note:** the `Makefile` passes `-external-plugin-path` flags pointing at the Xcode
> toolchain's macro plugins. This is required on machines with **Command Line Tools
> only** (Xcode license not accepted), where SwiftPM does not auto-register
> `SwiftUIMacros`/`TestingMacros`. On a machine with a working Xcode install,
> plain `swift build && swift test` works without the flags.

Requirements: macOS 14.0+, arm64. Root access is optional but recommended for full
visibility into system processes.

### System-level notes

- **Network traffic** uses the private `NetworkStatistics.framework` C API
  (`NStatManagerCreate`/`AddAllTCP`/`AddAllUDP`/`QueryAllSources`). The framework
  lives under `/System/Library/PrivateFrameworks/` and is loaded via `dlopen` —
  the legacy ObjC `NStatManager` class no longer exists on macOS 27, and Apple
  could change or remove this API in future releases. Per-process network
  counters degrade gracefully to zero if unavailable.
- **CPU Time / CPU%** for other users' and root-owned processes require
  privileges: `proc_pidinfo(PROC_PIDTASKINFO)` returns `EPERM` without root, so
  those rows show `—` and sort last. `ps`/`top` are unaffected only because they
  run setuid-root. Use **Relaunch as Root** for complete coverage.
- **Code signing / entitlements** of inspected processes are read via
  `SecStaticCode`/`csops`; SIP-protected and hardened-runtime processes report
  limited attributes by design.

## Tests

`Tests/ProcInspectorCoreTests` (swift-testing): ring-buffer semantics, process
enumeration, `KERN_PROCARGS2` parsing, code-signing verification against `/bin/ls`,
telemetry sampling, process-tree building and subtree-total aggregation.
