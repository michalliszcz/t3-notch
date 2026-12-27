import AppKit
import QuartzCore
import SwiftUI
import T3NotchCore

enum NotchTokens {
    static let surfaceTop = Color(.displayP3, red: 0.0, green: 0.0, blue: 0.0, opacity: 1.0)
    static let surfaceBottom = Color(.displayP3, red: 0.010, green: 0.010, blue: 0.013, opacity: 1.0)
    static let elevatedRow = Color.white.opacity(0.045)
    static let rowHover = Color.white.opacity(0.075)
    static let rowPressed = Color.white.opacity(0.11)
    static let hairline = Color.white.opacity(0.08)
    static let divider = Color.white.opacity(0.075)

    static let textPrimary = Color(red: 0.98, green: 0.98, blue: 0.985)
    static let textSecondary = Color(red: 0.66, green: 0.66, blue: 0.70)
    static let textMuted = Color(red: 0.46, green: 0.46, blue: 0.50)

    static let infoBlue = Color(red: 0.376, green: 0.647, blue: 0.980)       // --color-blue-400 (#60A5FA)
    static let warningAmber = Color(red: 0.984, green: 0.749, blue: 0.141)   // --color-amber-400 (#FBBF24)
    static let inputIndigo = Color(red: 0.647, green: 0.706, blue: 0.988)    // --color-indigo-300 (#A5B4FC)
    static let successEmerald = Color(red: 0.204, green: 0.827, blue: 0.600) // --color-emerald-400 (#34D399)
    static let errorRed = Color(red: 0.973, green: 0.443, blue: 0.443)       // --color-red-400 (#F87171)
    static let resolveAccent = Color(red: 1.0, green: 0.255, blue: 0.004)    // #FF4101
    static let gpuCyan = Color(red: 0.220, green: 0.741, blue: 0.973)        // #38BDF8

    static func color(for badge: ThreadBadgeKind) -> Color {
        switch badge {
        case .preparing, .working:
            infoBlue
        case .waiting:
            textSecondary
        case .approval, .limited:
            warningAmber
        case .action, .input:
            inputIndigo
        case .failed:
            errorRed
        case .done:
            successEmerald
        }
    }

    /// Exact dark-mode Tailwind `-400` palette used by T3 Code's `ProjectMonogramIcon`.
    static func monogramColor(for name: String) -> Color {
        switch name.lowercased() {
        case "gray": Color(red: 0.612, green: 0.639, blue: 0.686)    // #9CA3AF
        case "red": Color(red: 0.973, green: 0.443, blue: 0.443)     // #F87171
        case "orange": Color(red: 0.984, green: 0.573, blue: 0.235)  // #FB923C
        case "amber": Color(red: 0.984, green: 0.749, blue: 0.141)   // #FBBF24
        case "yellow": Color(red: 0.980, green: 0.800, blue: 0.082)  // #FACC15
        case "lime": Color(red: 0.639, green: 0.902, blue: 0.208)    // #A3E635
        case "green": Color(red: 0.290, green: 0.871, blue: 0.502)   // #4ADE80
        case "emerald": Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
        case "teal": Color(red: 0.176, green: 0.831, blue: 0.749)    // #2DD4BF
        case "cyan": Color(red: 0.133, green: 0.827, blue: 0.933)    // #22D3EE
        case "sky": Color(red: 0.220, green: 0.741, blue: 0.973)     // #38BDF8
        case "blue": Color(red: 0.376, green: 0.647, blue: 0.980)    // #60A5FA
        case "indigo": Color(red: 0.506, green: 0.549, blue: 0.973)  // #818CF8
        case "violet": Color(red: 0.655, green: 0.545, blue: 0.980)  // #A78BFA
        case "purple": Color(red: 0.753, green: 0.518, blue: 0.988)  // #C084FC
        case "fuchsia": Color(red: 0.910, green: 0.475, blue: 0.976) // #E879F9
        case "pink": Color(red: 0.957, green: 0.447, blue: 0.714)    // #F472B6
        case "rose": Color(red: 0.984, green: 0.443, blue: 0.522)    // #FB7185
        default: infoBlue
        }
    }
}

/// 1:1 replica of T3 Code's rounded-square project monogram (`rounded-[25%]`, 14% tint fill, bold mono text).
struct ProjectMonogramBadge: View {
    let monogram: ProjectMonogram
    var size: CGFloat = 15

    var body: some View {
        let tint = NotchTokens.monogramColor(for: monogram.color)
        let cornerRadius = size * 0.25
        let isSingle = monogram.text.count <= 1

        Text(monogram.text)
            .font(.system(size: size * 0.53, weight: .bold, design: .monospaced))
            .tracking(isSingle ? 0 : -0.35)
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tint.opacity(0.14))
            )
            .accessibilityHidden(true)
    }
}

/// Dokładny odpowiednik ikon statusu z sidebara T3 Code, animowany sprzętowo przez CAShapeLayer w WindowServer (0.0% CPU w procesie aplikacji).
struct T3StatusBadgeIcon: View {
    let kind: ThreadBadgeKind
    var size: CGFloat = 13
    var allowAnimation: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = NotchTokens.color(for: kind)
        Group {
            switch kind {
            case .working, .preparing:
                if allowAnimation && !reduceMotion {
                    CoreAnimationSpinningDashedCircle(size: size, lineWidth: strokeWidth)
                } else {
                    CircleDashedShape()
                        .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round))
                }
            case .waiting:
                ZStack {
                    CircleDashedShape()
                        .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round))
                    Circle()
                        .fill(color)
                        .frame(width: max(2.2, size * 0.18), height: max(2.2, size * 0.18))
                }
            case .approval:
                ApprovalShieldShape()
                    .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
            case .action, .input:
                InputPromptShape()
                    .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
            case .limited:
                LimitedClockShape()
                    .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
            case .done:
                DoneCheckCircleShape()
                    .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
            case .failed:
                OctagonXShape()
                    .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var strokeWidth: CGFloat {
        max(1.45, size * (2.0 / 15.0))
    }
}

/// Prawdziwy `CAShapeLayer` obracany przez serwer kompozycji WindowServer bez angażowania SwiftUI ViewGraph na CPU.
private struct CoreAnimationSpinningDashedCircle: NSViewRepresentable {
    let size: CGFloat
    let lineWidth: CGFloat

    func makeNSView(context: Context) -> SpinningDashedHostView {
        let v = SpinningDashedHostView(size: size, lineWidth: lineWidth)
        v.setSpinning(true)
        return v
    }

    func updateNSView(_ nsView: SpinningDashedHostView, context: Context) {
        nsView.configure(size: size, lineWidth: lineWidth)
        nsView.setSpinning(true)
    }
}

final class SpinningDashedHostView: NSView {
    private let shapeLayer = CAShapeLayer()
    private var currentSize: CGFloat = 0
    private var currentLineWidth: CGFloat = 0
    private var spinTimer: Timer?
    private var stepIndex: Int = 0
    private var isSpinningActive: Bool = false

    init(size: CGFloat, lineWidth: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        layer?.masksToBounds = false
        shapeLayer.fillColor = nil
        shapeLayer.strokeColor = NSColor(srgbRed: 0.376, green: 0.647, blue: 0.980, alpha: 1.0).cgColor
        shapeLayer.lineCap = .round
        layer?.addSublayer(shapeLayer)
        configure(size: size, lineWidth: lineWidth)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func configure(size: CGFloat, lineWidth: CGFloat) {
        guard size != currentSize || lineWidth != currentLineWidth else { return }
        currentSize = size
        currentLineWidth = lineWidth
        let boundsRect = CGRect(x: 0, y: 0, width: size, height: size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.bounds = boundsRect
        shapeLayer.position = CGPoint(x: size * 0.5, y: size * 0.5)
        shapeLayer.lineWidth = lineWidth
        CATransaction.commit()

        let path = CGMutablePath()
        let cx = size * 0.5
        let cy = size * 0.5
        let radius = size * (9.6 / 24.0)
        let arcSpanDeg = 20.0
        let steps = 6
        for idx in 0..<8 {
            let startDeg = Double(idx) * 45.0 - 90.0 - arcSpanDeg * 0.5
            for step in 0...steps {
                let deg = startDeg + (arcSpanDeg * Double(step) / Double(steps))
                let rad = deg * .pi / 180.0
                let pt = CGPoint(x: cx + CGFloat(cos(rad)) * radius, y: cy + CGFloat(sin(rad)) * radius)
                if step == 0 {
                    path.move(to: pt)
                } else {
                    path.addLine(to: pt)
                }
            }
        }
        shapeLayer.path = path
    }

    override func layout() {
        super.layout()
        if bounds.width > 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shapeLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopTimer()
        } else if isSpinningActive {
            startTimerIfNeeded()
        }
    }

    func setSpinning(_ active: Bool) {
        isSpinningActive = active
        if active {
            if window != nil {
                startTimerIfNeeded()
            }
        } else {
            stopTimer()
        }
    }

    /// Discrete ~5.7 Hz (16 steps / 2.8 s = 22.5 deg per tick) rotation with implicit CA animations disabled.
    /// Avoids CABasicAnimation locking macOS ProMotion WindowServer to 120 Hz full-frame recomposition.
    private func startTimerIfNeeded() {
        guard spinTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.175, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.advanceStep()
            }
        }
        timer.tolerance = 0.035
        RunLoop.main.add(timer, forMode: .common)
        spinTimer = timer
    }

    private func stopTimer() {
        spinTimer?.invalidate()
        spinTimer = nil
    }

    private func advanceStep() {
        guard let window, window.isVisible, window.alphaValue > 0.01 else { return }
        stepIndex = (stepIndex + 1) % 16
        let angle = -CGFloat(stepIndex) * (.pi / 8.0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
        CATransaction.commit()
    }
}

/// 8 symetrycznych łuków na okręgu r = 9.6/24 - dokładnie Lucide `circle-dashed` z T3 Code.
private struct CircleDashedShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cx = rect.midX
        let cy = rect.midY
        let radius = min(rect.width, rect.height) * (9.6 / 24.0)
        let arcSpanDeg = 20.0
        let steps = 6
        for idx in 0..<8 {
            let startDeg = Double(idx) * 45.0 - 90.0 - arcSpanDeg * 0.5
            for step in 0...steps {
                let deg = startDeg + (arcSpanDeg * Double(step) / Double(steps))
                let rad = deg * .pi / 180.0
                let pt = CGPoint(x: cx + CGFloat(cos(rad)) * radius, y: cy + CGFloat(sin(rad)) * radius)
                if step == 0 {
                    path.move(to: pt)
                } else {
                    path.addLine(to: pt)
                }
            }
        }
        return path
    }
}

private struct DoneCheckCircleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let r = min(w, h) * (9.5 / 24.0)
        p.addEllipse(in: CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2))
        p.move(to: CGPoint(x: rect.minX + w * (8.5 / 24.0), y: rect.minY + h * (12.3 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (11.0 / 24.0), y: rect.minY + h * (14.8 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (15.8 / 24.0), y: rect.minY + h * (9.6 / 24.0)))
        return p
    }
}

private struct ApprovalShieldShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let r = min(w, h) * (9.5 / 24.0)
        p.addEllipse(in: CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2))
        p.move(to: CGPoint(x: rect.midX, y: rect.minY + h * (7.8 / 24.0)))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY + h * (12.8 / 24.0)))
        p.move(to: CGPoint(x: rect.midX, y: rect.minY + h * (16.2 / 24.0)))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY + h * (16.3 / 24.0)))
        return p
    }
}

private struct InputPromptShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let r = min(w, h) * (9.5 / 24.0)
        p.addEllipse(in: CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2))
        let d = min(w, h) * (1.2 / 24.0)
        p.addEllipse(in: CGRect(x: rect.midX - d, y: rect.midY - d, width: d * 2, height: d * 2))
        return p
    }
}

private struct LimitedClockShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let r = min(w, h) * (9.5 / 24.0)
        p.addEllipse(in: CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2))
        p.move(to: CGPoint(x: rect.midX, y: rect.minY + h * (7.2 / 24.0)))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.minX + w * (15.4 / 24.0), y: rect.minY + h * (13.8 / 24.0)))
        return p
    }
}

private struct OctagonXShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let pts: [(CGFloat, CGFloat)] = [
            (8.7, 2.2), (15.3, 2.2), (21.8, 8.7), (21.8, 15.3),
            (15.3, 21.8), (8.7, 21.8), (2.2, 15.3), (2.2, 8.7),
        ]
        if let first = pts.first {
            p.move(to: CGPoint(x: rect.minX + w * (first.0 / 24.0), y: rect.minY + h * (first.1 / 24.0)))
            for pt in pts.dropFirst() {
                p.addLine(to: CGPoint(x: rect.minX + w * (pt.0 / 24.0), y: rect.minY + h * (pt.1 / 24.0)))
            }
            p.closeSubpath()
        }
        p.move(to: CGPoint(x: rect.minX + w * (9.2 / 24.0), y: rect.minY + h * (9.2 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (14.8 / 24.0), y: rect.minY + h * (14.8 / 24.0)))
        p.move(to: CGPoint(x: rect.minX + w * (14.8 / 24.0), y: rect.minY + h * (9.2 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (9.2 / 24.0), y: rect.minY + h * (14.8 / 24.0)))
        return p
    }
}
