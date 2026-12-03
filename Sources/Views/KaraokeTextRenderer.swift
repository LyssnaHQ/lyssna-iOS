import SwiftUI
import UIKit
import CoreText

/// Shape a complete paragraph once. Animation never changes glyph advances or wrapping.
final class KaraokeTextPlan {
    struct Segment {
        let range: NSRange
        let timing: KaraokeSyllableDto
        let highlightStartMs: Int
        let highlightEndMs: Int
        var glyphs: [Int] = []
        var bounds = CGRect.null
    }
    struct Glyph {
        let font: CTFont
        let value: CGGlyph
        let path: CGPath?
        let position: CGPoint
        let bounds: CGRect
        let advance: CGFloat
        let stringIndex: Int
        let segment: Int
        let rtl: Bool
        var rank = 0
        var fraction: CGFloat = 0
        var share: CGFloat = 1
    }
    let frame: CTFrame
    let height: CGFloat
    let fontSize: CGFloat
    let layoutWidth: CGFloat
    private(set) var inkBounds = CGRect.null
    var horizontalGutter: CGFloat {
        max(24, ceil(fontSize * 0.35 + 18 + max(0, max(-inkBounds.minX, inkBounds.maxX - layoutWidth))))
    }
    var verticalGutter: CGFloat {
        max(24, ceil(fontSize * 0.35 + 18 + max(0, max(-inkBounds.minY, inkBounds.maxY - height))))
    }
    var drawingSize: CGSize { CGSize(width: layoutWidth + 2 * horizontalGutter, height: height + 2 * verticalGutter) }
    var collisionRadius: CGFloat {
        let x = max(abs(inkBounds.minX - layoutWidth / 2), abs(inkBounds.maxX - layoutWidth / 2))
        let y = max(abs(inkBounds.minY - height / 2), abs(inkBounds.maxY - height / 2))
        return max(14, hypot(x, y) + fontSize * 0.2 + 14)
    }
    let rtl: Bool
    let text: String
    let inkColor: UIColor
    let baseInk: CGColor
    let fillInks: [CGColor]
    let glowInks: [CGColor]
    let sweepGradient: CGGradient?
    let isInterlude: Bool
    let usesLineTiming: Bool
    let startMs: Int
    let endMs: Int
    var segments: [Segment]
    var glyphs: [Glyph] = []

    init(words: [[KaraokeSyllableDto]], width: CGFloat, fontSize: CGFloat, alignment: HorizontalAlignment, rtl: Bool, font: StageFont, inkColor: UIColor = .white,
         timingRange: ClosedRange<Int>? = nil, isInterlude: Bool = false) {
        self.inkColor = inkColor
        self.isInterlude = isInterlude
        baseInk = inkColor.cgColor
        let sweepColors = (0...8).map { index -> CGColor in
            let p = CGFloat(index) / 8
            let smooth = p * p * (3 - 2 * p)
            return inkColor.withAlphaComponent(0.95 - 0.45 * smooth).cgColor
        }
        sweepGradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sweepColors as CFArray, locations: nil)
        let dotOpacity = KaraokeAnimationCurve(points: [(0, 0.35), (0.6, 1), (1, 1)])
        fillInks = (0...64).map {
            let progress = Double($0) / 64
            return inkColor.withAlphaComponent(CGFloat(isInterlude ? dotOpacity.value(at: progress) : 0.5 + 0.45 * progress)).cgColor
        }
        glowInks = (0...64).map { inkColor.withAlphaComponent(CGFloat($0) / 64 * (isInterlude ? 0.9 : 0.55)).cgColor }
        let all = words.flatMap { $0 }
        let lineStart = timingRange?.lowerBound ?? all.map(\.startMs).min() ?? 0
        let lineEnd = max(lineStart + 1, timingRange?.upperBound ?? all.map(\.endMs).max() ?? lineStart + 1)
        let usesLineTiming = !all.isEmpty && all.allSatisfy {
            $0.startMs == lineStart && $0.endMs <= $0.startMs
        }
        self.usesLineTiming = usesLineTiming
        startMs = lineStart
        endMs = lineEnd
        self.fontSize = fontSize
        self.layoutWidth = width
        self.rtl = rtl
        var text = ""
        var segments: [Segment] = []
        for word in words {
            let parts = word.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !parts.isEmpty else { continue }
            if !text.isEmpty { text += " " }
            for part in parts {
                let fragment = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let range = NSRange(location: text.utf16.count, length: fragment.utf16.count)
                text += fragment
                // Spicy's Syllable.ts keeps each split's clock inside a word-group.
                // Only sources without syllable timing share the full line envelope.
                let start = usesLineTiming ? lineStart : part.startMs
                let end = usesLineTiming ? lineEnd : max(start + 1, part.endMs)
                segments.append(Segment(range: range, timing: part, highlightStartMs: start, highlightEndMs: end))
            }
        }
        self.text = text
        self.segments = segments
        let style = NSMutableParagraphStyle()
        style.alignment = alignment == .center ? .center :
            (alignment == .trailing ? (rtl ? .left : .right) : (rtl ? .right : .left))
        style.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = fontSize * 0.23
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font.nativeBold(size: fontSize),
            .foregroundColor: inkColor, .paragraphStyle: style
        ])
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        let fitting = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
            CGSize(width: max(1, width), height: .greatestFiniteMagnitude), nil)
        height = max(1, ceil(fitting.height) + 2)
        frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(x: 0, y: 0, width: max(1, width), height: height), transform: nil), nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        for (lineIndex, line) in lines.enumerated() {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let font = attributes[kCTFontAttributeName] as! CTFont
                var values = Array(repeating: CGGlyph(0), count: count)
                var positions = Array(repeating: CGPoint.zero, count: count)
                var advances = Array(repeating: CGSize.zero, count: count)
                var indices = Array(repeating: CFIndex(0), count: count)
                let range = CFRange(location: 0, length: 0)
                CTRunGetGlyphs(run, range, &values)
                CTRunGetPositions(run, range, &positions)
                CTRunGetAdvances(run, range, &advances)
                CTRunGetStringIndices(run, range, &indices)
                for index in 0..<count {
                    guard let segment = segments.firstIndex(where: { NSLocationInRange(indices[index], $0.range) }) else { continue }
                    var value = values[index]
                    var bounds = CGRect.zero
                    CTFontGetBoundingRectsForGlyphs(font, .default, &value, &bounds, 1)
                    guard bounds.width > 0, bounds.height > 0 else { continue }
                    let point = CGPoint(x: origins[lineIndex].x + positions[index].x, y: origins[lineIndex].y + positions[index].y)
                    let path = CTFontCreatePathForGlyph(font, value, nil)
                    bounds = bounds.union(path?.boundingBoxOfPath ?? .null)
                    let glyph = Glyph(font: font, value: value, path: path,
                        position: point, bounds: bounds, advance: max(0, advances[index].width),
                        stringIndex: indices[index], segment: segment, rtl: CTRunGetStatus(run).contains(.rightToLeft))
                    self.segments[segment].glyphs.append(glyphs.count)
                    self.segments[segment].bounds = self.segments[segment].bounds.union(bounds.offsetBy(dx: point.x, dy: point.y))
                    glyphs.append(glyph)
                }
            }
        }
        for glyph in glyphs {
            let box = glyph.bounds.offsetBy(dx: glyph.position.x, dy: glyph.position.y)
            let ui = CGRect(x: box.minX, y: height - box.maxY, width: box.width, height: box.height)
            if !ui.isNull, !ui.isInfinite { inkBounds = inkBounds.union(ui) }
        }
        if inkBounds.isNull { inkBounds = CGRect(x: 0, y: 0, width: width, height: height) }
        for segment in self.segments.indices {
            let ordered = self.segments[segment].glyphs.sorted { glyphs[$0].stringIndex < glyphs[$1].stringIndex }
            let total = max(1, ordered.reduce(CGFloat.zero) { $0 + glyphs[$1].advance })
            var offset: CGFloat = 0
            for (rank, index) in ordered.enumerated() {
                glyphs[index].rank = rank
                glyphs[index].fraction = offset / total
                glyphs[index].share = max(0.001, glyphs[index].advance / total)
                offset += glyphs[index].advance
            }
        }
        if usesLineTiming {
            let ordered = glyphs.indices.sorted { glyphs[$0].stringIndex < glyphs[$1].stringIndex }
            let total = max(1, ordered.reduce(CGFloat.zero) { $0 + glyphs[$1].advance })
            var offset: CGFloat = 0
            for index in ordered {
                glyphs[index].fraction = offset / total
                glyphs[index].share = max(0.001, glyphs[index].advance / total)
                offset += glyphs[index].advance
            }
        }
    }
}

final class KaraokeTextCanvas: UIView {
    private var plan: KaraokeTextPlan?
    private var currentMs = 0
    private var active = false
    private var renderingMotion = false
    private var marker: UIColor?
    private var markerConnected = false
    private var motions: [KaraokeWordMotion] = []
    private var onSeek: (() -> Void)?
    private let haloLayer = CALayer()
    private var halo = KaraokeSpring(position: 0, frequency: 1, damping: 0.5)
    private var haloStamp: TimeInterval?
    private static let haloCurve = KaraokeAnimationCurve(points: [(0, 0), (1, 1)])

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        clipsToBounds = false
        haloLayer.shadowOffset = .zero
        layer.addSublayer(haloLayer)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(seek)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "Seek to this lyric"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func seek() { onSeek?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let plan { updateHalo(in: plan) }
    }

    func update(plan: KaraokeTextPlan, currentMs: Int, active: Bool,
                marker: UIColor?, connected: Bool, onSeek: @escaping () -> Void) {
        let changed = self.plan !== plan || self.active != active || self.currentMs != currentMs
        if self.plan !== plan {
            motions = plan.segments.map { _ in KaraokeWordMotion() }
            halo = KaraokeSpring(position: 0, frequency: 1, damping: 0.5)
            haloStamp = nil
            accessibilityLabel = plan.text
        }
        self.plan = plan
        self.active = active
        self.marker = marker
        markerConnected = connected
        self.onSeek = onSeek
        updateMotion(at: currentMs)
        if changed || renderingMotion { setNeedsDisplay() }
    }

    private func updateMotion(at position: Int) {
        let seek = abs(position - currentMs) > 500
        currentMs = position
        guard let plan else { return }
        let stamp = ProcessInfo.processInfo.systemUptime
        let dt = min(0.05, max(0, stamp - (haloStamp ?? stamp)))
        let start = plan.startMs
        let end = plan.endMs
        let progress = min(1, max(0, Double(position - start) / Double(max(1, end - start))))
        let glow = active ? (plan.isInterlude
            ? KaraokeAnimationCurve.interludeGlow(elapsed: Double(position - start), duration: Double(end - start))
            : Self.haloCurve.value(at: progress)) : 0
        _ = halo.step(goal: glow, dt: dt, snap: seek || haloStamp == nil || UIAccessibility.isReduceMotionEnabled)
        haloStamp = stamp
        if active || renderingMotion {
            for index in plan.segments.indices {
                let part = plan.segments[index]
                motions[index].update(currentMs: position, startMs: part.timing.startMs, endMs: part.timing.endMs,
                    letterCount: !plan.rtl && part.timing.endMs - part.timing.startMs >= 1000 ? part.glyphs.count : 0, active: active, stamp: stamp)
            }
        }
        renderingMotion = active || motions.contains { !$0.isAtRest } || abs(halo.position) > 0.001 || abs(halo.velocity) > 0.001
        updateHalo(in: plan)
    }

    private func transform(for glyph: KaraokeTextPlan.Glyph, in plan: KaraokeTextPlan) -> (CGAffineTransform, KaraokeMotionSample) {
        guard renderingMotion, glyph.segment < motions.count else { return (.init(translationX: glyph.position.x, y: glyph.position.y), KaraokeMotionSample()) }
        let motion = motions[glyph.segment]
        let letter = glyph.rank < motion.letters.count
        let sample = letter ? motion.letters[glyph.rank] : motion.word
        let center = letter ? glyph.position.x + glyph.bounds.midX : plan.segments[glyph.segment].bounds.midX
        let scale = CGFloat(sample.scale)
        let matrix = CGAffineTransform(translationX: center, y: glyph.position.y - CGFloat(sample.offset) * plan.fontSize * (letter ? 2 : 1))
            .scaledBy(x: scale, y: scale).translatedBy(x: glyph.position.x - center, y: 0)
        return (matrix, sample)
    }

    func containsInk(_ point: CGPoint) -> Bool {
        guard let plan, bounds.contains(point) else { return false }
        let point = CGPoint(x: point.x - plan.horizontalGutter, y: point.y - plan.verticalGutter)
        return plan.glyphs.contains { glyph in
            let box = glyph.bounds.applying(transform(for: glyph, in: plan).0)
            let ui = CGRect(x: box.minX, y: plan.height - box.maxY, width: box.width, height: box.height)
            return ui.insetBy(dx: -1.5, dy: -1.5).contains(point)
        }
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { containsInk(point) }
    override var accessibilityFrame: CGRect {
        get {
            guard let plan else { return super.accessibilityFrame }
            return convert(plan.inkBounds.offsetBy(dx: plan.horizontalGutter, dy: plan.verticalGutter), to: nil)
        }
        set { super.accessibilityFrame = newValue }
    }
    override func accessibilityActivate() -> Bool { onSeek?(); return true }

    private func updateHalo(in plan: KaraokeTextPlan) {
        let amount = min(1, max(0, halo.position))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        haloLayer.frame = bounds
        haloLayer.shadowColor = plan.inkColor.cgColor
        haloLayer.shadowOpacity = plan.isInterlude || marker != nil ? 0 : Float(amount * 0.5)
        haloLayer.shadowRadius = 4 + 8 * amount
        if !plan.isInterlude, amount > 0.001 {
            let outline = CGMutablePath()
            let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                tx: plan.horizontalGutter, ty: plan.verticalGutter + plan.height)
            for glyph in plan.glyphs {
                if let path = glyph.path {
                    outline.addPath(path, transform: transform(for: glyph, in: plan).0.concatenating(flip))
                }
            }
            haloLayer.shadowPath = outline
        } else { haloLayer.shadowPath = nil }
        CATransaction.commit()
    }

    override func draw(_ rect: CGRect) {
        guard let plan, let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        if let marker { drawMarker(marker, in: context, plan: plan) }
        context.translateBy(x: plan.horizontalGutter, y: plan.verticalGutter + plan.height)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        if !renderingMotion { CTFrameDraw(plan.frame, context); context.restoreGState(); return }
        if plan.isInterlude {
            // Match the plugin's 4–10 px shadow once for the whole group, on one clock.
            let glow = min(1, max(0, halo.position))
            context.setShadow(offset: .zero, blur: CGFloat(4 + 6 * glow), color: plan.glowInks[Int(glow * 64)])
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        for glyph in plan.glyphs {
            let part = plan.segments[glyph.segment]
            let progress = min(1, max(0, Double(currentMs - part.highlightStartMs) / Double(max(1, part.highlightEndMs - part.highlightStartMs))))
            let glow = currentMs < part.highlightStartMs ? 0 : (currentMs <= part.highlightEndMs ? progress : max(0, 1 - Double(currentMs - part.highlightEndMs) / 350))
            let fill = plan.fillInks[min(64, max(0, Int(progress * 64)))]
            // Feather over several letters, rather than cutting through one glyph.
            let count = plan.usesLineTiming ? plan.glyphs.count : part.glyphs.count
            let feather = max(0.10, min(0.5, 2.5 / Double(max(1, count))))
            let front = CGFloat(-feather + progress * (1 + 2 * feather))
            let (matrix, _) = transform(for: glyph, in: plan)
            context.saveGState()
            context.concatenate(matrix)
            if marker == nil, !plan.isInterlude, glow > 0.01 {
                context.setShadow(offset: .zero, blur: CGFloat(4 + 10 * glow), color: plan.glowInks[min(64, max(0, Int(glow * 64)))])
            }
            if let path = glyph.path {
                context.setFillColor(marker != nil ? UIColor.white.cgColor : (active ? fill : plan.baseInk))
                context.addPath(path)
                context.fillPath()
                if marker == nil, active, !plan.isInterlude, progress > 0, progress < 1, let gradient = plan.sweepGradient {
                    context.setShadow(offset: .zero, blur: 0, color: nil)
                    context.addPath(path); context.clip()
                    // Replace the foreground while retaining the glow outside its outline.
                    context.setBlendMode(.copy)
                    let origin = glyph.rtl ? glyph.bounds.maxX : glyph.bounds.minX
                    let span = glyph.rtl ? -glyph.bounds.width : glyph.bounds.width
                    let start = origin + span * (front - CGFloat(feather) - glyph.fraction) / glyph.share
                    let end = origin + span * (front + CGFloat(feather) - glyph.fraction) / glyph.share
                    context.drawLinearGradient(gradient, start: CGPoint(x: start, y: 0), end: CGPoint(x: end, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            } else {
                var value = glyph.value
                var zero = CGPoint.zero
                context.setFillColor(plan.baseInk)
                context.setAlpha(active ? fill.alpha : 1)
                CTFontDrawGlyphs(glyph.font, &value, &zero, 1, context)
            }
            context.restoreGState()
        }
        if plan.isInterlude { context.endTransparencyLayer() }
        context.restoreGState()
    }

    private func drawMarker(_ color: UIColor, in context: CGContext, plan: KaraokeTextPlan) {
        let position = Double(currentMs) / 1_000
        let box = plan.inkBounds.offsetBy(dx: plan.horizontalGutter, dy: plan.verticalGutter)
        let em = plan.fontSize
        var reveal = CGFloat.zero
        for (index, segment) in plan.segments.enumerated() {
            let start = Double(segment.highlightStartMs) / 1_000
            let end = Double(segment.highlightEndMs) / 1_000
            let following = plan.segments.indices.contains(index + 1)
                ? Double(plan.segments[index + 1].highlightStartMs) / 1_000 : nil
            let timing = markerConnected ? end : HighlighterTiming.strokeEnd(start: start, end: end, following: following)
            let progress = HighlighterTiming.progress(at: position, start: start, end: timing)
            let leading = plan.rtl ? plan.inkBounds.maxX - segment.bounds.maxX : segment.bounds.minX - plan.inkBounds.minX
            if progress > 0 { reveal = max(reveal, leading + segment.bounds.width * progress) }
        }
        guard reveal > 0.5 else { return }
        let leading = markerConnected ? 0 : em * 0.16 * min(1, reveal / max(1, em * 0.5))
        let height = box.height * 0.84
        let band = CGRect(x: plan.rtl ? box.maxX - reveal : box.minX - leading,
                          y: box.midY - height / 2, width: reveal + leading, height: height)
        let duration = Double(plan.endMs - plan.startMs) / 1_000
        let alpha = markerConnected ? 0.24 : HighlighterTiming.alpha(widthEm: box.width / em, duration: duration)
        context.addPath(HighlighterBand.path(in: band, em: em, rtl: plan.rtl).cgPath)
        context.setFillColor(color.withAlphaComponent(alpha).cgColor)
        context.fillPath()
        let tipOpacity = max(0, 1 - Double(max(0, currentMs - plan.endMs)) / 300)
        if !markerConnected, active, tipOpacity > 0 {
            let nib = min(reveal, em * 0.42)
            let tip = CGRect(x: plan.rtl ? band.minX - nib * 0.65 : band.maxX - nib * 0.35,
                             y: band.minY, width: nib, height: height)
            context.addPath(HighlighterBand.path(in: tip, em: em, rtl: plan.rtl).cgPath)
            context.setFillColor(color.withAlphaComponent(0.88 * tipOpacity).cgColor)
            context.fillPath()
        }
    }
}
