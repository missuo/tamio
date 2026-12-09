//
//  RXUIKitCharts.swift
//  TamioDesign
//
//  Single-pass CoreGraphics gauges, bars, and charts for iOS and iPadOS.
//

#if canImport(UIKit) && !os(macOS)
    import UIKit

    // MARK: - Usage Bar

    public final class RXUIUsageBarView: UIView {
        public var fraction: Double = 0 {
            didSet {
                let clamped = min(max(fraction, 0), 1)
                if abs(clamped - fraction) > 1e-6 { fraction = clamped }
                setNeedsDisplay()
            }
        }

        public var fillColor: UIColor = .rxAccent { didSet { setNeedsDisplay() } }
        public var useThresholds: Bool = true { didSet { setNeedsDisplay() } }
        private let barHeight: CGFloat

        public init(height: CGFloat = 6) {
            barHeight = height
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = .clear
            isOpaque = false
            heightAnchor.constraint(equalToConstant: height).isActive = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        public func setFraction(_ value: Double, color: UIColor = .rxAccent, thresholds: Bool = true) {
            fraction = min(max(value, 0), 1)
            fillColor = color
            useThresholds = thresholds
            setNeedsDisplay()
        }

        override public func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 0, rect.height > 0 else { return }
            let r = rect.height / 2
            UIColor.rxHairline.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: r).fill()

            let f = CGFloat(min(max(fraction, 0), 1))
            guard f > 0.001 else { return }
            let resolved: UIColor = if useThresholds {
                if fraction >= 0.90 { .rxDanger }
                else if fraction >= 0.75 { .rxWarning }
                else { fillColor }
            } else {
                fillColor
            }
            ctx.saveGState()
            let fillRect = CGRect(x: 0, y: 0, width: max(rect.height, rect.width * f), height: rect.height)
            resolved.setFill()
            UIBezierPath(roundedRect: fillRect, cornerRadius: r).fill()
            ctx.restoreGState()
        }
    }

    // MARK: - Split Bar

    public final class RXUISplitBarView: UIView {
        public struct Segment {
            public let fraction: Double
            public let color: UIColor
            public init(_ fraction: Double, _ color: UIColor) {
                self.fraction = max(0, fraction)
                self.color = color
            }
        }

        public var segments: [Segment] = [] { didSet { setNeedsDisplay() } }

        public init(height: CGFloat = 8) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = .clear
            isOpaque = false
            heightAnchor.constraint(equalToConstant: height).isActive = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override public func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 0, rect.height > 0 else { return }
            let clip = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2)
            ctx.saveGState()
            clip.addClip()
            UIColor.rxHairline.setFill()
            ctx.fill(rect)

            var x: CGFloat = 0
            for seg in segments where seg.fraction > 0 {
                let w = rect.width * CGFloat(min(1, seg.fraction))
                seg.color.setFill()
                ctx.fill(CGRect(x: x, y: 0, width: w, height: rect.height))
                x += w
            }
            ctx.restoreGState()
        }
    }

    // MARK: - Ring Gauge (Home Cards)

    public final class RXUIRingGaugeView: UIView {
        public var fraction: Double = 0 { didSet { if oldValue != fraction { setNeedsDisplay() } } }
        public var cacheFraction: Double = 0 { didSet { if oldValue != cacheFraction { setNeedsDisplay() } } }
        public var isEmpty: Bool = false { didSet { if oldValue != isEmpty { setNeedsDisplay() } } }
        public var tint: UIColor = .rxAccent { didSet { if oldValue != tint { setNeedsDisplay() } } }

        public init(size: CGFloat = 42) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = .clear
            isOpaque = false
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: size),
                heightAnchor.constraint(equalToConstant: size),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override public func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext() else { return }
            let lineW: CGFloat = 4
            let radius = min(rect.width, rect.height) / 2 - lineW / 2 - 1
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let start: CGFloat = -.pi / 2

            // Track
            ctx.setLineWidth(lineW)
            ctx.setStrokeColor(UIColor.rxHairline.cgColor)
            ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            if !isEmpty {
                let f = min(max(fraction, 0), 1)
                let c = min(max(cacheFraction, 0), max(0, 1 - f))
                if c > 0.005 {
                    ctx.setLineCap(.butt)
                    ctx.setStrokeColor(UIColor.rxSeries2.withAlphaComponent(0.45).cgColor)
                    ctx.addArc(
                        center: center,
                        radius: radius,
                        startAngle: start + CGFloat(f) * .pi * 2,
                        endAngle: start + CGFloat(f + c) * .pi * 2,
                        clockwise: false
                    )
                    ctx.strokePath()
                }
                if f > 0.005 {
                    let activeColor: UIColor = f >= 0.90 ? .rxDanger : (f >= 0.75 ? .rxWarning : tint)
                    ctx.setLineCap(.round)
                    ctx.setStrokeColor(activeColor.cgColor)
                    ctx.addArc(
                        center: center,
                        radius: radius,
                        startAngle: start,
                        endAngle: start + CGFloat(f) * .pi * 2,
                        clockwise: false
                    )
                    ctx.strokePath()
                }
            }

            let text = isEmpty ? "—" : "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: isEmpty ? UIColor.rxInkTertiary : UIColor.rxInk,
            ]
            let str = NSAttributedString(string: text, attributes: attrs)
            let sz = str.size()
            str.draw(at: CGPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2))
        }
    }

    // MARK: - Line Chart (Monitor)

    public final class RXUILineChartView: UIView {
        public struct Series {
            public let values: [Double]
            public let stroke: UIColor
            public let fill: UIColor?
            public init(values: [Double], stroke: UIColor, fill: UIColor? = nil) {
                self.values = values
                self.stroke = stroke
                self.fill = fill
            }
        }

        public var series: [Series] = [] { didSet { setNeedsDisplay() } }
        public var fixedMax: Double? { didSet { setNeedsDisplay() } }
        public var formatY: (Double) -> String = { "\(Int($0.rounded()))%" }

        public init(height: CGFloat = 120) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = .clear
            isOpaque = false
            heightAnchor.constraint(equalToConstant: height).isActive = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override public func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 20, rect.height > 20 else { return }
            let dataMax = series.flatMap(\.values).max() ?? 0
            let upper = max(fixedMax ?? (dataMax > 0 ? dataMax * 1.15 : 1), 1e-6)

            // Gridlines & axis labels
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.rxAxis,
                .foregroundColor: UIColor.rxInkTertiary,
            ]
            let steps = [0.0, 0.5, 1.0]
            var maxLabelW: CGFloat = 34
            for step in steps {
                let sz = NSAttributedString(string: formatY(upper * step), attributes: attrs).size()
                maxLabelW = max(maxLabelW, ceil(sz.width))
            }
            let leftMargin = maxLabelW + 8
            let plot = CGRect(x: leftMargin, y: 8, width: max(1, rect.width - leftMargin - 4), height: rect.height - 16)

            for step in steps {
                let y = plot.maxY - plot.height * CGFloat(step)
                ctx.setStrokeColor(UIColor.rxHairline.cgColor)
                ctx.setLineWidth(0.5)
                ctx.move(to: CGPoint(x: plot.minX, y: y))
                ctx.addLine(to: CGPoint(x: plot.maxX, y: y))
                ctx.strokePath()

                let label = NSAttributedString(string: formatY(upper * step), attributes: attrs)
                let sz = label.size()
                label.draw(at: CGPoint(x: plot.minX - sz.width - 6, y: y - sz.height / 2))
            }

            for s in series where s.values.count >= 2 {
                let n = s.values.count
                let dx = plot.width / CGFloat(n - 1)
                let path = UIBezierPath()
                for (i, v) in s.values.enumerated() {
                    let x = plot.minX + CGFloat(i) * dx
                    let frac = min(max(v / upper, 0), 1)
                    let y = plot.maxY - plot.height * CGFloat(frac)
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                if let fill = s.fill {
                    let fillPath = UIBezierPath(cgPath: path.cgPath)
                    fillPath.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
                    fillPath.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
                    fillPath.close()
                    fill.setFill()
                    fillPath.fill()
                }
                s.stroke.setStroke()
                path.lineWidth = 1.6
                path.lineJoinStyle = .round
                path.stroke()
            }
        }
    }

    // MARK: - Per-Core CPU Grid

    public final class RXUICoreGridView: UIView {
        public var loads: [Double] = [] {
            didSet {
                invalidateIntrinsicContentSize()
                setNeedsDisplay()
            }
        }

        public init() {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = .clear
            isOpaque = false
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override public var intrinsicContentSize: CGSize {
            let count = max(1, loads.count)
            let cols = min(8, count)
            let rows = Int(ceil(Double(count) / Double(cols)))
            return CGSize(width: UIView.noIntrinsicMetric, height: CGFloat(rows) * 20 + CGFloat(max(0, rows - 1)) * 4)
        }

        override public func draw(_ rect: CGRect) {
            guard !loads.isEmpty, rect.width > 0 else { return }
            let cols = min(8, loads.count)
            let gap: CGFloat = 4
            let cellW = (rect.width - CGFloat(cols - 1) * gap) / CGFloat(cols)
            let cellH: CGFloat = 20
            for (i, v) in loads.enumerated() {
                let r = i / cols
                let c = i % cols
                let frame = CGRect(x: CGFloat(c) * (cellW + gap), y: CGFloat(r) * (cellH + gap), width: cellW, height: cellH)
                let f = min(max(v / 100, 0), 1)
                let bg = UIColor.rxAccent.withAlphaComponent(0.08 + CGFloat(f) * 0.55)
                bg.setFill()
                UIBezierPath(roundedRect: frame, cornerRadius: 4).fill()

                let txt = NSAttributedString(
                    string: "\(Int(v.rounded()))%",
                    attributes: [
                        .font: UIFont.rxAxis,
                        .foregroundColor: f > 0.55 ? UIColor.rxOnAccent : UIColor.rxInk,
                    ]
                )
                let sz = txt.size()
                txt.draw(at: CGPoint(x: frame.midX - sz.width / 2, y: frame.midY - sz.height / 2))
            }
        }
    }

    // MARK: - Load Rings (1m / 5m / 15m)

    public final class RXUILoadRingsView: UIView {
        public var values: (Double, Double, Double) = (0, 0, 0) { didSet { setNeedsDisplay() } }
        public var cores: Int = 1 { didSet { setNeedsDisplay() } }

        public init(height: CGFloat = 68) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = .clear
            isOpaque = false
            heightAnchor.constraint(equalToConstant: height).isActive = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override public func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 0 else { return }
            let items: [(String, Double)] = [("1m", values.0), ("5m", values.1), ("15m", values.2)]
            let colW = rect.width / 3
            let radius: CGFloat = 20
            let cap = Double(max(1, cores))
            for (i, item) in items.enumerated() {
                let cx = colW * (CGFloat(i) + 0.5)
                let cy: CGFloat = 24
                let center = CGPoint(x: cx, y: cy)
                let frac = min(max(item.1 / cap, 0), 1)

                ctx.setLineWidth(4)
                ctx.setStrokeColor(UIColor.rxHairline.cgColor)
                ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                ctx.strokePath()

                if frac > 0.005 {
                    let color: UIColor = frac >= 0.9 ? .rxDanger : (frac >= 0.75 ? .rxWarning : .rxAccent)
                    ctx.setLineCap(.round)
                    ctx.setStrokeColor(color.cgColor)
                    ctx.addArc(
                        center: center,
                        radius: radius,
                        startAngle: -.pi / 2,
                        endAngle: -.pi / 2 + CGFloat(frac) * .pi * 2,
                        clockwise: false
                    )
                    ctx.strokePath()
                }

                let valStr = NSAttributedString(
                    string: String(format: "%.2f", item.1),
                    attributes: [.font: UIFont.rxAxis, .foregroundColor: UIColor.rxInk]
                )
                let vs = valStr.size()
                valStr.draw(at: CGPoint(x: cx - vs.width / 2, y: cy - vs.height / 2))

                let lbl = NSAttributedString(
                    string: item.0,
                    attributes: [.font: UIFont.rxHelp, .foregroundColor: UIColor.rxInkSecondary]
                )
                let ls = lbl.size()
                lbl.draw(at: CGPoint(x: cx - ls.width / 2, y: cy + radius + 5))
            }
        }
    }
#endif
