// アプリアイコンの元画像（1024×1024 の PNG）を描いて書き出す。
// 使い方: swift gui/icon/make-icon.swift <出力先.png>
//
// 図案: 奥行きのある青のガラス面に、中心から広がる 3 本の弧（走査して掃き出す動き）と、
// きれいになったことを表す輝きを置く。具体的な物（ほうきやゴミ箱）は描かない。

import AppKit
import SwiftUI

let size: CGFloat = 1024
// macOS のアイコンの決まり: 1024 の枠の中に 824 の角丸四角を置き、周りは影のために空ける
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let cornerRadius: CGFloat = 185

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write("使い方: make-icon.swift <出力先.png>\n".data(using: .utf8)!)
    exit(2)
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8,
                        bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// 角が滑らかにつながる角丸四角（Apple のアイコンと同じ種類の曲線）
let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: plate).cgPath

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
}

// 1. 影つきの土台
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.32))
context.addPath(shape)
context.setFillColor(color(20, 40, 120))
context.fillPath()
context.restoreGState()

// 2. 面の色: 左上の明るい水色から右下の深い藍へ
context.saveGState()
context.addPath(shape)
context.clip()
context.drawLinearGradient(
    gradient([color(70, 205, 255), color(40, 120, 245), color(52, 44, 170)], [0, 0.5, 1]),
    start: CGPoint(x: plate.minX, y: plate.maxY), end: CGPoint(x: plate.maxX, y: plate.minY), options: [])
// 奥からの光（中心より少し上）
context.drawRadialGradient(
    gradient([color(150, 235, 255, 0.55), color(150, 235, 255, 0)], [0, 1]),
    startCenter: CGPoint(x: 470, y: 600), startRadius: 0,
    endCenter: CGPoint(x: 470, y: 600), endRadius: 430, options: [])

// 3. 走査する 3 本の弧。外側ほど淡く、少しずつ回して渦のように見せる
let center = CGPoint(x: 478, y: 512)
let arcs: [(radius: CGFloat, width: CGFloat, start: CGFloat, sweep: CGFloat, alpha: CGFloat)] = [
    (120, 58, 150, 250, 0.96),
    (212, 52, 95, 215, 0.62),
    (300, 46, 40, 180, 0.34),
]
context.setLineCap(.round)
for arc in arcs {
    let start = arc.start * .pi / 180
    let end = (arc.start - arc.sweep) * .pi / 180
    // ガラスの厚み: 下に薄い影を落とす
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: color(10, 20, 90, 0.35))
    context.addArc(center: center, radius: arc.radius, startAngle: start, endAngle: end, clockwise: true)
    context.setStrokeColor(color(255, 255, 255, arc.alpha))
    context.setLineWidth(arc.width)
    context.strokePath()
    context.restoreGState()
    // 弧の上側の縁に細い光を入れる
    context.addArc(center: CGPoint(x: center.x, y: center.y + arc.width * 0.22), radius: arc.radius,
                   startAngle: start, endAngle: end, clockwise: true)
    context.setStrokeColor(color(255, 255, 255, arc.alpha * 0.45))
    context.setLineWidth(arc.width * 0.22)
    context.strokePath()
}

// 4. 輝き（4 つの先を持つ星）。きれいになった状態を表す
func sparkle(at point: CGPoint, radius: CGFloat, alpha: CGFloat) {
    let inner = radius * 0.2
    let path = CGMutablePath()
    for index in 0..<8 {
        let angle = CGFloat(index) * .pi / 4 + .pi / 2
        let length = index % 2 == 0 ? radius : inner
        let vertex = CGPoint(x: point.x + cos(angle) * length, y: point.y + sin(angle) * length)
        if index == 0 { path.move(to: vertex) } else { path.addLine(to: vertex) }
    }
    path.closeSubpath()
    context.saveGState()
    context.setShadow(offset: .zero, blur: radius * 0.5, color: color(255, 255, 255, 0.9 * alpha))
    context.addPath(path)
    context.setFillColor(color(255, 255, 255, alpha))
    context.fillPath()
    context.restoreGState()
}
sparkle(at: CGPoint(x: 716, y: 744), radius: 104, alpha: 1)
sparkle(at: CGPoint(x: 826, y: 628), radius: 42, alpha: 0.9)

// 5. ガラスの映り込み: 上半分に淡い光
context.saveGState()
context.addEllipse(in: CGRect(x: plate.minX - 160, y: plate.midY + 40, width: plate.width + 320, height: 640))
context.clip()
context.drawLinearGradient(
    gradient([color(255, 255, 255, 0.20), color(255, 255, 255, 0)], [0, 1]),
    start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.midY + 40), options: [])
context.restoreGState()
context.restoreGState()

// 6. 縁の光: 上は明るく、下に向かって消える細い線
context.saveGState()
context.addPath(shape.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 1))
context.clip()
context.drawLinearGradient(
    gradient([color(255, 255, 255, 0.75), color(255, 255, 255, 0.10)], [0, 1]),
    start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
context.restoreGState()

let image = context.makeImage()!
let representation = NSBitmapImageRep(cgImage: image)
let data = representation.representation(using: .png, properties: [:])!
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
