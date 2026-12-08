import SwiftUI

/// A copy of the app's mark (the logo, 710 x 803 in its own units), for the tests, as a shape, filled even-odd so its opening is a plain cut-out.
/// Its body is units 72 to 600 and its three prongs, the two wings and the tail, hang below to 875.
struct TestMark: Shape {
    /// The logo's own box.
    private static let box = CGRect(x: -355, y: 72, width: 710, height: 803)

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / Self.box.width, rect.height / Self.box.height)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + x * scale, y: rect.minY + (y - Self.box.minY) * scale)
        }
        var p = Path()
        p.move(to: pt(0, 72))
        p.addCurve(to: pt(296, 255), control1: pt(163.5, 72), control2: pt(296, 154))
        p.addCurve(to: pt(181, 430), control1: pt(296, 320), control2: pt(205, 380))
        p.addLine(to: pt(181, 486))
        p.addCurve(to: pt(336, 598.4), control1: pt(181, 516), control2: pt(262, 566))
        p.addCurve(to: pt(349.25, 655.13), control1: pt(354.51, 610.98), control2: pt(360.27, 635.65))
        p.addCurve(to: pt(293.8, 673), control1: pt(338.23, 674.61), control2: pt(314.12, 682.38))
        p.addCurve(to: pt(170, 642), control1: pt(262, 670), control2: pt(215, 655))
        p.addCurve(to: pt(40, 745), control1: pt(128, 640), control2: pt(58, 659))
        p.addCurve(to: pt(33, 842), control1: pt(34, 785), control2: pt(30, 782))
        p.addCurve(to: pt(0, 875), control1: pt(33, 860.23), control2: pt(18.23, 875))
        p.addCurve(to: pt(-33, 842), control1: pt(-18.23, 875), control2: pt(-33, 860.23))
        p.addCurve(to: pt(-40, 745), control1: pt(-30, 782), control2: pt(-34, 785))
        p.addCurve(to: pt(-170, 642), control1: pt(-58, 659), control2: pt(-128, 640))
        p.addCurve(to: pt(-293.8, 673), control1: pt(-215, 655), control2: pt(-262, 670))
        p.addCurve(to: pt(-349.25, 655.13), control1: pt(-314.12, 682.38), control2: pt(-338.23, 674.61))
        p.addCurve(to: pt(-336, 598.4), control1: pt(-360.27, 635.65), control2: pt(-354.51, 610.98))
        p.addCurve(to: pt(-181, 486), control1: pt(-262, 566), control2: pt(-181, 516))
        p.addLine(to: pt(-181, 430))
        p.addCurve(to: pt(-296, 255), control1: pt(-205, 380), control2: pt(-296, 320))
        p.addCurve(to: pt(0, 72), control1: pt(-296, 154), control2: pt(-163.5, 72))
        p.closeSubpath()
        p.move(to: pt(0, 396))
        p.addCurve(to: pt(125, 497), control1: pt(88, 398), control2: pt(125, 425))
        p.addCurve(to: pt(58, 628), control1: pt(125, 555), control2: pt(88, 598))
        p.addCurve(to: pt(0, 660), control1: pt(44, 642), control2: pt(20, 660))
        p.addCurve(to: pt(-58, 628), control1: pt(-20, 660), control2: pt(-44, 642))
        p.addCurve(to: pt(-125, 497), control1: pt(-88, 598), control2: pt(-125, 555))
        p.addCurve(to: pt(0, 396), control1: pt(-125, 425), control2: pt(-88, 398))
        p.closeSubpath()
        return p
    }
}
