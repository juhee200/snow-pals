import AppKit
import CoreGraphics

/// 눈 위를 돌아다니는 오리지널 캐릭터 종류.
enum PalKind: Int, CaseIterable {
    case penguin, fox, snowman
}

enum PalPose: Int, CaseIterable {
    case stand, walkA, walkB
}

/// 캐릭터·눈송이·앱 아이콘 그림을 코드로 그린다. 외부 이미지 파일을 쓰지 않는다.
/// 좌표는 좌하단 원점, y 위 방향이다. 캐릭터는 오른쪽을 보는 모습으로 그린다.
enum Sprites {
    static let canvas = CGSize(width: 48, height: 44)
    private static let outline = CGColor(red: 0.25, green: 0.20, blue: 0.22, alpha: 1)

    static func makeContext(width: Int, height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    static func palImage(_ kind: PalKind, _ pose: PalPose, scale: CGFloat) -> CGImage {
        let ctx = makeContext(width: Int(canvas.width * scale), height: Int(canvas.height * scale))
        ctx.scaleBy(x: scale, y: scale)
        drawPal(kind, pose, in: ctx)
        return ctx.makeImage()!
    }

    static func flakeImage() -> CGImage {
        let size = 24
        let ctx = makeContext(width: size, height: size)
        let rect = CGRect(x: 2, y: 2, width: size - 4, height: size - 4)
        // 밝은 창 위에서도 보이도록 옅은 하늘색 테두리를 둔다.
        ctx.setFillColor(CGColor(red: 0.62, green: 0.76, blue: 0.95, alpha: 0.55))
        ctx.fillEllipse(in: rect)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: rect.insetBy(dx: 2.5, dy: 2.5))
        return ctx.makeImage()!
    }

    // MARK: - 그리기 도구

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }

    private static func ellipse(_ ctx: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat,
                                fill: CGColor, stroke: CGColor? = outline, angle: CGFloat = 0) {
        ctx.saveGState()
        ctx.translateBy(x: cx, y: cy)
        ctx.rotate(by: angle)
        let rect = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)
        ctx.setFillColor(fill)
        ctx.fillEllipse(in: rect)
        if let stroke {
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: rect)
        }
        ctx.restoreGState()
    }

    private static func polygon(_ ctx: CGContext, _ points: [CGPoint], fill: CGColor, stroke: CGColor? = outline) {
        ctx.beginPath()
        ctx.addLines(between: points)
        ctx.closePath()
        ctx.setFillColor(fill)
        ctx.setLineJoin(.round)
        if let stroke {
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.4)
            ctx.drawPath(using: .fillStroke)
        } else {
            ctx.fillPath()
        }
    }

    private static func eyes(_ ctx: CGContext, _ y: CGFloat, left: CGFloat = 21, right: CGFloat = 30) {
        for x in [left, right] {
            ellipse(ctx, x, y, 1.7, 2.0, fill: outline, stroke: nil)
            ellipse(ctx, x + 0.5, y + 0.7, 0.6, 0.6, fill: rgb(1, 1, 1), stroke: nil)
        }
        ellipse(ctx, left - 3, y - 3.5, 2.2, 1.3, fill: rgb(1.0, 0.62, 0.66, 0.75), stroke: nil)
        ellipse(ctx, right + 3, y - 3.5, 2.2, 1.3, fill: rgb(1.0, 0.62, 0.66, 0.75), stroke: nil)
    }

    // MARK: - 캐릭터

    static func drawPal(_ kind: PalKind, _ pose: PalPose, in ctx: CGContext) {
        // 걷는 자세에서는 한쪽 발을 들고 몸을 조금 띄운다.
        var leftLift: CGFloat = 0, rightLift: CGFloat = 0, bob: CGFloat = 0
        switch pose {
        case .stand: break
        case .walkA: leftLift = 2.5; bob = 1
        case .walkB: rightLift = 2.5; bob = 1
        }
        switch kind {
        case .penguin: drawPenguin(ctx, leftLift, rightLift, bob)
        case .fox: drawFox(ctx, leftLift, rightLift, bob)
        case .snowman: drawSnowman(ctx, leftLift, rightLift, bob)
        }
    }

    private static func drawPenguin(_ ctx: CGContext, _ ll: CGFloat, _ rl: CGFloat, _ bob: CGFloat) {
        let navy = rgb(0.20, 0.27, 0.42)
        let orange = rgb(1.0, 0.66, 0.20)
        ellipse(ctx, 19, 2.6 + ll, 4.2, 2.3, fill: orange)
        ellipse(ctx, 29, 2.6 + rl, 4.2, 2.3, fill: orange)
        let armAngle: CGFloat = 0.25
        let armY: CGFloat = 15 + bob
        ellipse(ctx, 10.5, armY, 3, 7, fill: navy, angle: -armAngle)
        ellipse(ctx, 37.5, armY, 3, 7, fill: navy, angle: armAngle)
        ellipse(ctx, 24, 17 + bob, 13, 15, fill: navy)
        ellipse(ctx, 25, 14.5 + bob, 9.5, 11.5, fill: rgb(1, 1, 1), stroke: nil)
        eyes(ctx, 21 + bob)
        polygon(ctx, [CGPoint(x: 23.5, y: 18.5 + bob), CGPoint(x: 28.5, y: 18.5 + bob), CGPoint(x: 26, y: 15.5 + bob)],
                fill: orange)
    }

    private static func drawFox(_ ctx: CGContext, _ ll: CGFloat, _ rl: CGFloat, _ bob: CGFloat) {
        let fur = rgb(0.96, 0.58, 0.24)
        let cream = rgb(1.0, 0.96, 0.90)
        let dark = rgb(0.36, 0.24, 0.20)
        // 꼬리
        ellipse(ctx, 8.5, 9 + bob, 7.5, 4.5, fill: fur, angle: 0.5)
        ellipse(ctx, 4.5, 11.5 + bob, 3.2, 2.6, fill: cream, stroke: nil, angle: 0.5)
        ellipse(ctx, 19, 2.4 + ll, 3.8, 2.2, fill: dark)
        ellipse(ctx, 29, 2.4 + rl, 3.8, 2.2, fill: dark)
        // 귀
        polygon(ctx, [CGPoint(x: 13.5, y: 22 + bob), CGPoint(x: 14, y: 35 + bob), CGPoint(x: 22.5, y: 28 + bob)], fill: fur)
        polygon(ctx, [CGPoint(x: 34.5, y: 22 + bob), CGPoint(x: 35, y: 35 + bob), CGPoint(x: 26.5, y: 28 + bob)], fill: fur)
        polygon(ctx, [CGPoint(x: 15.5, y: 26 + bob), CGPoint(x: 15.5, y: 31.5 + bob), CGPoint(x: 19.5, y: 28 + bob)],
                fill: dark, stroke: nil)
        polygon(ctx, [CGPoint(x: 32.5, y: 26 + bob), CGPoint(x: 33.5, y: 31.5 + bob), CGPoint(x: 29.5, y: 28 + bob)],
                fill: dark, stroke: nil)
        ellipse(ctx, 24, 15 + bob, 13, 13, fill: fur)
        ellipse(ctx, 26, 11.5 + bob, 8, 5.5, fill: cream, stroke: nil)
        eyes(ctx, 19 + bob)
        ellipse(ctx, 26.5, 14.5 + bob, 1.8, 1.3, fill: outline, stroke: nil)
    }

    private static func drawSnowman(_ ctx: CGContext, _ ll: CGFloat, _ rl: CGFloat, _ bob: CGFloat) {
        let rim = rgb(0.52, 0.66, 0.86)
        let boot = rgb(0.40, 0.30, 0.28)
        let hat = rgb(0.90, 0.30, 0.34)
        let scarf = rgb(0.30, 0.66, 0.52)
        ellipse(ctx, 19, 2.4 + ll, 3.8, 2.2, fill: boot)
        ellipse(ctx, 29, 2.4 + rl, 3.8, 2.2, fill: boot)
        // 나뭇가지 팔
        ctx.setStrokeColor(boot)
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        let tipY: CGFloat = 13 + bob
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 12, y: 14 + bob)); ctx.addLine(to: CGPoint(x: 5, y: tipY))
        ctx.move(to: CGPoint(x: 36, y: 14 + bob)); ctx.addLine(to: CGPoint(x: 43, y: tipY))
        ctx.strokePath()
        ellipse(ctx, 24, 15 + bob, 13, 13.5, fill: rgb(1, 1, 1), stroke: rim)
        // 목도리
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: 11, y: 1.5 + bob, width: 26, height: 27))
        ctx.clip()
        ctx.setFillColor(scarf)
        ctx.fill(CGRect(x: 8, y: 7.5 + bob, width: 32, height: 4))
        ctx.restoreGState()
        polygon(ctx, [CGPoint(x: 13, y: 8 + bob), CGPoint(x: 17, y: 8 + bob), CGPoint(x: 16, y: 2.5 + bob),
                      CGPoint(x: 12.5, y: 3 + bob)], fill: scarf, stroke: nil)
        eyes(ctx, 19 + bob)
        polygon(ctx, [CGPoint(x: 25, y: 16.5 + bob), CGPoint(x: 25, y: 13.5 + bob), CGPoint(x: 31.5, y: 14.5 + bob)],
                fill: rgb(1.0, 0.60, 0.20), stroke: nil)
        // 털모자
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 25 + bob, width: 48, height: 30))
        ellipse(ctx, 24, 25 + bob, 10.5, 9, fill: hat)
        ctx.restoreGState()
        ctx.setFillColor(rgb(1, 1, 1))
        ctx.setStrokeColor(outline)
        ctx.setLineWidth(1.2)
        let band = CGPath(roundedRect: CGRect(x: 12.5, y: 23.5 + bob, width: 23, height: 4),
                          cornerWidth: 2, cornerHeight: 2, transform: nil)
        ctx.addPath(band); ctx.drawPath(using: .fillStroke)
        ellipse(ctx, 24, 35.5 + bob, 2.8, 2.8, fill: rgb(1, 1, 1))
    }

    // MARK: - 앱 아이콘

    static func iconImage(size: Int, character: CGImage? = nil) -> CGImage {
        let ctx = makeContext(width: size, height: size)
        let s = CGFloat(size) / 100
        ctx.scaleBy(x: s, y: s)
        let tile = CGPath(roundedRect: CGRect(x: 6, y: 6, width: 88, height: 88),
                          cornerWidth: 20, cornerHeight: 20, transform: nil)
        ctx.addPath(tile)
        ctx.clip()
        let gradient = CGGradient(colorsSpace: nil, colors: [rgb(0.36, 0.56, 0.90), rgb(0.12, 0.20, 0.42)] as CFArray,
                                  locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 6), end: CGPoint(x: 0, y: 94), options: [])
        let flakes: [(CGFloat, CGFloat, CGFloat)] = [(20, 80, 2.2), (38, 70, 1.5), (62, 84, 2.0), (80, 66, 1.6),
                                                    (72, 50, 1.3), (16, 54, 1.4), (50, 62, 1.1), (86, 82, 1.2)]
        for (x, y, r) in flakes {
            ellipse(ctx, x, y, r, r, fill: rgb(1, 1, 1, 0.9), stroke: nil)
        }
        ellipse(ctx, 30, 8, 44, 20, fill: rgb(1, 1, 1), stroke: nil)
        ellipse(ctx, 76, 6, 36, 18, fill: rgb(0.92, 0.96, 1), stroke: nil)
        if let character {
            let aspect = CGFloat(character.width) / CGFloat(max(1, character.height))
            let height: CGFloat = 56
            let width = height * aspect
            ctx.interpolationQuality = .high
            ctx.draw(character, in: CGRect(x: 50 - width / 2, y: 20, width: width, height: height))
        } else {
            ctx.translateBy(x: 21, y: 22)
            ctx.scaleBy(x: 1.2, y: 1.2)
            drawPal(.snowman, .stand, in: ctx)
        }
        return ctx.makeImage()!
    }

    static func writePNG(_ image: CGImage, to url: URL) {
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
