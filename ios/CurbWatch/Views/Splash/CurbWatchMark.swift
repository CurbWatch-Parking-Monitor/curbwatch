import SwiftUI

/// The CurbWatch mark from the app icon, in the icon's 1024 × 1024 units.
///
/// A C rings a W, and a Mustang drives out of the C's lower end: the C's round end cap
/// is the car's front wheel. Both of the W's top tips sit on the C's centre line, the
/// left one in the gap the W cuts through the C and the right one just past the C's
/// opening. The launch splash traces that circle: out of the wheel, round the C, and
/// into the W where its tip meets the circle.
///
/// The outlines are the icon's own (`curbwatch_icon_1_dark.svg` and
/// `curbwatch_icon_4_light.svg`), so the splash ends on exactly the icon's artwork.
enum CurbWatchMark {
    // MARK: Outlines

    /// The C's long arc: from the front wheel, under the car and up the left side, where
    /// the W's left arm cuts it off.
    static let lowerArc = Path(svgData: "M 186.5 359.0 C 181.6 369.3, 170.3 396.0, 165.6 412.6 C 160.3 430.9, 155.3 455.9, 153.3 474.8 C 151.2 493.9, 151.0 519.8, 152.2 539.1 C 153.1 555.1, 156.6 576.4, 160.2 592.1 C 164.1 608.8, 171.1 630.8, 177.4 646.8 C 182.9 660.8, 191.5 679.0, 199.3 691.8 C 210.0 709.1, 225.8 731.4, 239.0 747.0 C 250.7 760.8, 267.9 777.8, 281.9 789.3 C 296.2 801.2, 316.7 815.3, 332.8 824.7 C 347.7 833.4, 368.6 843.2, 384.7 849.3 C 401.5 855.6, 424.5 862.4, 442.1 865.9 C 459.7 869.5, 483.6 872.4, 501.6 872.9 C 520.2 873.4, 546.9 870.9, 563.7 869.1 C 573.1 868.2, 585.6 865.5, 594.8 863.2 C 605.4 860.7, 619.5 857.2, 629.6 853.1 C 647.4 845.8, 676.8 831.8, 693.4 823.1 C 702.4 818.3, 714.7 809.5, 721.8 804.3 C 725.3 801.7, 730.2 797.9, 732.5 794.1 C 735.6 789.2, 739.0 781.7, 739.5 775.9 C 740.0 770.0, 738.2 762.0, 735.7 756.6 C 733.5 751.8, 728.7 746.4, 724.5 743.2 C 720.6 740.3, 714.3 737.6, 709.5 736.8 C 704.2 735.9, 696.6 735.5, 691.8 737.9 C 680.2 743.5, 659.7 759.8, 645.2 767.9 C 634.1 774.0, 618.5 780.7, 606.6 785.0 C 595.8 788.9, 580.9 793.0, 569.6 795.2 C 555.8 797.9, 537.1 800.6, 523.0 801.1 C 507.2 801.6, 486.1 800.5, 470.5 798.4 C 457.7 796.7, 440.9 792.7, 428.7 788.8 C 413.8 784.0, 394.4 776.5, 380.5 769.5 C 367.2 762.8, 350.3 751.4, 338.7 743.2 C 331.3 738.0, 322.0 730.3, 315.6 723.9 C 305.3 713.7, 290.7 697.9, 281.3 686.4 C 275.3 679.1, 268.3 668.4, 263.6 660.2 C 256.7 647.8, 247.9 631.0, 242.7 617.8 C 237.2 603.8, 231.4 584.4, 228.3 569.6 C 225.4 556.0, 223.4 537.4, 222.9 523.5 C 222.4 508.7, 223.3 488.9, 225.1 474.2 C 226.7 460.9, 237.3 443.4, 234.2 430.3 C 229.2 409.5, 205.2 372.5, 197.7 359.0 C 196.8 357.4, 194.1 356.2, 192.9 355.3 C 191.3 356.2, 187.4 357.0, 186.5 359.0 Z")

    /// The C's short arc across the top.
    static let topArc = Path(svgData: "M 304.4 233.6 C 303.7 237.8, 304.3 243.5, 305.4 247.6 C 306.5 251.4, 308.9 256.2, 311.3 259.3 C 313.8 262.6, 318.0 266.4, 321.5 268.5 C 325.2 270.6, 330.7 272.8, 334.9 273.3 C 339.9 273.8, 346.9 273.6, 351.5 271.7 C 362.1 267.3, 381.1 255.2, 393.8 249.2 C 402.1 245.2, 413.6 240.8, 422.2 237.9 C 430.9 235.0, 442.7 231.6, 451.7 229.9 C 463.5 227.6, 479.4 225.2, 491.4 224.5 C 505.0 223.7, 523.3 223.8, 536.9 225.1 C 551.4 226.4, 570.5 229.6, 584.6 233.1 C 596.2 235.9, 611.2 241.1, 622.1 246.0 C 637.0 252.6, 660.1 266.2, 670.3 271.1 C 672.7 272.3, 676.3 273.2, 678.9 273.3 C 683.1 273.5, 689.2 273.5, 693.4 272.2 C 697.9 270.8, 703.7 267.7, 707.3 264.7 C 710.6 262.0, 713.9 257.2, 715.9 253.5 C 717.5 250.3, 719.0 245.7, 719.1 242.2 C 719.3 236.8, 718.8 228.8, 717.0 223.4 C 715.5 219.2, 711.6 214.3, 708.4 211.1 C 704.7 207.6, 698.9 204.0, 694.5 201.5 C 686.0 196.8, 671.4 189.4, 661.2 184.9 C 652.1 180.8, 639.7 175.7, 630.2 172.5 C 619.1 168.8, 604.0 164.5, 592.6 161.8 C 582.9 159.5, 569.9 157.1, 560.0 155.9 C 546.0 154.3, 527.4 153.0, 513.3 152.7 C 502.7 152.5, 488.6 153.4, 478.0 154.3 C 467.3 155.3, 453.0 156.7, 442.6 159.1 C 425.5 163.1, 399.2 170.9, 383.1 176.3 C 373.8 179.4, 361.9 184.8, 353.1 189.2 C 343.1 194.1, 328.2 202.3, 320.4 207.4 C 316.8 209.8, 312.5 213.9, 310.3 217.6 C 307.6 221.9, 305.2 228.6, 304.4 233.6 Z")

    static let w = Path(svgData: "M 807.5 299.0 C 806.4 293.0, 803.7 285.1, 800.0 280.2 C 796.5 275.6, 789.1 271.1, 784.5 268.5 C 781.7 266.9, 777.4 266.0, 774.3 265.8 C 770.4 265.5, 765.2 266.0, 761.4 266.9 C 758.4 267.5, 754.5 269.1, 751.8 270.6 C 749.1 272.1, 745.9 274.8, 743.8 277.0 C 741.3 279.6, 738.4 283.5, 736.8 286.7 C 716.1 326.8, 656.0 446.6, 629.1 499.9 C 625.2 493.2, 617.8 481.4, 613.5 473.2 C 600.2 447.3, 568.0 380.2, 555.1 356.3 C 552.3 351.0, 546.4 344.8, 542.3 340.8 C 539.7 338.3, 535.4 335.8, 532.1 334.4 C 527.8 332.5, 521.7 330.6, 517.1 330.1 C 512.3 329.6, 505.7 330.0, 501.0 331.2 C 496.1 332.3, 489.8 334.9, 485.5 337.6 C 481.6 340.0, 476.4 343.8, 474.2 347.8 C 458.2 376.9, 410.9 471.9, 396.5 499.4 L 394.4 500.5 C 366.0 445.0, 303.0 320.0, 280.8 278.6 C 279.0 275.3, 274.4 272.6, 271.1 270.6 C 268.5 269.0, 264.5 267.4, 261.5 266.9 C 257.5 266.1, 252.1 266.0, 248.1 266.3 C 245.5 266.5, 241.9 267.4, 239.5 268.5 C 236.1 270.0, 231.7 272.4, 228.8 274.9 C 225.9 277.3, 222.6 281.2, 220.8 284.5 C 218.7 288.4, 216.8 294.1, 215.9 298.5 C 215.3 301.6, 215.2 306.1, 215.9 309.2 C 217.3 314.9, 220.5 324.1, 223.4 330.1 C 245.6 375.0, 310.3 501.7, 339.2 558.9 C 353.0 556.5, 377.7 551.1, 394.4 549.2 C 413.1 547.1, 441.4 546.4, 457.1 545.5 C 470.2 519.5, 499.8 460.4, 509.6 441.5 L 511.7 440.5 C 528.2 472.3, 564.1 542.5, 577.6 568.0 C 580.0 572.4, 583.6 578.1, 586.8 581.9 C 589.2 584.9, 593.2 588.3, 596.4 590.5 C 600.0 593.0, 605.0 596.3, 609.3 597.5 C 615.9 599.3, 627.3 600.4, 633.4 600.7 C 636.3 600.8, 640.2 600.0, 643.0 599.1 C 647.5 597.6, 653.9 595.2, 658.0 592.6 C 662.5 589.9, 667.8 585.2, 671.4 581.4 C 674.1 578.5, 677.1 574.2, 678.9 570.7 C 703.2 522.6, 783.3 363.4, 806.4 314.5 C 808.4 310.3, 808.4 303.6, 807.5 299.0 Z")

    /// Fill even-odd: the side window, the hood line and the headlight are holes.
    static let car = Path(svgData: "M 277.6 612.5 C 281.3 620.4, 287.3 635.0, 292.6 644.1 C 297.8 653.1, 305.9 664.3, 312.4 672.5 C 317.7 679.2, 325.4 687.6, 331.7 693.4 C 339.9 701.0, 353.4 711.1, 360.6 717.0 L 362.2 715.4 C 359.3 707.6, 352.7 690.7, 350.4 684.3 C 350.0 682.9, 350.0 680.7, 349.9 679.5 L 352.1 677.8 C 405.8 679.9, 593.2 688.1, 648.4 690.7 C 651.5 690.9, 656.0 691.9, 658.6 692.3 L 660.2 695.0 C 656.3 700.6, 648.3 710.8, 644.6 717.5 C 642.4 721.5, 640.7 727.5, 639.8 732.0 C 639.2 735.0, 639.8 739.6, 639.8 742.1 C 643.1 737.1, 648.3 727.2, 653.2 721.8 C 658.9 715.5, 667.4 707.9, 674.6 703.6 C 680.8 699.9, 690.1 696.8, 697.1 695.5 C 703.8 694.3, 713.3 694.9, 719.6 695.5 C 723.6 695.9, 728.8 697.3, 732.5 698.7 C 737.4 700.7, 743.8 703.7, 748.0 706.8 C 752.7 710.1, 758.2 715.4, 762.0 719.6 C 764.8 722.8, 768.0 727.6, 770.0 731.4 C 772.4 735.9, 775.0 742.1, 776.4 747.0 C 777.8 751.5, 779.1 757.8, 779.1 762.5 C 779.2 771.5, 777.5 788.2, 777.0 796.8 C 788.1 796.7, 808.1 797.1, 821.5 796.3 C 836.5 795.3, 858.8 792.2, 871.3 790.9 L 870.2 787.2 C 868.1 785.0, 862.2 781.1, 859.5 779.1 C 861.5 771.1, 867.2 755.1, 867.5 747.0 C 867.7 742.7, 862.4 737.8, 861.1 734.1 C 860.4 732.0, 860.1 728.8, 860.6 726.6 C 862.0 720.4, 867.0 706.5, 869.1 699.8 C 860.6 694.9, 845.5 685.2, 834.8 680.0 C 825.2 675.3, 811.8 670.2, 801.6 667.1 C 789.6 663.5, 773.3 659.6, 760.9 657.5 C 748.0 655.3, 730.6 653.6, 717.5 652.7 C 694.3 651.0, 650.2 648.5, 632.3 648.4 C 627.8 648.3, 621.4 651.2, 617.8 652.1 C 605.9 644.6, 584.8 630.5, 570.1 622.1 C 553.9 612.8, 529.1 599.8, 514.9 593.2 C 508.2 590.0, 498.6 586.9, 491.4 585.1 C 483.3 583.2, 472.3 581.4, 464.0 580.9 C 451.8 580.1, 435.5 580.1, 423.3 580.9 C 411.2 581.6, 395.1 583.5, 383.1 585.7 C 364.3 589.1, 337.8 594.8, 318.8 599.6 C 306.3 602.8, 287.9 609.3, 277.6 612.5 Z M 815.6 738.9 L 829.0 740.5 C 831.4 744.0, 835.7 751.2, 838.6 754.5 C 840.1 756.2, 843.4 757.7, 845.0 758.8 L 833.2 779.1 C 828.3 778.9, 818.4 779.7, 813.4 778.0 C 810.2 777.0, 807.4 772.0, 805.4 770.0 C 806.0 766.1, 806.9 759.0, 808.1 754.5 C 809.1 750.3, 811.5 743.9, 812.9 741.1 L 815.6 738.9 Z M 772.7 697.1 C 775.8 696.9, 781.3 695.9, 785.0 696.1 C 799.0 696.7, 834.0 699.7, 850.4 700.9 L 852.0 703.6 L 841.8 718.6 C 834.4 718.2, 821.1 718.0, 812.3 717.0 C 805.5 716.2, 796.0 715.7, 789.8 712.7 C 783.6 709.6, 777.0 701.0, 772.7 697.1 Z M 314.0 620.5 C 321.2 618.0, 334.0 612.7, 342.9 610.3 C 357.6 606.5, 380.7 601.7, 395.5 599.1 C 404.2 597.5, 416.0 596.3, 424.9 595.9 C 436.3 595.3, 451.6 595.0, 463.0 595.9 C 471.3 596.5, 482.3 598.4, 490.3 600.7 C 497.9 602.8, 507.8 606.8, 514.9 610.3 C 525.5 615.5, 539.4 623.1, 549.2 629.6 C 558.7 635.9, 571.7 646.9, 579.2 652.7 L 561.0 653.2 C 558.1 650.2, 552.9 644.4, 549.2 641.4 C 547.0 639.5, 543.6 637.1, 540.7 636.6 C 536.3 635.8, 529.0 637.0, 525.1 637.1 C 524.2 638.6, 521.9 641.0, 521.4 643.0 C 520.7 645.5, 521.4 649.4, 521.4 651.6 L 519.2 653.2 C 494.8 652.6, 420.6 651.7, 385.8 648.4 C 367.4 646.6, 338.0 638.4, 325.8 635.0 C 322.9 634.2, 319.6 631.4, 317.8 629.1 C 316.0 626.9, 314.9 622.7, 314.0 620.5 Z")

    static let ring: Path = {
        var ring = lowerArc
        ring.addPath(topArc)
        return ring
    }()

    /// Each gradient spans its shapes' bounding box, as in the SVG.
    static let ringBox = ring.cgPath.boundingBoxOfPath
    static let wAndCarBox = w.cgPath.boundingBoxOfPath.union(car.cgPath.boundingBoxOfPath)

    // MARK: The circle the splash traces

    static let center = CGPoint(x: 512, y: 512)
    /// The C's centre line. The C is 72 units thick.
    static let ringRadius: CGFloat = 325
    /// Degrees clockwise from three o'clock. The wheel is the centre of the C's end cap.
    static let wheelAngle = 53.1
    /// The W's top-left tip, in the gap between the C's two arcs.
    static let wStartAngle = 218.7
    /// The W's top-right tip, past the end of the C's top arc.
    static let wEndAngle = 321.1

    /// The W's centre line, from its top-left tip down, up, down and up to its top-right tip.
    static let wSpine = [
        CGPoint(x: 250, y: 302), CGPoint(x: 395, y: 582), CGPoint(x: 511, y: 362),
        CGPoint(x: 629, y: 582), CGPoint(x: 772, y: 302),
    ]

    /// Where the car's body pitches about as it brakes.
    static let carPivot = CGPoint(x: 570, y: 705)

    static func ringPoint(at degrees: Double) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: center.x + ringRadius * cos(radians), y: center.y + ringRadius * sin(radians))
    }

    // MARK: Colours

    /// The C in the dark icon (and the C's light trail in both).
    static let ringGradient = MarkGradient(
        stops: [(0, MarkColor(0x00C6FF)), (0.48, MarkColor(0x3B7BFF)), (1, MarkColor(0x8B2CF5))],
        start: UnitPoint(x: 0.15, y: 0.10), end: UnitPoint(x: 0.85, y: 0.90)
    )

    /// The W and car in the light icon.
    static let wAndCarGradient = MarkGradient(
        stops: [(0, MarkColor(0x007BFF)), (0.5, MarkColor(0x5B4DF7)), (1, MarkColor(0x8E38F5))],
        start: UnitPoint(x: 0.10, y: 0.15), end: UnitPoint(x: 0.90, y: 0.85)
    )

    /// The C in the light icon.
    static let ink = MarkColor(0x171636)

    static let darkBackground = MarkGradient(
        stops: [(0, MarkColor(0x0D0B24)), (0.55, MarkColor(0x160F30)), (1, MarkColor(0x24133B))],
        start: .topLeading, end: .bottomTrailing
    )

    static let lightBackground = MarkGradient(
        stops: [(0, MarkColor(0xFCFCFD)), (0.6, MarkColor(0xF3F1FA)), (1, MarkColor(0xE8E4F6))],
        start: .topLeading, end: .bottomTrailing
    )

    /// The launch screen's solid colour (`LaunchBackground` in the asset catalog), which the
    /// splash's first frame matches before its gradient fades in.
    static func launchColor(isDark: Bool) -> MarkColor {
        isDark ? MarkColor(0x160F30) : MarkColor(0xF3F1FA)
    }
}

/// An sRGB colour that can be mixed.
struct MarkColor {
    var red, green, blue: Double

    init(_ hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    static let white = MarkColor(0xFFFFFF)

    func color(opacity: Double = 1) -> Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }

    func mixed(with other: MarkColor, by amount: Double) -> MarkColor {
        MarkColor(
            red: red + (other.red - red) * amount,
            green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount
        )
    }
}

/// A linear gradient laid out across a shape's bounding box, like SVG's default
/// `objectBoundingBox` gradients.
struct MarkGradient {
    var stops: [(location: Double, color: MarkColor)]
    var start: UnitPoint
    var end: UnitPoint

    var gradient: Gradient {
        Gradient(stops: stops.map { Gradient.Stop(color: $0.color.color(), location: $0.location) })
    }

    /// The gradient's colour at `point`, for a shape whose bounding box is `box`.
    func color(at point: CGPoint, in box: CGRect) -> MarkColor {
        let x = (point.x - box.minX) / box.width - start.x
        let y = (point.y - box.minY) / box.height - start.y
        let dx = end.x - start.x, dy = end.y - start.y
        let along = min(1, max(0, (x * dx + y * dy) / (dx * dx + dy * dy)))
        guard let upper = stops.firstIndex(where: { $0.location >= along }), upper > 0 else {
            return along <= stops[0].location ? stops[0].color : stops[stops.count - 1].color
        }
        let low = stops[upper - 1], high = stops[upper]
        return low.color.mixed(with: high.color, by: (along - low.location) / (high.location - low.location))
    }
}

extension GraphicsContext {
    /// Fills `path` with `gradient` spread across `box`.
    func fill(_ path: Path, with gradient: MarkGradient, in box: CGRect, eoFill: Bool = false) {
        var context = self
        context.clip(to: path, style: FillStyle(eoFill: eoFill))
        context.translateBy(x: box.minX, y: box.minY)
        context.scaleBy(x: box.width, y: box.height)
        context.fill(
            Path(CGRect(x: 0, y: 0, width: 1, height: 1)),
            with: .linearGradient(
                gradient.gradient,
                startPoint: CGPoint(x: gradient.start.x, y: gradient.start.y),
                endPoint: CGPoint(x: gradient.end.x, y: gradient.end.y)
            )
        )
    }
}

extension Path {
    /// Reads SVG path data written with absolute M, L, C and Z commands, which is all the
    /// icon's files use.
    init(svgData: String) {
        self.init()
        let tokens = svgData.split { $0 == " " || $0 == "," || $0.isNewline }
        var index = 0
        var command: Substring = ""
        func number() -> CGFloat {
            defer { index += 1 }
            return CGFloat(Double(tokens[index])!)
        }
        func point() -> CGPoint {
            let x = number()
            return CGPoint(x: x, y: number())
        }
        while index < tokens.count {
            if Double(tokens[index]) == nil {
                command = tokens[index]
                index += 1
            }
            switch command {
            case "M":
                move(to: point())
                command = "L"
            case "L":
                addLine(to: point())
            case "C":
                let control1 = point(), control2 = point()
                addCurve(to: point(), control1: control1, control2: control2)
            case "Z":
                closeSubpath()
                command = ""
            default:
                preconditionFailure("Unsupported SVG path command '\(command)'")
            }
        }
    }
}
