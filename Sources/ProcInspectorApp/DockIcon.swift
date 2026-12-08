import AppKit
import ProcInspectorCore

/// Metric shown in the dock icon. Selected via header-strip click or toolbar menu.
enum IconMetric: String, CaseIterable, Identifiable {
    case cpu, mem, disk, gpu, vram, net, power

    var id: String { rawValue }
    var label: String {
        switch self {
        case .cpu: return "CPU"
        case .mem: return "MEM"
        case .disk: return "DISK"
        case .gpu: return "GPU"
        case .vram: return "VRAM"
        case .net: return "NET"
        case .power: return "PWR"
        }
    }
}

/// Renders a live phosphor histogram of the selected global metric into
/// NSApp.applicationIconImage. Called on every telemetry poll (~2.5 Hz).
enum DockIcon {

    private static let px = 256
    /// Per-metric smoothed scale — fast attack on peaks, slow decay.
    @MainActor private static var smoothScales: [IconMetric: Double] = [:]

    @MainActor
    private static func easedScale(_ metric: IconMetric, target: Double) -> Double {
        let t = max(target, 1)
        let cur = smoothScales[metric] ?? t
        let k = t > cur ? 0.4 : 0.08
        let v = cur + (t - cur) * k
        smoothScales[metric] = v
        return v
    }

    @MainActor
    static func update(_ s: TelemetryState, metric: IconMetric) {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let bounds = NSRect(x: 0, y: 0, width: px, height: px)
        // black background with slight margin (dock applies its own mask)
        NSColor.black.setFill()
        bounds.fill()

        // plot area
        let pad: CGFloat = 18
        let plot = bounds.insetBy(dx: pad, dy: pad)

        // faint green gridlines
        NSColor(calibratedRed: 0.10, green: 0.20, blue: 0.10, alpha: 1).setFill()
        for i in 1...3 {
            let y = plot.minY + plot.height * CGFloat(i) / 4
            NSRect(x: plot.minX, y: y - 0.5, width: plot.width, height: 1).fill()
        }

        let h = s.globalHistory
        guard h.count > 1 else { finish(rep); return }

        switch metric {
        case .net:
            // rx above the axis, tx mirrored below it
            let midY = plot.midY
            let halfH = plot.height / 2 - 2
            let maxNet = easedScale(.net, target: h.map { max($0.netRxBps, $0.netTxBps) }.max() ?? 1)
            drawSeries(h.map(\.netRxBps), plot: plot, baseline: midY, height: halfH,
                       scale: maxNet, color: NSColor(calibratedRed: 1, green: 0, blue: 1, alpha: 1), up: true)
            drawSeries(h.map(\.netTxBps), plot: plot, baseline: midY, height: halfH,
                       scale: maxNet, color: NSColor(calibratedRed: 0, green: 1, blue: 1, alpha: 1), up: false)
            // axis
            NSColor(calibratedRed: 0.10, green: 0.20, blue: 0.10, alpha: 1).setFill()
            NSRect(x: plot.minX, y: midY - 0.5, width: plot.width, height: 1).fill()
        case .cpu:
            // global cpu is percent of all cores; floor 100, grows if exceeded
            let cpuMax = easedScale(.cpu, target: h.map { $0.cpuUser + $0.cpuSystem }.max() ?? 1)
            drawSeries(h.map(\.cpuUser), plot: plot, baseline: plot.minY, height: plot.height,
                       scale: cpuMax, color: NSColor(calibratedRed: 0, green: 1, blue: 0, alpha: 0.85), up: true)
            drawSeries(h.map(\.cpuSystem), plot: plot, baseline: plot.minY, height: plot.height,
                       scale: cpuMax, color: NSColor(calibratedRed: 1, green: 0.2, blue: 0.2, alpha: 0.85), up: true)
        case .mem:
            let vals = h.map { s.memoryTotal > 0 ? Double($0.memUsed) / Double($0.memTotal) : 0 }
            drawSeries(vals, plot: plot, baseline: plot.minY, height: plot.height,
                       scale: easedScale(.mem, target: vals.max() ?? 1), color: NSColor(calibratedRed: 1, green: 0.84, blue: 0, alpha: 0.9), up: true)
        case .disk:
            let vals = h.map { $0.diskReadBps + $0.diskWriteBps }
            let maxV = easedScale(.disk, target: vals.max() ?? 1)
            drawSeries(vals, plot: plot, baseline: plot.minY, height: plot.height,
                       scale: maxV, color: NSColor(calibratedRed: 0, green: 1, blue: 1, alpha: 0.9), up: true)
        case .gpu:
            let gpuMax = easedScale(.gpu, target: h.map(\.gpuUtil).max() ?? 1)
            drawSeries(h.map(\.gpuUtil), plot: plot, baseline: plot.minY, height: plot.height,
                       scale: gpuMax, color: NSColor(calibratedRed: 1, green: 0.53, blue: 0, alpha: 0.9), up: true)
        case .vram:
            let vals = h.map { Double($0.gpuVram) }
            let maxV = easedScale(.vram, target: vals.max() ?? 1)
            drawSeries(vals, plot: plot, baseline: plot.minY, height: plot.height,
                       scale: maxV, color: NSColor(calibratedRed: 0.6, green: 0.4, blue: 1, alpha: 0.9), up: true)
        case .power:
            let vals = h.map(\.powerW)
            let maxV = easedScale(.power, target: vals.max() ?? 1)
            drawSeries(vals, plot: plot, baseline: plot.minY, height: plot.height,
                       scale: maxV, color: NSColor(calibratedRed: 0, green: 1, blue: 0, alpha: 0.9), up: true)
        }

        finish(rep)
    }

    /// Filled histogram. `up == true` grows from baseline toward top;
    /// `up == false` mirrors below the baseline (used for net tx).
    private static func drawSeries(_ vals: [Double], plot: NSRect, baseline: CGFloat,
                                   height: CGFloat, scale: Double, color: NSColor, up: Bool) {
        guard vals.count > 1, scale > 0 else { return }
        let n = vals.count
        // Fixed horizontal scale: history (≤120 samples) spans the plot
        // width right-anchored, newest at the right edge.
        let dx = plot.width / 120
        func x(_ i: Int) -> CGFloat { plot.maxX - CGFloat(n - 1 - i) * dx }
        let path = NSBezierPath()
        for i in 0..<n {
            let v = min(max(vals[i] / scale, 0), 1.2) * height
            let y = up ? baseline + v : baseline - v
            let px = x(i)
            if i == 0 { path.move(to: NSPoint(x: px, y: baseline)) }
            path.line(to: NSPoint(x: px, y: y))
        }
        path.line(to: NSPoint(x: plot.maxX, y: baseline))
        path.close()
        color.withAlphaComponent(0.75).setFill()
        path.fill()

        // bright top edge
        let edge = NSBezierPath()
        for i in 0..<n {
            let v = min(max(vals[i] / scale, 0), 1.2) * height
            let y = up ? baseline + v : baseline - v
            let px = x(i)
            if i == 0 { edge.move(to: NSPoint(x: px, y: y)) } else { edge.line(to: NSPoint(x: px, y: y)) }
        }
        color.setStroke()
        edge.lineWidth = 2
        edge.stroke()
    }

    @MainActor
    private static func finish(_ rep: NSBitmapImageRep) {
        let img = NSImage(size: NSSize(width: 128, height: 128))
        img.addRepresentation(rep)
        NSApp.applicationIconImage = img
    }
}
