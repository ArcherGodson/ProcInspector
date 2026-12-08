import SwiftUI
import Combine

/// Lightweight Canvas sparkline. Supports single series or stacked two-series
/// (e.g. CPU user/kernel) rendered as filled area.
struct Sparkline: View {
    var valuesA: [Double]
    var valuesB: [Double] = []
    var colorA: Color = Theme.cpuUser
    var colorB: Color? = nil
    var maxValue: Double? = nil
    var fill: Bool = true

    /// Smoothed auto-scale: eases toward the window max — fast attack on new
    /// peaks (0.4), slow decay (0.08) so the axis doesn't jump around.
    @State private var smoothMax: Double = 1

    private var autoTarget: Double {
        max(valuesA.max() ?? 1, valuesB.max() ?? 0, 1)
    }

    private func easeScale() {
        guard maxValue == nil else { return }
        let target = autoTarget
        let k = target > smoothMax ? 0.4 : 0.08
        smoothMax += (target - smoothMax) * k
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            guard w > 1, h > 1, !valuesA.isEmpty else { return }
            let n = valuesA.count
            let maxV = maxValue ?? max(smoothMax, 1)
            // Fixed horizontal scale tied to history capacity (120): the
            // chart fills the width exactly when the buffer is full and
            // starts scrolling the moment the oldest sample drops off.
            let dx = w / 120
            func x(_ i: Int) -> CGFloat { w - CGFloat(n - 1 - i) * dx }
            func y(_ v: Double) -> CGFloat { h - CGFloat(min(max(v / maxV, 0), 1)) * h }

            // gridlines
            for gy in stride(from: 0.25, through: 0.75, by: 0.25) {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: h * gy))
                p.addLine(to: CGPoint(x: w, y: h * gy))
                ctx.stroke(p, with: .color(Theme.grid), lineWidth: 0.5)
            }

            if valuesB.isEmpty {
                var path = Path()
                path.move(to: CGPoint(x: x(0), y: h))
                for i in 0..<n { path.addLine(to: CGPoint(x: x(i), y: y(valuesA[i]))) }
                path.addLine(to: CGPoint(x: w, y: h))
                path.closeSubpath()
                ctx.fill(path, with: .color(colorA.opacity(fill ? 0.35 : 1)))
                var line = Path()
                for i in 0..<n {
                    let pt = CGPoint(x: x(i), y: y(valuesA[i]))
                    i == 0 ? line.move(to: pt) : line.addLine(to: pt)
                }
                ctx.stroke(line, with: .color(colorA), lineWidth: 1)
            } else {
                // stacked area B on top of A
                var base = [Double](repeating: 0, count: n)
                for i in 0..<n { base[i] = min(valuesA[i], maxV) }
                var top = [Double](repeating: 0, count: n)
                for i in 0..<n { top[i] = min(valuesA[i] + valuesB[i], maxV) }
                // fill B band between base and top
                var band = Path()
                for i in 0..<n { band.addLine(to: CGPoint(x: x(i), y: y(top[i]))) }
                for i in stride(from: n - 1, through: 0, by: -1) { band.addLine(to: CGPoint(x: x(i), y: y(base[i]))) }
                band.closeSubpath()
                ctx.fill(band, with: .color((colorB ?? Theme.cpuKernel).opacity(0.4)))
                // fill A under base
                var under = Path()
                under.move(to: CGPoint(x: x(0), y: h))
                for i in 0..<n { under.addLine(to: CGPoint(x: x(i), y: y(base[i]))) }
                under.addLine(to: CGPoint(x: w, y: h))
                under.closeSubpath()
                ctx.fill(under, with: .color(colorA.opacity(0.4)))
                // lines
                var la = Path(), lb = Path()
                for i in 0..<n {
                    let pa = CGPoint(x: x(i), y: y(base[i]))
                    let pb = CGPoint(x: x(i), y: y(top[i]))
                    i == 0 ? la.move(to: pa) : la.addLine(to: pa)
                    i == 0 ? lb.move(to: pb) : lb.addLine(to: pb)
                }
                ctx.stroke(la, with: .color(colorA), lineWidth: 1)
                ctx.stroke(lb, with: .color(colorB ?? Theme.cpuKernel), lineWidth: 1)
            }
        }
        .onAppear { easeScale() }
        .onChange(of: valuesA) { _, _ in easeScale() }
        .onChange(of: valuesB) { _, _ in easeScale() }
    }
}

/// Scrolling histogram for the inspector card (last N samples as bars).
struct HistogramView: View {
    var samplesA: [Double]
    var samplesB: [Double] = []
    var colorA: Color
    var colorB: Color? = nil
    var maxValue: Double? = nil
    var current: Double? = nil
    var minMax: (min: Double, max: Double, avg: Double)? = nil

    @State private var smoothMax: Double = 1

    private var autoTarget: Double {
        max(samplesA.max() ?? 1, samplesB.max() ?? 0, 1)
    }

    private func easeScale() {
        guard maxValue == nil else { return }
        let target = autoTarget
        let k = target > smoothMax ? 0.4 : 0.08
        smoothMax += (target - smoothMax) * k
    }

    var body: some View {
        VStack(spacing: 2) {
            Canvas { ctx, size in
                let w = size.width, h = size.height - 14
                guard w > 1, h > 1 else { return }
                let n = max(samplesA.count, 1)
                // Fixed horizontal scale like Sparkline: the full 120-sample
                // history spans the width; scrolling starts when the buffer
                // is full.
                let bw = w / 120
                func bx(_ i: Int) -> CGFloat { w - CGFloat(n - i) * bw }
                let maxV = maxValue ?? max(smoothMax, 1)
                func y(_ v: Double) -> CGFloat { h - CGFloat(min(max(v / maxV, 0), 1)) * h }
                // gridlines every 25%
                for gy in stride(from: 0.0, through: 1.0, by: 0.25) {
                    var p = Path()
                    p.move(to: CGPoint(x: 0, y: h * (1 - gy)))
                    p.addLine(to: CGPoint(x: w, y: h * (1 - gy)))
                    ctx.stroke(p, with: .color(Theme.grid), lineWidth: 0.5)
                }
                if samplesB.isEmpty {
                    for (i, v) in samplesA.enumerated() {
                        let x = bx(i)
                        var p = Path()
                        p.addRect(CGRect(x: x, y: y(v), width: max(bw - 0.5, 0.5), height: h - y(v)))
                        ctx.fill(p, with: .color(colorA.opacity(0.8)))
                    }
                } else {
                    for i in 0..<min(samplesA.count, samplesB.count) {
                        let a = min(samplesA[i], maxV), b = min(samplesB[i], maxV)
                        let x = bx(i)
                        let total = a + b
                        if total <= 0 { continue }
                        let ha = h * CGFloat(a / maxV)
                        let hb = h * CGFloat(b / maxV)
                        var pa = Path(); pa.addRect(CGRect(x: x, y: h - ha, width: max(bw - 0.5, 0.5), height: ha))
                        ctx.fill(pa, with: .color(colorA.opacity(0.85)))
                        var pb = Path(); pb.addRect(CGRect(x: x, y: h - ha - hb, width: max(bw - 0.5, 0.5), height: hb))
                        ctx.fill(pb, with: .color((colorB ?? .red).opacity(0.85)))
                    }
                }
            }
            .frame(height: 140)
            .onAppear { easeScale() }
            .onChange(of: samplesA) { _, _ in easeScale() }
            .onChange(of: samplesB) { _, _ in easeScale() }
            HStack {
                if let mm = minMax {
                    Text(String(format: "min %.1f  max %.1f  avg %.1f", mm.min, mm.max, mm.avg))
                        .font(Theme.mono(9)).foregroundColor(Theme.dim)
                }
                Spacer()
                if let c = current {
                    Text(String(format: "now %.1f", c))
                        .font(Theme.mono(10)).foregroundColor(colorA)
                }
            }
        }
        .padding(4)
        .background(Theme.bg)
        .overlay(Rectangle().stroke(Theme.grid, lineWidth: 0.5))
    }
}
