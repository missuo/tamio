//
//  RXAppKitCharts.swift
//  TamioDesign
//
//  Lightweight CoreGraphics / CALayer native chart & gauge views for macOS:
//  UsageBar, SplitBar, Sparkline, Multi-series LineChart, and CPU CoreGrid.
//  Zero SwiftUI Canvas or GeometryReader overhead during live ticks.
//

#if os(macOS)
    import AppKit

    // MARK: - UsageBar

    public final class RXUsageBarView: NSView {
        public struct Segment {
            public let fraction: Double
            public let color: NSColor

            public init(_ fraction: Double, _ color: NSColor) {
                self.fraction = fraction
                self.color = color
            }
        }

        public var segments: [Segment] = [] {
            didSet { needsDisplay = true }
        }

        public var barHeight: CGFloat = 6 {
            didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
        }

        public init(height: CGFloat = 6) {
            self.barHeight = height
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        public func setFraction(_ fraction: Double, color: NSColor = .rxAccent, thresholds: Bool = false) {
            let clamped = max(0, min(1, fraction.isFinite ? fraction : 0))
            let tint = thresholds ? rxUsageNSColor(clamped * 100, base: color) : color
            segments = [Segment(clamped, tint)]
        }

        override public var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: barHeight)
        }

        override public func draw(_: NSRect) {
            let rect = NSRect(x: 0, y: (bounds.height - barHeight) / 2, width: bounds.width, height: barHeight)
            guard rect.width > 0, rect.height > 0 else { return }
            let radius = barHeight / 2
            let trackPath = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSColor.rxHairline.setFill()
            trackPath.fill()

            NSGraphicsContext.saveGraphicsState()
            trackPath.addClip()
            var x: CGFloat = 0
            for segment in segments {
                let f = max(0, min(1, segment.fraction.isFinite ? segment.fraction : 0))
                let w = rect.width * CGFloat(f) - (segments.count > 1 ? 2 : 0)
                if w >= barHeight {
                    let segRect = NSRect(x: x, y: rect.minY, width: w, height: barHeight)
                    segment.color.setFill()
                    NSBezierPath(roundedRect: segRect, xRadius: radius, yRadius: radius).fill()
                    x += w + 2
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    // MARK: - SplitBar (Memory breakdown)

    public final class RXSplitBarView: NSView {
        public var parts: [(value: Double, color: NSColor)] = [] {
            didSet { needsDisplay = true }
        }

        override public var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: 20)
        }

        override public func draw(_: NSRect) {
            guard bounds.width > 0 else { return }
            let total = max(parts.map { max(0, $0.value) }.reduce(0, +), 0.0001)
            let gaps = CGFloat(max(0, parts.count - 1)) * 4
            var x: CGFloat = 0
            for part in parts {
                let w = (bounds.width - gaps) * CGFloat(max(0, part.value) / total)
                if w >= 2 {
                    let r: CGFloat = w < 8 ? 1 : RX.Radius.sm
                    part.color.setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: w, height: bounds.height), xRadius: r, yRadius: r).fill()
                }
                x += w + 4
            }
        }
    }

    // MARK: - Sparkline

    /// Fast single-pass CoreGraphics sparkline with subtle area wash.
    public final class RXSparklineView: NSView {
        public var values: [Double] = [] {
            didSet { needsDisplay = true }
        }

        public var strokeColor: NSColor = .rxAccent {
            didSet { needsDisplay = true }
        }

        public var range: ClosedRange<Double>? {
            didSet { needsDisplay = true }
        }

        public var lineWidth: CGFloat = 1.5 {
            didSet { needsDisplay = true }
        }

        override public init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public func draw(_: NSRect) {
            guard values.count >= 2, bounds.width > 2, bounds.height > 2 else { return }
            let lo = range?.lowerBound ?? (values.min() ?? 0)
            let hi = range?.upperBound ?? max(values.max() ?? 1, lo + 0.0001)
            let span = max(hi - lo, 0.0001)

            let padY: CGFloat = 1.5
            let usableH = max(1, bounds.height - padY * 2)
            let stepX = bounds.width / CGFloat(values.count - 1)

            let line = NSBezierPath()
            line.lineWidth = lineWidth
            line.lineJoinStyle = .round
            line.lineCapStyle = .round

            let fill = NSBezierPath()

            for (i, raw) in values.enumerated() {
                let v = raw.isFinite ? raw : lo
                let norm = max(0, min(1, (v - lo) / span))
                let pt = NSPoint(x: CGFloat(i) * stepX, y: padY + CGFloat(norm) * usableH)
                if i == 0 {
                    line.move(to: pt)
                    fill.move(to: NSPoint(x: pt.x, y: 0))
                    fill.line(to: pt)
                } else {
                    line.line(to: pt)
                    fill.line(to: pt)
                }
            }
            fill.line(to: NSPoint(x: bounds.width, y: 0))
            fill.close()

            if let gradient = NSGradient(
                starting: strokeColor.withAlphaComponent(0.22),
                ending: strokeColor.withAlphaComponent(0.01)
            ) {
                gradient.draw(in: fill, angle: -90)
            }
            strokeColor.setStroke()
            line.stroke()
        }
    }

    // MARK: - Multi-series LineChart (Monitor dashboard)

    public final class RXLineChartView: NSView {
        public struct Series {
            public let name: String
            public let values: [Double]
            public let color: NSColor
            public let fillColor: NSColor?

            public init(name: String, values: [Double], color: NSColor, fillColor: NSColor? = nil) {
                self.name = name
                self.values = values
                self.color = color
                self.fillColor = fillColor
            }
        }

        public var series: [Series] = [] {
            didSet { needsDisplay = true }
        }

        public var yRange: ClosedRange<Double>? {
            didSet { needsDisplay = true }
        }

        public var yAxisFormatter: ((Double) -> String)? {
            didSet { needsDisplay = true }
        }

        public var gridLines: Int = 3 {
            didSet { needsDisplay = true }
        }

        override public init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public func draw(_: NSRect) {
            guard bounds.width > 20, bounds.height > 20 else { return }
            let allVals = series.flatMap(\.values).filter(\.isFinite)
            let lo = yRange?.lowerBound ?? 0
            let rawMax = yRange?.upperBound ?? max(allVals.max() ?? 1, lo + 1)
            let span = max(rawMax - lo, 0.0001)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.rxAxis,
                .foregroundColor: NSColor.rxInkTertiary,
            ]
            let count = max(1, gridLines)
            var leftMargin: CGFloat = 4
            if let formatter = yAxisFormatter {
                var maxLabelW: CGFloat = 34
                for i in 0 ... count {
                    let frac = CGFloat(i) / CGFloat(count)
                    let str = formatter(lo + Double(frac) * span) as NSString
                    maxLabelW = max(maxLabelW, ceil(str.size(withAttributes: attrs).width))
                }
                leftMargin = maxLabelW + 8
            }

            let topPad: CGFloat = 8
            let bottomPad: CGFloat = 8
            let plot = NSRect(
                x: leftMargin,
                y: bottomPad,
                width: max(1, bounds.width - leftMargin - 4),
                height: max(1, bounds.height - topPad - bottomPad)
            )

            // Horizontal gridlines & axis labels
            NSColor.rxHairline.setStroke()
            for i in 0 ... count {
                let frac = CGFloat(i) / CGFloat(count)
                let y = plot.minY + frac * plot.height
                let grid = NSBezierPath()
                grid.lineWidth = 0.5
                grid.move(to: NSPoint(x: plot.minX, y: y))
                grid.line(to: NSPoint(x: plot.maxX, y: y))
                grid.stroke()

                if let formatter = yAxisFormatter {
                    let val = lo + Double(frac) * span
                    let str = formatter(val) as NSString
                    let sz = str.size(withAttributes: attrs)
                    str.draw(at: NSPoint(x: plot.minX - sz.width - 6, y: y - sz.height / 2), withAttributes: attrs)
                }
            }

            // Series paths
            for s in series where s.values.count >= 2 {
                let stepX = plot.width / CGFloat(s.values.count - 1)
                let line = NSBezierPath()
                line.lineWidth = 1.75
                line.lineJoinStyle = .round
                line.lineCapStyle = .round

                let area = NSBezierPath()
                for (i, raw) in s.values.enumerated() {
                    let v = raw.isFinite ? raw : lo
                    let norm = max(0, min(1, (v - lo) / span))
                    let pt = NSPoint(x: plot.minX + CGFloat(i) * stepX, y: plot.minY + CGFloat(norm) * plot.height)
                    if i == 0 {
                        line.move(to: pt)
                        area.move(to: NSPoint(x: pt.x, y: plot.minY))
                        area.line(to: pt)
                    } else {
                        line.line(to: pt)
                        area.line(to: pt)
                    }
                }
                area.line(to: NSPoint(x: plot.maxX, y: plot.minY))
                area.close()

                let baseFill = s.fillColor ?? s.color.withAlphaComponent(0.18)
                if let gradient = NSGradient(starting: baseFill, ending: baseFill.withAlphaComponent(0.01)) {
                    gradient.draw(in: area, angle: -90)
                }
                s.color.setStroke()
                line.stroke()
            }
        }
    }

    // MARK: - CPU Core Grid (Single-pass draw)

    /// Draws per-core usage tiles in a single CoreGraphics pass (zero per-core view overhead).
    public final class RXCoreGridView: NSView {
        public var usages: [Double] = [] {
            didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
        }

        private let tileH: CGFloat = 24
        private let spacing: CGFloat = 4
        private let minTileW: CGFloat = 46

        override public var isFlipped: Bool { true }

        private func columnCount(for width: CGFloat) -> Int {
            guard width > minTileW else { return 1 }
            return max(1, Int((width + spacing) / (minTileW + spacing)))
        }

        override public var intrinsicContentSize: NSSize {
            guard !usages.isEmpty else { return NSSize(width: NSView.noIntrinsicMetric, height: 0) }
            let cols = columnCount(for: bounds.width > 0 ? bounds.width : 400)
            let rows = Int(ceil(Double(usages.count) / Double(cols)))
            let h = CGFloat(rows) * tileH + CGFloat(max(0, rows - 1)) * spacing
            return NSSize(width: NSView.noIntrinsicMetric, height: h)
        }

        override public func setFrameSize(_ newSize: NSSize) {
            let oldWidth = frame.width
            super.setFrameSize(newSize)
            if abs(oldWidth - newSize.width) > 1 {
                invalidateIntrinsicContentSize()
                needsDisplay = true
            }
        }

        override public func draw(_: NSRect) {
            guard !usages.isEmpty, bounds.width > 0 else { return }
            let cols = min(usages.count, columnCount(for: bounds.width))
            let tileW = (bounds.width - CGFloat(cols - 1) * spacing) / CGFloat(cols)
            let textAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: NSColor.rxInk,
            ]
            for (idx, raw) in usages.enumerated() {
                let pct = max(0, min(100, raw.isFinite ? raw : 0))
                let col = idx % cols
                let row = idx / cols
                let rect = NSRect(
                    x: CGFloat(col) * (tileW + spacing),
                    y: CGFloat(row) * (tileH + spacing),
                    width: tileW,
                    height: tileH
                )
                let bgPath = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
                NSColor.rxSurfaceSunken.setFill()
                bgPath.fill()

                let tint = rxUsageNSColor(pct, base: .rxAccent).withAlphaComponent(max(0.08, min(0.45, pct / 100 * 0.45)))
                tint.setFill()
                bgPath.fill()

                let label = "\(Int(pct.rounded()))%" as NSString
                let sz = label.size(withAttributes: textAttrs)
                label.draw(at: NSPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2), withAttributes: textAttrs)
            }
        }
    }

    // MARK: - Ring Gauge & Load Rings (Single-pass CoreGraphics)

    /// 40×40 circular progress gauge with optional memory cache arc and centered percent text.
    public final class RXRingGaugeView: NSView {
        public var fraction: Double = 0 { didSet { if oldValue != fraction { needsDisplay = true } } }
        public var cacheFraction: Double = 0 { didSet { if oldValue != cacheFraction { needsDisplay = true } } }
        public var isEmpty: Bool = false { didSet { if oldValue != isEmpty { needsDisplay = true } } }
        public var gaugeSize: CGFloat = 40 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

        public init(size: CGFloat = 40) {
            self.gaugeSize = size
            super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var intrinsicContentSize: NSSize { NSSize(width: gaugeSize, height: gaugeSize) }

        override public func draw(_: NSRect) {
            let lineWidth: CGFloat = gaugeSize >= 38 ? 4 : 3.2
            let center = NSPoint(x: bounds.midX, y: bounds.midY)
            let radius = (min(bounds.width, bounds.height) - lineWidth) / 2
            guard radius > 2 else { return }

            let used = min(max(fraction.isFinite ? fraction : 0, 0), 1)
            let cached = min(max(cacheFraction.isFinite ? cacheFraction : 0, 0), 1 - used)

            // Track
            let track = NSBezierPath()
            track.lineWidth = lineWidth
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            NSColor.rxHairline.setStroke()
            track.stroke()

            if !isEmpty {
                // Clockwise from 90° (top) in AppKit non-flipped coords
                if cached > 0.005 {
                    let startDeg = 90 - used * 360
                    let endDeg = 90 - (used + cached) * 360
                    let cacheArc = NSBezierPath()
                    cacheArc.lineWidth = lineWidth
                    cacheArc.lineCapStyle = .butt
                    cacheArc.appendArc(withCenter: center, radius: radius, startAngle: startDeg, endAngle: endDeg, clockwise: true)
                    NSColor.rxInkTertiary.setStroke()
                    cacheArc.stroke()
                }
                if used > 0.005 {
                    let usedArc = NSBezierPath()
                    usedArc.lineWidth = lineWidth
                    usedArc.lineCapStyle = .round
                    usedArc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - used * 360, clockwise: true)
                    rxUsageNSColor(used * 100, base: .rxSuccess).setStroke()
                    usedArc.stroke()
                }
            }

            let text: String = isEmpty ? "—" : "\(Int((used * 100).rounded()))%"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: gaugeSize >= 38 ? 10 : 8.5, weight: .semibold),
                .foregroundColor: NSColor.rxInkSecondary,
            ]
            let ns = text as NSString
            let sz = ns.size(withAttributes: attrs)
            ns.draw(at: NSPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2), withAttributes: attrs)
        }
    }

    /// Three concentric load rings (1m / 5m / 15m) drawn in a single pass.
    public final class RXLoadRingsView: NSView {
        public var load: (Double, Double, Double) = (0, 0, 0) { didSet { needsDisplay = true } }
        public var cores: Int = 1 { didSet { needsDisplay = true } }

        override public init(frame: NSRect) {
            super.init(frame: frame.isEmpty ? NSRect(x: 0, y: 0, width: 38, height: 38) : frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var intrinsicContentSize: NSSize { NSSize(width: 38, height: 38) }

        override public func draw(_: NSRect) {
            let center = NSPoint(x: bounds.midX, y: bounds.midY)
            let vals = [load.0, load.1, load.2].map { min(max($0 / Double(max(cores, 1)), 0), 1) }
            let lineWidth: CGFloat = 3.2
            for ring in 0 ..< 3 {
                let d = min(bounds.width, bounds.height) - CGFloat(ring) * 8.8 - lineWidth
                guard d > 2 else { continue }
                let r = d / 2
                let track = NSBezierPath()
                track.lineWidth = lineWidth
                track.appendArc(withCenter: center, radius: r, startAngle: 0, endAngle: 360)
                NSColor.rxHairline.setStroke()
                track.stroke()

                let v = max(vals[ring], 0.015)
                let arc = NSBezierPath()
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                arc.appendArc(withCenter: center, radius: r, startAngle: 90, endAngle: 90 - v * 360, clockwise: true)
                rxUsageNSColor(vals[ring] * 100, base: .rxSuccess).setStroke()
                arc.stroke()
            }
        }
    }
#endif
