import SwiftUI

/// Kształt górnego paska notcha doklejony do górnej krawędzi ekranu z wklęsłymi uszami u góry.
/// Gdy `bottomCornerRadius == 0`, dolna krawędź łączy się bezszwowo z wysuwaną w dół szufladą pod paskiem menu.
struct TopNotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let tr = min(topCornerRadius, rect.width * 0.15, rect.height * 0.48)
        let br = max(0, min(bottomCornerRadius, (rect.width - 2 * tr) * 0.45, rect.height - tr))

        let leftBodyX = rect.minX + tr
        let rightBodyX = rect.maxX - tr

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))

        p.addQuadCurve(
            to: CGPoint(x: leftBodyX, y: rect.minY + tr),
            control: CGPoint(x: leftBodyX, y: rect.minY)
        )

        p.addLine(to: CGPoint(x: leftBodyX, y: rect.maxY - br))

        if br > 0.1 {
            p.addQuadCurve(
                to: CGPoint(x: leftBodyX + br, y: rect.maxY),
                control: CGPoint(x: leftBodyX, y: rect.maxY)
            )
            p.addLine(to: CGPoint(x: rightBodyX - br, y: rect.maxY))
            p.addQuadCurve(
                to: CGPoint(x: rightBodyX, y: rect.maxY - br),
                control: CGPoint(x: rightBodyX, y: rect.maxY)
            )
        } else {
            p.addLine(to: CGPoint(x: rightBodyX, y: rect.maxY))
        }

        p.addLine(to: CGPoint(x: rightBodyX, y: rect.minY + tr))

        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rightBodyX, y: rect.minY)
        )

        p.closeSubpath()
        return p
    }
}

/// Obrys 1px górnego paska (gdy szuflada jest rozwinięta i `includeBottomEdge == false`, rysuje tylko lewą i prawą ściankę).
struct TopNotchRimShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var includeBottomEdge: Bool = true

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let tr = min(topCornerRadius, rect.width * 0.15, rect.height * 0.48)
        let br = includeBottomEdge ? max(0, min(bottomCornerRadius, (rect.width - 2 * tr) * 0.45, rect.height - tr)) : 0
        let leftBodyX = rect.minX + tr
        let rightBodyX = rect.maxX - tr

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: leftBodyX, y: rect.minY + tr),
            control: CGPoint(x: leftBodyX, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: leftBodyX, y: rect.maxY - br))

        if includeBottomEdge {
            if br > 0.1 {
                p.addQuadCurve(
                    to: CGPoint(x: leftBodyX + br, y: rect.maxY),
                    control: CGPoint(x: leftBodyX, y: rect.maxY)
                )
                p.addLine(to: CGPoint(x: rightBodyX - br, y: rect.maxY))
                p.addQuadCurve(
                    to: CGPoint(x: rightBodyX, y: rect.maxY - br),
                    control: CGPoint(x: rightBodyX, y: rect.maxY)
                )
            } else {
                p.addLine(to: CGPoint(x: rightBodyX, y: rect.maxY))
            }
            p.addLine(to: CGPoint(x: rightBodyX, y: rect.minY + tr))
            p.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY),
                control: CGPoint(x: rightBodyX, y: rect.minY)
            )
        } else {
            p.move(to: CGPoint(x: rightBodyX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rightBodyX, y: rect.minY + tr))
            p.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY),
                control: CGPoint(x: rightBodyX, y: rect.minY)
            )
        }
        return p
    }
}

/// Kształt wysuwanej w dół szuflady pod paskiem menu (płaska góra + zaokrąglone dolne rogi).
struct BottomDrawerShape: Shape {
    var bottomCornerRadius: CGFloat

    var animatableData: CGFloat {
        get { bottomCornerRadius }
        set { bottomCornerRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let br = max(0, min(bottomCornerRadius, rect.width * 0.45, rect.height * 0.85))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - br))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + br, y: rect.maxY),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - br, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

/// Obrys 1px wysuwanej w dół szuflady (tylko boki i zaokrąglony dół, bez podwójnej kreski u góry).
struct BottomDrawerRimShape: Shape {
    var bottomCornerRadius: CGFloat

    var animatableData: CGFloat {
        get { bottomCornerRadius }
        set { bottomCornerRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let br = max(0, min(bottomCornerRadius, rect.width * 0.45, rect.height * 0.85))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - br))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + br, y: rect.maxY),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - br, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return p
    }
}

/// Kształt lewego minimalistycznego skrzydełka doklejonego z lewej strony fizycznego notcha MacBooka Pro.
/// Prawa część pokrywa obszar fizycznego wycięcia ekranu (dając ciągłą strefę hovera), a lewa tworzy gładkie ucho z kółeczkiem statusu.
struct HardwareLeftWingNotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var rightInset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let tr = min(topCornerRadius, rect.width * 0.15, rect.height * 0.45)
        let br = max(0, min(bottomCornerRadius, rect.height - tr, rect.width * 0.35))
        let leftBodyX = rect.minX + tr
        let rightX = max(leftBodyX + br, rect.maxX - rightInset)

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: leftBodyX, y: rect.minY + tr),
            control: CGPoint(x: leftBodyX, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: leftBodyX, y: rect.maxY - br))
        p.addQuadCurve(
            to: CGPoint(x: leftBodyX + br, y: rect.maxY),
            control: CGPoint(x: leftBodyX, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rightX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rightX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

/// Subtelny obrys 1px lewego skrzydełka przy fizycznym notchu (wyłącznie na widocznej lewej krawędzi i dole skrzydełka).
struct HardwareLeftWingRimShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var visibleWingWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        let tr = min(topCornerRadius, rect.width * 0.15, rect.height * 0.45)
        let br = max(0, min(bottomCornerRadius, rect.height - tr, visibleWingWidth * 0.7))
        let leftBodyX = rect.minX + tr
        let wingEndX = min(rect.maxX, leftBodyX + visibleWingWidth + 4)

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: leftBodyX, y: rect.minY + tr),
            control: CGPoint(x: leftBodyX, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: leftBodyX, y: rect.maxY - br))
        p.addQuadCurve(
            to: CGPoint(x: leftBodyX + br, y: rect.maxY),
            control: CGPoint(x: leftBodyX, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: wingEndX, y: rect.maxY))
        return p
    }
}
