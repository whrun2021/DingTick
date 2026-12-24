import SwiftUI
import DingTickCore

// MARK: - Panel Backdrop & Festive Vector Art

struct PanelSkinBackdrop: View {
    let phase: PhaseStyle

    @Environment(\.appSkin) private var skin
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = colorScheme == .dark
        let palette = SkinPalette(skin: skin, colorScheme: colorScheme)

        ZStack {
            if reduceTransparency {
                Rectangle().fill(palette.panelSolidBackground)
            } else {
                Rectangle().fill(.regularMaterial)
                if skin != .standard {
                    Rectangle().fill(palette.panelTint)
                }
            }

            if let ambientPrimary = palette.ambientPrimary {
                RadialGradient(
                    colors: [ambientPrimary, .clear],
                    center: .topLeading,
                    startRadius: 10,
                    endRadius: 300
                )
            }

            if let ambientSecondary = palette.ambientSecondary {
                RadialGradient(
                    colors: [ambientSecondary, .clear],
                    center: .bottomTrailing,
                    startRadius: 14,
                    endRadius: 280
                )
            }

            RadialGradient(
                colors: [phase.accent.opacity(dark ? 0.14 : 0.09), .clear],
                center: .topTrailing,
                startRadius: 12,
                endRadius: 340
            )

            RadialGradient(
                colors: [phase.secondaryAccent.opacity(dark ? 0.08 : 0.05), .clear],
                center: .bottomLeading,
                startRadius: 12,
                endRadius: 280
            )

            if skin == .christmas {
                christmasCanvas(dark: dark, reduceMotion: reduceMotion)
                    .allowsHitTesting(false)
            } else if skin == .springFestival {
                springFestivalCanvas(reduceMotion: reduceMotion)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.topHairline)
                .frame(height: skin == .standard ? 0.5 : 1.0)
        }
    }

    private func christmasCanvas(dark: Bool, reduceMotion: Bool) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { timeline in
            let elapsed = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                Self.drawChristmasBackdrop(in: &context, size: size, dark: dark, time: elapsed)
            }
        }
    }

    private func springFestivalCanvas(reduceMotion: Bool) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { timeline in
            let elapsed = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                Self.drawSpringFestivalBackdrop(in: &context, size: size, time: elapsed)
            }
        }
    }

    // MARK: - Christmas Scene (Snowfall, Trees, Gifts, Garland & Bells)

    nonisolated private static func drawChristmasBackdrop(
        in context: inout GraphicsContext,
        size: CGSize,
        dark: Bool,
        time: TimeInterval
    ) {
        let snowDotColor = dark
            ? Color(red: 0.92, green: 0.97, blue: 1.0)
            : Color(red: 0.12, green: 0.52, blue: 0.36)
        let crystalColor = dark
            ? Color(red: 0.88, green: 0.96, blue: 1.0, opacity: 0.24)
            : Color(red: 0.08, green: 0.50, blue: 0.28, opacity: 0.16)
        let goldColor = dark
            ? Color(red: 0.99, green: 0.83, blue: 0.30)
            : Color(red: 0.82, green: 0.48, blue: 0.04)
        let pineColor = dark
            ? Color(red: 0.14, green: 0.68, blue: 0.45)
            : Color(red: 0.08, green: 0.48, blue: 0.25)
        let berryColor = dark
            ? Color(red: 0.96, green: 0.32, blue: 0.34)
            : Color(red: 0.84, green: 0.14, blue: 0.16)

        // 1. Subtle snowbank arc along the footer floor
        var snowbank = Path()
        let floorY = size.height - 48
        snowbank.move(to: CGPoint(x: 0, y: size.height))
        snowbank.addLine(to: CGPoint(x: 0, y: floorY + 12))
        snowbank.addCurve(
            to: CGPoint(x: size.width, y: floorY + 6),
            control1: CGPoint(x: size.width * 0.32, y: floorY - 4),
            control2: CGPoint(x: size.width * 0.68, y: floorY + 18)
        )
        snowbank.addLine(to: CGPoint(x: size.width, y: size.height))
        snowbank.closeSubpath()
        context.fill(snowbank, with: .color(snowDotColor.opacity(dark ? 0.07 : 0.06)))

        // 2. Scalloped pine-and-gold garland along the very top edge
        let scallops = 7
        let stepX = size.width / CGFloat(scallops)
        var garlandPath = Path()
        for idx in 0..<scallops {
            let startX = CGFloat(idx) * stepX
            let endX = startX + stepX
            let midX = (startX + endX) * 0.5
            garlandPath.move(to: CGPoint(x: startX, y: 1.5))
            garlandPath.addQuadCurve(
                to: CGPoint(x: endX, y: 1.5),
                control: CGPoint(x: midX, y: 10.5)
            )
        }
        context.stroke(garlandPath, with: .color(pineColor.opacity(dark ? 0.32 : 0.24)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))

        for idx in 0..<scallops {
            let midX = (CGFloat(idx) + 0.5) * stepX
            let dotRect = CGRect(x: midX - 2.0, y: 4.5, width: 4.0, height: 4.0)
            let dotColor = idx.isMultiple(of: 2) ? goldColor : berryColor
            context.fill(Path(ellipseIn: dotRect), with: .color(dotColor.opacity(dark ? 0.42 : 0.34)))
        }

        // 3. Pair of golden jingle bells tucked near upper-left corner
        drawChristmasBells(
            in: &context,
            center: CGPoint(x: 22, y: 58),
            scale: 0.72,
            gold: goldColor.opacity(dark ? 0.38 : 0.30),
            ribbon: berryColor.opacity(dark ? 0.42 : 0.32),
            holly: pineColor.opacity(dark ? 0.36 : 0.28)
        )

        // 4. Layered Christmas Trees & Wrapped Gift Boxes in bottom margins
        drawChristmasTree(
            in: &context,
            baseCenter: CGPoint(x: size.width - 38, y: size.height - 52),
            height: 62,
            pineColor: pineColor.opacity(dark ? 0.36 : 0.24),
            goldColor: goldColor.opacity(dark ? 0.48 : 0.38),
            berryColor: berryColor.opacity(dark ? 0.46 : 0.36)
        )
        drawGiftBox(
            in: &context,
            bottomLeft: CGPoint(x: size.width - 74, y: size.height - 52),
            size: CGSize(width: 17, height: 14),
            boxColor: berryColor.opacity(dark ? 0.34 : 0.24),
            ribbonColor: goldColor.opacity(dark ? 0.46 : 0.36)
        )
        drawGiftBox(
            in: &context,
            bottomLeft: CGPoint(x: size.width - 21, y: size.height - 52),
            size: CGSize(width: 13, height: 11),
            boxColor: goldColor.opacity(dark ? 0.30 : 0.22),
            ribbonColor: berryColor.opacity(dark ? 0.42 : 0.34)
        )

        drawChristmasTree(
            in: &context,
            baseCenter: CGPoint(x: 24, y: size.height - 53),
            height: 40,
            pineColor: pineColor.opacity(dark ? 0.26 : 0.18),
            goldColor: goldColor.opacity(dark ? 0.36 : 0.28),
            berryColor: berryColor.opacity(dark ? 0.34 : 0.26)
        )
        drawGiftBox(
            in: &context,
            bottomLeft: CGPoint(x: 38, y: size.height - 53),
            size: CGSize(width: 13, height: 10),
            boxColor: pineColor.opacity(dark ? 0.32 : 0.22),
            ribbonColor: goldColor.opacity(dark ? 0.40 : 0.30)
        )

        // 5. Crystalline snowflakes in outer margins
        drawSnowflake(in: &context, center: CGPoint(x: size.width - 28, y: 74), radius: 13, color: crystalColor, lineWidth: 1.1)
        drawSnowflake(in: &context, center: CGPoint(x: 20, y: 126), radius: 9.5, color: crystalColor, lineWidth: 0.95)
        drawSnowflake(in: &context, center: CGPoint(x: size.width - 18, y: 210), radius: 8.0, color: crystalColor, lineWidth: 0.9)
        drawSnowflake(in: &context, center: CGPoint(x: 18, y: size.height - 122), radius: 10.5, color: crystalColor, lineWidth: 1.0)
        drawSnowflake(in: &context, center: CGPoint(x: size.width - 82, y: 60), radius: 7.0, color: crystalColor, lineWidth: 0.85)

        // 6. Drifting falling snowfall (26 multi-depth flakes)
        let spanH = size.height + 24
        for i in 0..<26 {
            let fi = Double(i)
            let xRatio = (sin(fi * 12.9898 + 1.3) * 0.5 + 0.5)
            let speed = 13.0 + (fi.truncatingRemainder(dividingBy: 5.0)) * 3.8
            let phaseY = (fi * 37.0).truncatingRemainder(dividingBy: spanH)
            let sway = sin(time * 0.95 + fi * 1.4) * (3.5 + fi.truncatingRemainder(dividingBy: 3.0) * 1.5)
            let x = xRatio * size.width + sway
            let y = (phaseY + time * speed).truncatingRemainder(dividingBy: spanH) - 12
            let radius: CGFloat = i.isMultiple(of: 4) ? 2.4 : (i.isMultiple(of: 2) ? 1.7 : 1.15)
            let alpha = i.isMultiple(of: 3) ? (dark ? 0.34 : 0.22) : (dark ? 0.22 : 0.14)
            let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(snowDotColor.opacity(alpha)))
        }
    }

    // MARK: - Spring Festival Scene (Vibrant Red, Fireworks, Firecrackers & Gold Flecks)

    nonisolated private static func drawSpringFestivalBackdrop(
        in context: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval
    ) {
        let goldColor = Color(red: 1.0, green: 0.86, blue: 0.32)
        let peachGold = Color(red: 1.0, green: 0.68, blue: 0.38)
        let crimsonBody = Color(red: 0.88, green: 0.11, blue: 0.14)

        // 1. Blooming golden chrysanthemum fireworks (烟花) in sky margins
        let cycle1 = time == 0 ? 0.85 : ((time * 0.36).truncatingRemainder(dividingBy: 1.0))
        let cycle2 = time == 0 ? 0.92 : ((time * 0.36 + 0.45).truncatingRemainder(dividingBy: 1.0))
        let cycle3 = time == 0 ? 0.78 : ((time * 0.36 + 0.72).truncatingRemainder(dividingBy: 1.0))

        drawFirework(
            in: &context,
            center: CGPoint(x: size.width - 48, y: 80),
            maxRadius: 34,
            cycle: cycle1,
            primary: goldColor,
            secondary: peachGold
        )
        drawFirework(
            in: &context,
            center: CGPoint(x: 56, y: 74),
            maxRadius: 24,
            cycle: cycle2,
            primary: peachGold,
            secondary: goldColor
        )
        drawFirework(
            in: &context,
            center: CGPoint(x: size.width - 44, y: size.height - 82),
            maxRadius: 26,
            cycle: cycle3,
            primary: goldColor,
            secondary: peachGold
        )

        // 2. Hanging Chinese firecracker strings (鞭炮) along far outer margins
        drawFirecrackerString(
            in: &context,
            topCenter: CGPoint(x: 15, y: 54),
            count: 7,
            scale: 0.82,
            time: time,
            gold: goldColor,
            crimson: crimsonBody
        )
        drawFirecrackerString(
            in: &context,
            topCenter: CGPoint(x: size.width - 15, y: 156),
            count: 6,
            scale: 0.78,
            time: time + 0.6,
            gold: goldColor,
            crimson: crimsonBody
        )

        // 3. Minimalist auspicious cloud swirls & scattered gold-leaf flecks (祥云 + 撒金)
        drawAuspiciousCloud(
            in: &context,
            origin: CGPoint(x: 12, y: size.height - 74),
            scale: 0.88,
            color: goldColor.opacity(0.24)
        )

        let flecks: [(CGPoint, CGFloat)] = [
            (CGPoint(x: 38, y: 58), 2.5),
            (CGPoint(x: size.width - 32, y: 54), 2.6),
            (CGPoint(x: 20, y: 194), 2.1),
            (CGPoint(x: size.width - 20, y: 248), 2.3),
            (CGPoint(x: 24, y: size.height - 118), 2.5),
            (CGPoint(x: size.width - 78, y: size.height - 62), 2.1),
        ]
        for (center, radius) in flecks {
            drawDiamondFleck(in: &context, center: center, radius: radius, color: goldColor.opacity(0.32))
        }
    }

    // MARK: - Primitive Festive Shape Helpers

    nonisolated static func drawChristmasTree(
        in context: inout GraphicsContext,
        baseCenter: CGPoint,
        height: CGFloat,
        pineColor: Color,
        goldColor: Color,
        berryColor: Color
    ) {
        let trunkW = height * 0.11
        let trunkH = height * 0.14
        let trunkRect = CGRect(x: baseCenter.x - trunkW * 0.5, y: baseCenter.y - trunkH, width: trunkW, height: trunkH)
        context.fill(Path(roundedRect: trunkRect, cornerRadius: 1.5), with: .color(goldColor.opacity(0.55)))

        let treeTopY = baseCenter.y - height
        let bodyBottomY = baseCenter.y - trunkH + 1

        // 3 overlapping scalloped pine tiers
        let tiers: [(topRatio: CGFloat, bottomRatio: CGFloat, halfWidthRatio: CGFloat)] = [
            (0.04, 0.42, 0.20),
            (0.26, 0.70, 0.31),
            (0.50, 1.00, 0.41),
        ]
        for tier in tiers {
            let tY = treeTopY + (bodyBottomY - treeTopY) * tier.topRatio
            let bY = treeTopY + (bodyBottomY - treeTopY) * tier.bottomRatio
            let hw = height * tier.halfWidthRatio
            var path = Path()
            path.move(to: CGPoint(x: baseCenter.x, y: tY))
            path.addLine(to: CGPoint(x: baseCenter.x + hw, y: bY))
            path.addQuadCurve(
                to: CGPoint(x: baseCenter.x - hw, y: bY),
                control: CGPoint(x: baseCenter.x, y: bY + 3.0)
            )
            path.closeSubpath()
            context.fill(path, with: .color(pineColor))
            context.stroke(path, with: .color(goldColor.opacity(0.35)), lineWidth: 0.7)
        }

        // Top 5-point golden star
        drawFivePointStar(
            in: &context,
            center: CGPoint(x: baseCenter.x, y: treeTopY - 1),
            outerRadius: height * 0.11,
            color: goldColor
        )

        // Festive ornaments
        let ornaments: [(dx: CGFloat, yRatio: CGFloat, isGold: Bool)] = [
            (-0.08, 0.34, true),
            (0.10, 0.48, false),
            (-0.14, 0.64, false),
            (0.04, 0.68, true),
            (-0.18, 0.84, true),
            (0.16, 0.86, false),
        ]
        for item in ornaments {
            let cx = baseCenter.x + height * item.dx
            let cy = treeTopY + (bodyBottomY - treeTopY) * item.yRatio
            let r: CGFloat = height > 50 ? 2.2 : 1.7
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            context.fill(Path(ellipseIn: rect), with: .color(item.isGold ? goldColor : berryColor))
        }
    }

    nonisolated static func drawGiftBox(
        in context: inout GraphicsContext,
        bottomLeft: CGPoint,
        size: CGSize,
        boxColor: Color,
        ribbonColor: Color
    ) {
        let boxRect = CGRect(x: bottomLeft.x, y: bottomLeft.y - size.height, width: size.width, height: size.height)
        let boxPath = Path(roundedRect: boxRect, cornerRadius: 2.0)
        context.fill(boxPath, with: .color(boxColor))

        // Lid overhang
        let lidRect = CGRect(x: boxRect.minX - 1.0, y: boxRect.minY, width: size.width + 2.0, height: max(3.5, size.height * 0.28))
        context.fill(Path(roundedRect: lidRect, cornerRadius: 1.2), with: .color(boxColor.opacity(0.95)))
        context.stroke(boxPath, with: .color(ribbonColor.opacity(0.45)), lineWidth: 0.7)

        // Cross ribbons
        let ribbonW = max(2.2, size.width * 0.16)
        let vRibbon = CGRect(x: boxRect.midX - ribbonW * 0.5, y: boxRect.minY, width: ribbonW, height: size.height)
        let hRibbon = CGRect(x: boxRect.minX, y: boxRect.midY - ribbonW * 0.4, width: size.width, height: ribbonW * 0.8)
        context.fill(Path(vRibbon), with: .color(ribbonColor))
        context.fill(Path(hRibbon), with: .color(ribbonColor))

        // Ribbon bow loops on top
        let bowCenter = CGPoint(x: boxRect.midX, y: boxRect.minY)
        var bow = Path()
        bow.addEllipse(in: CGRect(x: bowCenter.x - 4.8, y: bowCenter.y - 3.6, width: 4.5, height: 3.4))
        bow.addEllipse(in: CGRect(x: bowCenter.x + 0.3, y: bowCenter.y - 3.6, width: 4.5, height: 3.4))
        context.stroke(bow, with: .color(ribbonColor), lineWidth: 1.0)
    }

    nonisolated static func drawChristmasBells(
        in context: inout GraphicsContext,
        center: CGPoint,
        scale: CGFloat,
        gold: Color,
        ribbon: Color,
        holly: Color
    ) {
        // Two tilted golden bells
        for side in [-1.0, 1.0] as [CGFloat] {
            var bellCtx = context
            let pivot = CGPoint(x: center.x + side * 4.5 * scale, y: center.y - 3 * scale)
            bellCtx.translateBy(x: pivot.x, y: pivot.y)
            bellCtx.rotate(by: .degrees(Double(side) * 18))

            var bell = Path()
            bell.move(to: CGPoint(x: -3.5 * scale, y: 0))
            bell.addCurve(
                to: CGPoint(x: -6.5 * scale, y: 11 * scale),
                control1: CGPoint(x: -4.2 * scale, y: 5 * scale),
                control2: CGPoint(x: -5.2 * scale, y: 8.5 * scale)
            )
            bell.addQuadCurve(
                to: CGPoint(x: 6.5 * scale, y: 11 * scale),
                control: CGPoint(x: 0, y: 12.6 * scale)
            )
            bell.addCurve(
                to: CGPoint(x: 3.5 * scale, y: 0),
                control1: CGPoint(x: 5.2 * scale, y: 8.5 * scale),
                control2: CGPoint(x: 4.2 * scale, y: 5 * scale)
            )
            bell.closeSubpath()
            bellCtx.fill(bell, with: .color(gold.opacity(0.65)))
            bellCtx.stroke(bell, with: .color(gold), lineWidth: 1.0 * scale)

            // Clapper bead
            let clapperRect = CGRect(x: -1.8 * scale, y: 10.6 * scale, width: 3.6 * scale, height: 3.6 * scale)
            bellCtx.fill(Path(ellipseIn: clapperRect), with: .color(gold))
        }

        // Holly leaves behind bow
        var leaves = Path()
        leaves.addEllipse(in: CGRect(x: center.x - 10 * scale, y: center.y - 6.5 * scale, width: 8 * scale, height: 4.2 * scale))
        leaves.addEllipse(in: CGRect(x: center.x + 2 * scale, y: center.y - 6.5 * scale, width: 8 * scale, height: 4.2 * scale))
        context.fill(leaves, with: .color(holly))

        // Crimson bow & holly berries at crown
        var bow = Path()
        bow.addEllipse(in: CGRect(x: center.x - 7 * scale, y: center.y - 7.5 * scale, width: 6.2 * scale, height: 4.4 * scale))
        bow.addEllipse(in: CGRect(x: center.x + 0.8 * scale, y: center.y - 7.5 * scale, width: 6.2 * scale, height: 4.4 * scale))
        context.fill(bow, with: .color(ribbon.opacity(0.85)))
        let knot = CGRect(x: center.x - 2.0 * scale, y: center.y - 6.5 * scale, width: 4.0 * scale, height: 4.0 * scale)
        context.fill(Path(ellipseIn: knot), with: .color(ribbon))
    }

    nonisolated static func drawFirework(
        in context: inout GraphicsContext,
        center: CGPoint,
        maxRadius: CGFloat,
        cycle: Double,
        primary: Color,
        secondary: Color
    ) {
        let bloom = min(1.0, cycle / 0.65)
        let ease = 1.0 - pow(1.0 - bloom, 3.0)
        let fade = cycle > 0.72 ? max(0.22, 1.0 - (cycle - 0.72) / 0.28 * 0.78) : 1.0
        let r = maxRadius * CGFloat(0.42 + 0.58 * ease)
        let rays = 14

        for idx in 0..<rays {
            let angle = CGFloat(idx) * (2.0 * .pi / CGFloat(rays))
            let cosA = cos(angle)
            let sinA = sin(angle)
            let innerR = r * 0.24
            let outerR = idx.isMultiple(of: 2) ? r : r * 0.76
            let start = CGPoint(x: center.x + innerR * cosA, y: center.y + innerR * sinA)
            let end = CGPoint(x: center.x + outerR * cosA, y: center.y + outerR * sinA)

            var ray = Path()
            ray.move(to: start)
            ray.addLine(to: end)
            let color = (idx.isMultiple(of: 2) ? primary : secondary).opacity(0.38 * fade)
            context.stroke(ray, with: .color(color), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))

            // Glowing burst tip
            let tipR: CGFloat = idx.isMultiple(of: 2) ? 1.8 : 1.35
            let tipRect = CGRect(x: end.x - tipR, y: end.y - tipR, width: tipR * 2, height: tipR * 2)
            context.fill(Path(ellipseIn: tipRect), with: .color(primary.opacity(0.56 * fade)))
        }

        // Inner core sparkle
        let coreR: CGFloat = 2.4
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
            with: .color(primary.opacity(0.45 * fade))
        )
    }

    nonisolated static func drawFirecrackerString(
        in context: inout GraphicsContext,
        topCenter: CGPoint,
        count: Int,
        scale: CGFloat,
        time: TimeInterval,
        gold: Color,
        crimson: Color
    ) {
        // Braided golden cord & Chinese knot header
        let knotSize = 6.5 * scale
        let knotRect = CGRect(
            x: topCenter.x - knotSize * 0.5,
            y: topCenter.y,
            width: knotSize,
            height: knotSize
        )
        var diamond = Path()
        diamond.move(to: CGPoint(x: knotRect.midX, y: knotRect.minY))
        diamond.addLine(to: CGPoint(x: knotRect.maxX, y: knotRect.midY))
        diamond.addLine(to: CGPoint(x: knotRect.midX, y: knotRect.maxY))
        diamond.addLine(to: CGPoint(x: knotRect.minX, y: knotRect.midY))
        diamond.closeSubpath()
        context.fill(diamond, with: .color(crimson.opacity(0.75)))
        context.stroke(diamond, with: .color(gold.opacity(0.65)), lineWidth: 0.9 * scale)

        let cordStartY = knotRect.maxY
        let stepY = 7.4 * scale
        let cordEndY = cordStartY + CGFloat(count) * stepY + 6 * scale

        var fuse = Path()
        fuse.move(to: CGPoint(x: topCenter.x, y: cordStartY))
        fuse.addLine(to: CGPoint(x: topCenter.x, y: cordEndY))
        context.stroke(fuse, with: .color(gold.opacity(0.55)), style: StrokeStyle(lineWidth: 1.1 * scale, lineCap: .round))

        // Staggered diagonal firecrackers along the braided fuse
        for idx in 0..<count {
            let side: CGFloat = idx.isMultiple(of: 2) ? -1.0 : 1.0
            let cy = cordStartY + 5 * scale + CGFloat(idx) * stepY
            let cx = topCenter.x + side * 4.5 * scale

            var tubeCtx = context
            tubeCtx.translateBy(x: cx, y: cy)
            tubeCtx.rotate(by: .degrees(Double(side) * 32))

            let w = 8.2 * scale
            let h = 3.4 * scale
            let tubeRect = CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
            let tubePath = Path(roundedRect: tubeRect, cornerRadius: 1.0 * scale)
            tubeCtx.fill(tubePath, with: .color(crimson.opacity(0.78)))
            tubeCtx.stroke(tubePath, with: .color(gold.opacity(0.58)), lineWidth: 0.65 * scale)

            // Gold tip cap
            let capRect = CGRect(x: w * 0.5 - 1.6 * scale, y: -h * 0.5, width: 1.6 * scale, height: h)
            tubeCtx.fill(Path(capRect), with: .color(gold.opacity(0.72)))
        }

        // Twinkling spark at the bottom fuse tip
        let sparkScale = 0.75 + 0.35 * abs(sin(time * 5.2))
        drawFourPointStar(
            in: &context,
            center: CGPoint(x: topCenter.x, y: cordEndY + 1.5 * scale),
            radius: 3.8 * scale * CGFloat(sparkScale),
            color: gold.opacity(0.78)
        )
    }

    nonisolated static func drawSnowflake(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        color: Color,
        lineWidth: CGFloat
    ) {
        var path = Path()
        for arm in 0..<6 {
            let angle = CGFloat(arm) * (.pi / 3.0)
            let cosA = cos(angle)
            let sinA = sin(angle)
            let tip = CGPoint(x: center.x + radius * cosA, y: center.y + radius * sinA)
            path.move(to: center)
            path.addLine(to: tip)

            let branchBaseDist = radius * 0.56
            let branchLength = radius * 0.30
            let bx = center.x + branchBaseDist * cosA
            let by = center.y + branchBaseDist * sinA
            let base = CGPoint(x: bx, y: by)

            for offset in [-0.55, 0.55] as [CGFloat] {
                let branchAngle = angle + offset
                path.move(to: base)
                path.addLine(to: CGPoint(
                    x: bx + branchLength * cos(branchAngle),
                    y: by + branchLength * sin(branchAngle)
                ))
            }
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
    }

    nonisolated static func drawFourPointStar(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        color: Color
    ) {
        var star = Path()
        star.move(to: CGPoint(x: center.x, y: center.y - radius))
        star.addQuadCurve(to: CGPoint(x: center.x + radius, y: center.y), control: center)
        star.addQuadCurve(to: CGPoint(x: center.x, y: center.y + radius), control: center)
        star.addQuadCurve(to: CGPoint(x: center.x - radius, y: center.y), control: center)
        star.addQuadCurve(to: CGPoint(x: center.x, y: center.y - radius), control: center)
        star.closeSubpath()
        context.fill(star, with: .color(color))
    }

    nonisolated static func drawFivePointStar(
        in context: inout GraphicsContext,
        center: CGPoint,
        outerRadius: CGFloat,
        color: Color
    ) {
        let innerRadius = outerRadius * 0.42
        var path = Path()
        for idx in 0..<10 {
            let angle = CGFloat(idx) * (.pi / 5.0) - (.pi / 2.0)
            let radius = idx.isMultiple(of: 2) ? outerRadius : innerRadius
            let pt = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            if idx == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    nonisolated static func drawAuspiciousCloud(
        in context: inout GraphicsContext,
        origin: CGPoint,
        scale: CGFloat,
        color: Color
    ) {
        var path = Path()
        let x = origin.x
        let y = origin.y
        path.move(to: CGPoint(x: x, y: y + 10 * scale))
        path.addCurve(
            to: CGPoint(x: x + 18 * scale, y: y + 4 * scale),
            control1: CGPoint(x: x + 4 * scale, y: y - 2 * scale),
            control2: CGPoint(x: x + 14 * scale, y: y - 1 * scale)
        )
        path.addCurve(
            to: CGPoint(x: x + 34 * scale, y: y + 6 * scale),
            control1: CGPoint(x: x + 22 * scale, y: y - 3 * scale),
            control2: CGPoint(x: x + 31 * scale, y: y)
        )
        path.addCurve(
            to: CGPoint(x: x + 46 * scale, y: y + 11 * scale),
            control1: CGPoint(x: x + 39 * scale, y: y + 4 * scale),
            control2: CGPoint(x: x + 44 * scale, y: y + 7 * scale)
        )
        path.move(to: CGPoint(x: x + 14 * scale, y: y + 11 * scale))
        path.addCurve(
            to: CGPoint(x: x + 26 * scale, y: y + 11 * scale),
            control1: CGPoint(x: x + 16 * scale, y: y + 6 * scale),
            control2: CGPoint(x: x + 24 * scale, y: y + 6 * scale)
        )
        path.addCurve(
            to: CGPoint(x: x + 20 * scale, y: y + 13.5 * scale),
            control1: CGPoint(x: x + 27 * scale, y: y + 14.5 * scale),
            control2: CGPoint(x: x + 22 * scale, y: y + 15.5 * scale)
        )
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.15 * scale, lineCap: .round))
    }

    nonisolated private static func drawDiamondFleck(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        color: Color
    ) {
        var diamond = Path()
        diamond.move(to: CGPoint(x: center.x, y: center.y - radius))
        diamond.addLine(to: CGPoint(x: center.x + radius * 0.72, y: center.y))
        diamond.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        diamond.addLine(to: CGPoint(x: center.x - radius * 0.72, y: center.y))
        diamond.closeSubpath()
        context.fill(diamond, with: .color(color))
    }
}

// MARK: - Hero Card Overlay

struct HeroSkinOverlay: View {
    let skin: AppSkin
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        Group {
            switch skin {
            case .standard:
                EmptyView()
            case .christmas:
                Canvas { context, size in
                    Self.drawChristmasHeroOverlay(in: &context, size: size, dark: dark)
                }
            case .springFestival:
                Canvas { context, size in
                    Self.drawSpringFestivalHeroOverlay(in: &context, size: size)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .allowsHitTesting(false)
    }

    nonisolated private static func drawChristmasHeroOverlay(in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let frostColor = dark
            ? Color(red: 0.88, green: 0.97, blue: 1.0, opacity: 0.22)
            : Color(red: 0.08, green: 0.50, blue: 0.24, opacity: 0.16)
        let goldColor = dark
            ? Color(red: 0.99, green: 0.83, blue: 0.30, opacity: 0.38)
            : Color(red: 0.80, green: 0.45, blue: 0.03, opacity: 0.28)
        let ribbonColor = dark
            ? Color(red: 0.96, green: 0.34, blue: 0.36, opacity: 0.40)
            : Color(red: 0.84, green: 0.14, blue: 0.16, opacity: 0.28)
        let hollyColor = dark
            ? Color(red: 0.20, green: 0.83, blue: 0.60, opacity: 0.34)
            : Color(red: 0.08, green: 0.48, blue: 0.25, opacity: 0.24)

        // Subtle snow-cap shimmer along top edge
        var sheen = Path()
        sheen.move(to: CGPoint(x: 16, y: 1.2))
        sheen.addLine(to: CGPoint(x: size.width - 16, y: 1.2))
        context.stroke(sheen, with: .color(goldColor.opacity(0.7)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))

        // Twin golden Christmas bells in open middle-right area of Hero card
        PanelSkinBackdrop.drawChristmasBells(
            in: &context,
            center: CGPoint(x: size.width - 34, y: 50),
            scale: 1.0,
            gold: goldColor,
            ribbon: ribbonColor,
            holly: hollyColor
        )

        PanelSkinBackdrop.drawSnowflake(
            in: &context,
            center: CGPoint(x: size.width - 62, y: 56),
            radius: 7.5,
            color: frostColor,
            lineWidth: 0.9
        )
    }

    nonisolated private static func drawSpringFestivalHeroOverlay(in context: inout GraphicsContext, size: CGSize) {
        let filigreeColor = Color(red: 0.99, green: 0.86, blue: 0.34, opacity: 0.44)
        let fireworkGold = Color(red: 1.0, green: 0.86, blue: 0.32)
        let fireworkPeach = Color(red: 1.0, green: 0.68, blue: 0.38)

        let inset: CGFloat = 7
        let arm: CGFloat = 10
        let tick: CGFloat = 4
        var brackets = Path()

        // Top-left L-bracket + inner tick
        brackets.move(to: CGPoint(x: inset, y: inset + arm))
        brackets.addLine(to: CGPoint(x: inset, y: inset))
        brackets.addLine(to: CGPoint(x: inset + arm, y: inset))
        brackets.move(to: CGPoint(x: inset + 3, y: inset + 3 + tick))
        brackets.addLine(to: CGPoint(x: inset + 3, y: inset + 3))
        brackets.addLine(to: CGPoint(x: inset + 3 + tick, y: inset + 3))

        // Top-right L-bracket + inner tick
        brackets.move(to: CGPoint(x: size.width - inset - arm, y: inset))
        brackets.addLine(to: CGPoint(x: size.width - inset, y: inset))
        brackets.addLine(to: CGPoint(x: size.width - inset, y: inset + arm))
        brackets.move(to: CGPoint(x: size.width - inset - 3 - tick, y: inset + 3))
        brackets.addLine(to: CGPoint(x: size.width - inset - 3, y: inset + 3))
        brackets.addLine(to: CGPoint(x: size.width - inset - 3, y: inset + 3 + tick))

        // Bottom-left L-bracket + inner tick
        brackets.move(to: CGPoint(x: inset, y: size.height - inset - arm))
        brackets.addLine(to: CGPoint(x: inset, y: size.height - inset))
        brackets.addLine(to: CGPoint(x: inset + arm, y: size.height - inset))
        brackets.move(to: CGPoint(x: inset + 3, y: size.height - inset - 3 - tick))
        brackets.addLine(to: CGPoint(x: inset + 3, y: size.height - inset - 3))
        brackets.addLine(to: CGPoint(x: inset + 3 + tick, y: size.height - inset - 3))

        // Bottom-right L-bracket + inner tick
        brackets.move(to: CGPoint(x: size.width - inset - arm, y: size.height - inset))
        brackets.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset))
        brackets.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset - arm))
        brackets.move(to: CGPoint(x: size.width - inset - 3 - tick, y: size.height - inset - 3))
        brackets.addLine(to: CGPoint(x: size.width - inset - 3, y: size.height - inset - 3))
        brackets.addLine(to: CGPoint(x: size.width - inset - 3, y: size.height - inset - 3 - tick))

        context.stroke(brackets, with: .color(filigreeColor), style: StrokeStyle(lineWidth: 1.0, lineCap: .square))

        // Radiant golden firework starburst in open middle-right area of Hero card
        PanelSkinBackdrop.drawFirework(
            in: &context,
            center: CGPoint(x: size.width - 36, y: 50),
            maxRadius: 20,
            cycle: 0.9,
            primary: fireworkGold,
            secondary: fireworkPeach
        )
    }
}

// MARK: - Header Quick-Switch Menu

struct HeaderSkinMenu: View {
    let selectedSkin: AppSkin
    let onSelect: (AppSkin) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        let palette = SkinPalette(skin: selectedSkin, colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        Menu {
            Picker("界面皮肤", selection: Binding(
                get: { selectedSkin },
                set: { onSelect($0) }
            )) {
                ForEach(AppSkin.allCases) { item in
                    Label(item.displayName, systemImage: item.symbolName)
                        .tag(item)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selectedSkin.symbolName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(selectedSkin == .standard ? AnyShapeStyle(.secondary) : AnyShapeStyle(palette.swatchAccent))
                Text(selectedSkin.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7.5)
            .frame(height: 24)
            .background {
                shape.fill(palette.buttonSecondaryFill(hovered: hovered))
            }
            .overlay {
                shape.strokeBorder(palette.buttonSecondaryBorder, lineWidth: 0.75)
            }
            .contentShape(shape)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovered = $0 }
        .help("切换界面皮肤（当前：\(selectedSkin.displayName)）")
        .accessibilityLabel("切换皮肤，当前：\(selectedSkin.displayName)")
    }
}

// MARK: - Settings Compact Visual Skin Picker Card

struct SkinPickerCard: View {
    let selectedSkin: AppSkin
    let onSelect: (AppSkin) -> Void
    var embedded: Bool = false

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("主题皮肤")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)

                Spacer()

                Text(selectedSkin.subtitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 7) {
                ForEach(AppSkin.allCases) { item in
                    SkinSwatchOption(
                        skin: item,
                        isSelected: item == selectedSkin,
                        onSelect: { onSelect(item) }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if embedded {
            content
        } else {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .bentoCard(cornerRadius: 15)
        }
    }
}

private struct SkinSwatchOption: View {
    let skin: AppSkin
    let isSelected: Bool
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        let dark = colorScheme == .dark
        let palette = SkinPalette(skin: skin, colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let usesLightInk = skin == .springFestival || dark
        let primaryInk: Color = usesLightInk ? .white : .primary
        let iconInk: Color = switch skin {
        case .standard:
            palette.swatchAccent
        case .christmas:
            dark ? Color(hex: 0x34D399) : Color(hex: 0x15803D)
        case .springFestival:
            Color(hex: 0xFDE047)
        }
        let borderColor: Color = if isSelected {
            skin == .springFestival ? Color(hex: 0xFDE047) : palette.swatchAccent
        } else {
            skin == .springFestival
                ? Color(hex: 0xFDE047, opacity: hovered ? 0.55 : 0.30)
                : Color.primary.opacity(hovered ? (dark ? 0.24 : 0.16) : (dark ? 0.12 : 0.09))
        }

        Button(action: onSelect) {
            ZStack(alignment: .topTrailing) {
                shape
                    .fill(
                        LinearGradient(
                            colors: palette.swatchGradient,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        miniMotif(palette: palette, dark: dark)
                            .clipShape(shape)
                    }
                    .overlay {
                        HStack(spacing: 4) {
                            Image(systemName: skin.symbolName)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(iconInk)

                            Text(skin.displayName)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(primaryInk)
                                .lineLimit(1)

                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(iconInk)
                            }
                        }
                        .padding(.horizontal, 6)
                    }

                if let badge = skin.badgeText {
                    Text(badge)
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(skin == .springFestival ? Color(hex: 0xFEF08A) : palette.festiveTagForeground)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background {
                            Capsule()
                                .fill(skin == .springFestival ? Color(hex: 0xFDE047, opacity: 0.24) : palette.festiveTagFill)
                        }
                        .padding(3.5)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: isSelected ? 1.5 : 0.75)
            }
            .shadow(color: isSelected ? borderColor.opacity(dark ? 0.28 : 0.18) : .clear, radius: 4, x: 0, y: 1.5)
            .opacity(hovered && !isSelected ? 0.94 : 1.0)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(skin.displayName)，\(skin.subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func miniMotif(palette: SkinPalette, dark: Bool) -> some View {
        switch skin {
        case .standard:
            Canvas { context, size in
                let c1 = CGRect(x: size.width - 24, y: -6, width: 26, height: 26)
                let c2 = CGRect(x: -6, y: 14, width: 20, height: 20)
                context.fill(Path(ellipseIn: c1), with: .color(palette.swatchAccent.opacity(dark ? 0.18 : 0.12)))
                context.fill(Path(ellipseIn: c2), with: .color(palette.brandSecondary.opacity(dark ? 0.14 : 0.10)))
            }
        case .christmas:
            Canvas { context, size in
                let snowColor = dark
                    ? Color(red: 0.90, green: 0.97, blue: 1.0, opacity: 0.34)
                    : Color(red: 0.08, green: 0.50, blue: 0.28, opacity: 0.22)
                let pine = dark
                    ? Color(red: 0.20, green: 0.83, blue: 0.60, opacity: 0.28)
                    : Color(red: 0.08, green: 0.48, blue: 0.25, opacity: 0.20)
                let gold = dark
                    ? Color(red: 0.99, green: 0.83, blue: 0.30, opacity: 0.45)
                    : Color(red: 0.80, green: 0.45, blue: 0.03, opacity: 0.32)
                let berry = Color(red: 0.90, green: 0.20, blue: 0.22, opacity: 0.35)

                PanelSkinBackdrop.drawChristmasTree(
                    in: &context,
                    baseCenter: CGPoint(x: 16, y: size.height - 2),
                    height: 22,
                    pineColor: pine,
                    goldColor: gold,
                    berryColor: berry
                )
                for pt in [CGPoint(x: 34, y: 9), CGPoint(x: size.width - 14, y: 26), CGPoint(x: size.width * 0.62, y: 7)] {
                    context.fill(Path(ellipseIn: CGRect(x: pt.x - 1.2, y: pt.y - 1.2, width: 2.4, height: 2.4)), with: .color(snowColor))
                }
            }
        case .springFestival:
            Canvas { context, size in
                let gold = Color(red: 1.0, green: 0.86, blue: 0.32)
                let peach = Color(red: 1.0, green: 0.68, blue: 0.38)
                PanelSkinBackdrop.drawFirework(
                    in: &context,
                    center: CGPoint(x: 16, y: 18),
                    maxRadius: 12,
                    cycle: 0.9,
                    primary: gold,
                    secondary: peach
                )
                PanelSkinBackdrop.drawFourPointStar(
                    in: &context,
                    center: CGPoint(x: size.width - 14, y: 26),
                    radius: 2.4,
                    color: gold.opacity(0.65)
                )
            }
        }
    }
}
