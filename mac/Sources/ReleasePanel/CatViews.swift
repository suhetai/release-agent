import AppKit
import ImageIO
import SwiftUI

// The cat: a closed head glued to the top edge; clicking it opens the mouth and the release list sits inside.
// Geometry is proportional to each shape's rect, so SwiftUI can animate the head between its two sizes.

enum Geo {
    // closed head = the user's right-hand cat (Resources/cat-closed.png, 689x327 px)
    static let closed = CGSize(width: 124, height: 59)
    static let tabMargin: CGFloat = 10                   // transparent room around the closed head (badge, bounce)
    static let paperWidth: CGFloat = 500                 // window width when open
    // open cat = the user's left-hand cat (Resources/cat-open.png, 734x1378 px), cut into five horizontal bands:
    //   head   rows 0-180         ears .. upper lip                    fixed
    //   upper  rows 180-260       upper lip inside, upper fangs        squashed to 0 when shut, grows to full
    //   throat rows 260-(end-178) throat                               grows to whatever the list needs
    //   lower  next 130 rows      tongue, lower fangs, lower lip       squashed to 0 when shut, grows to full
    //   chin   last 48 rows       chin                                 fixed
    // Shut = head straight onto the chin (a closed mouth). Every band only stretches vertically, so the cat's
    // outline stays continuous in every frame of the opening.
    // Resources/cat-fangs.png = just the four fangs, cut the same way and drawn over the list.
    static let mouthWidth: CGFloat = 480
    static let artScale: CGFloat = mouthWidth / 734
    static let headRows = 180, upperRows = 80, lowerRows = 130, chinRows = 48
    static let headHeight: CGFloat = CGFloat(headRows) * artScale
    static let listBottomRow: CGFloat = 94               // rows into the lower band where the list stops
    // the list fills the inside of the mouth: below the upper lip, above the lower lip, inside the pink edge
    static let contentTop: CGFloat = 190 * artScale
    static let contentBottom: CGFloat = 84 * artScale
    static let contentSide: CGFloat = 42 * artScale
    static let contentCorner: CGFloat = 18
    static let headerHeight: CGFloat = 30
    // the header row sits between the upper fangs (columns 93-141 and 554-589 of the picture)
    static let headerLeading: CGFloat = 152 * artScale - contentSide
    static let headerTrailing: CGFloat = mouthWidth - 538 * artScale - contentSide
    static var openChrome: CGFloat { contentTop + headerHeight + contentBottom }
    static let minMouth: CGFloat = 330
    static let overlap: CGFloat = 24                     // vector fallback only

    /// Heights of the five bands at progress p (0 shut, 1 open, a bit over 1 while the spring overshoots).
    static func bands(_ p: CGFloat, mouth: CGFloat) -> [CGFloat] {
        let q = min(max(p, 0), 1), s = artScale
        let throat = mouth - CGFloat(headRows + upperRows + lowerRows + chinRows) * s
        return [CGFloat(headRows) * s, CGFloat(upperRows) * s * q, max(0, throat * p),
                CGFloat(lowerRows) * s * q, CGFloat(chinRows) * s]
    }

    /// Bottom edge of the list at progress p: follows the lower lip down. At p = 1 it is mouth - contentBottom.
    static func listBottom(_ p: CGFloat, mouth: CGFloat) -> CGFloat {
        let b = bands(p, mouth: mouth)
        return b[0] + b[1] + b[2] + listBottomRow * artScale * min(max(p, 0), 1)
    }
}

/// The user's cat pictures, bundled into ReleasePanel.app/Contents/Resources by install.sh.
enum CatArt {
    static let closed: NSImage? = image(load("cat-closed"), width: Geo.closed.width)
    static let open: CatBands? = bands(load("cat-open"))
    static let fangs: CatBands? = bands(load("cat-fangs"))

    /// The picture cut into Geo's five bands, each drawn into its own frame.
    private static func bands(_ cg: CGImage?) -> CatBands? {
        guard let cg = cg else { return nil }
        let h = cg.height
        let cuts = [0, Geo.headRows, Geo.headRows + Geo.upperRows,
                    h - Geo.lowerRows - Geo.chinRows, h - Geo.chinRows, h]
        guard cuts == cuts.sorted() else { return nil }
        let parts = (0..<5).compactMap { image(cg, width: Geo.mouthWidth, rows: cuts[$0]..<cuts[$0 + 1]) }
        return parts.count == 5 ? CatBands(parts: parts) : nil
    }

    private static func load(_ name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Rows of the picture (top-down pixel rows) as an image `width` points wide.
    private static func image(_ cg: CGImage?, width: CGFloat, rows: Range<Int>? = nil) -> NSImage? {
        guard let cg = cg, cg.width > 0 else { return nil }
        var part = cg
        if let rows {
            let y0 = rows.lowerBound, y1 = min(rows.upperBound, cg.height)
            guard y1 > y0, let c = cg.cropping(to: CGRect(x: 0, y: y0, width: cg.width, height: y1 - y0)) else { return nil }
            part = c
        }
        let scale = width / CGFloat(part.width)
        return NSImage(cgImage: part, size: CGSize(width: width, height: CGFloat(part.height) * scale))
    }
}

struct CatBands {
    let parts: [NSImage]      // head, upper, throat, lower, chin
}

/// The bands stacked at progress p. Each band but the last runs 1pt further down, under the next one, so their
/// edges never show a hairline.
private struct BandStack: View, Animatable {
    let img: CatBands
    var mouth: CGFloat
    var p: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(mouth, p) }
        set { mouth = newValue.first; p = newValue.second }
    }

    var body: some View {
        let h = Geo.bands(p, mouth: mouth)
        let top = (0..<5).map { i in h[..<i].reduce(0, +) }
        ZStack(alignment: .top) {
            ForEach(0..<5, id: \.self) { i in
                if h[i] > 0.01 {
                    Image(nsImage: img.parts[i]).resizable().interpolation(.high)
                        .frame(width: Geo.mouthWidth, height: h[i] + (i < 4 ? min(1, h[i]) : 0))
                        .offset(y: top[i])
                }
            }
        }
        .frame(width: Geo.mouthWidth, height: mouth, alignment: .top)
    }
}

/// Open cat behind the list. `jaw` 0 = mouth shut, 1 = open.
struct OpenCatArt: View {
    let height: CGFloat
    let jaw: CGFloat

    var body: some View {
        if let art = CatArt.open {
            BandStack(img: art, mouth: height, p: jaw)
                .compositingGroup()
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
        } else {
            MouthChrome().frame(width: Geo.mouthWidth, height: height)
        }
    }
}

/// The four fangs, drawn over the list so it looks like it's inside the mouth.
struct CatFangs: View {
    let height: CGFloat
    let jaw: CGFloat

    var body: some View {
        if let img = CatArt.fangs {
            BandStack(img: img, mouth: height, p: jaw).allowsHitTesting(false)
        }
    }
}

/// Shows the list down to the lower lip as the jaw drops; fades in once the mouth is half open.
struct JawReveal: ViewModifier, Animatable {
    var mouth: CGFloat
    var p: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(mouth, p) }
        set { mouth = newValue.first; p = newValue.second }
    }

    func body(content: Content) -> some View {
        content
            .frame(height: max(0, Geo.listBottom(p, mouth: mouth) - Geo.contentTop), alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: Geo.contentCorner, style: .continuous))
            .opacity(Double(min(1, max(0, (p - 0.3) / 0.4))))
    }
}

/// Closed head: the picture; grey and snoozing when there's no connection.
struct ClosedCatArt: View {
    let asleep: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let img = CatArt.closed {
                Image(nsImage: img).resizable().interpolation(.high)
                    .saturation(asleep ? 0.1 : 1)
                    .opacity(asleep ? 0.75 : 1)
            } else {
                CatHeadView(open: false, asleep: asleep)
            }
            if asleep {
                Text("z z").font(.system(size: 10, weight: .heavy, design: .rounded))
                    .foregroundColor(.gray).offset(x: 6, y: -2)
            }
        }
    }
}

enum Cat {
    static let cream = Color(red: 0.984, green: 0.957, blue: 0.902)
    static let shade = Color(red: 0.933, green: 0.851, blue: 0.8)
    static let line = Color(red: 0.11, green: 0.09, blue: 0.09)
    static let earPink = Color(red: 0.949, green: 0.702, blue: 0.678)
    static let nose = Color(red: 0.933, green: 0.549, blue: 0.6)
    static let rim = Color(red: 0.851, green: 0.38, blue: 0.478)
    static let mid = Color(red: 0.659, green: 0.231, blue: 0.349)
    static let throat = Color(red: 0.451, green: 0.11, blue: 0.212)
    static let tongue = Color(red: 0.89, green: 0.31, blue: 0.329)
    static let lightText = Color(red: 1.0, green: 0.86, blue: 0.88)
}

// MARK: - head geometry

private struct HeadGeo {
    let r: CGRect
    var cx: CGFloat { r.midX }
    var faceTop: CGFloat { r.minY + r.height * 0.24 }
    var face: CGRect { CGRect(x: r.minX + 1.5, y: faceTop, width: r.width - 3, height: r.maxY - faceTop - 1.5) }
    var fh: CGFloat { face.height }
    var eyeY: CGFloat { face.minY + fh * 0.36 }
    var eyeDX: CGFloat { r.width * 0.21 }
    var eyeR: CGFloat { fh * 0.085 }
    var noseY: CGFloat { face.minY + fh * 0.42 }
    var noseW: CGFloat { fh * 0.17 }
    var noseH: CGFloat { noseW * 0.75 }

    func ear(left: Bool, inner: Bool) -> [CGPoint] {
        let ew = r.height * 0.5
        let ecx = r.minX + r.width * 0.22
        var pts = [CGPoint(x: ecx - ew / 2, y: faceTop + 0.3 * fh),
                   CGPoint(x: ecx - ew * 0.2, y: r.minY + 1),
                   CGPoint(x: ecx + ew / 2, y: faceTop + 0.1 * fh)]
        if inner {
            let c = CGPoint(x: (pts[0].x + pts[1].x + pts[2].x) / 3, y: (pts[0].y + pts[1].y + pts[2].y) / 3)
            pts = pts.map { CGPoint(x: c.x + ($0.x - c.x) * 0.5, y: c.y + ($0.y - c.y) * 0.5 + ew * 0.08) }
        }
        if !left { pts = pts.map { CGPoint(x: 2 * cx - $0.x, y: $0.y) } }
        return pts
    }
}

/// Superellipse-ish blob: fullness 0.552 is an ellipse, larger is boxier.
private func blob(_ r: CGRect, _ f: CGFloat) -> Path {
    let (x0, y0, x1, y1, cx, cy) = (r.minX, r.minY, r.maxX, r.maxY, r.midX, r.midY)
    let hw = r.width / 2 * f, hh = r.height / 2 * f
    var p = Path()
    p.move(to: CGPoint(x: x0, y: cy))
    p.addCurve(to: CGPoint(x: cx, y: y0), control1: CGPoint(x: x0, y: cy - hh), control2: CGPoint(x: cx - hw, y: y0))
    p.addCurve(to: CGPoint(x: x1, y: cy), control1: CGPoint(x: cx + hw, y: y0), control2: CGPoint(x: x1, y: cy - hh))
    p.addCurve(to: CGPoint(x: cx, y: y1), control1: CGPoint(x: x1, y: cy + hh), control2: CGPoint(x: cx + hw, y: y1))
    p.addCurve(to: CGPoint(x: x0, y: cy), control1: CGPoint(x: cx - hw, y: y1), control2: CGPoint(x: x0, y: cy + hh))
    p.closeSubpath()
    return p
}

private func triangle(_ p: inout Path, _ pts: [CGPoint]) {
    p.move(to: pts[0])
    p.addLine(to: pts[1])
    p.addLine(to: pts[2])
    p.closeSubpath()
}

struct CatEars: Shape {
    var inner: Bool
    func path(in r: CGRect) -> Path {
        let g = HeadGeo(r: r)
        var p = Path()
        triangle(&p, g.ear(left: true, inner: inner))
        triangle(&p, g.ear(left: false, inner: inner))
        return p
    }
}

struct CatFace: Shape {
    var open: Bool
    var highlight = false   // the lighter upper part over the shaded chin
    func path(in r: CGRect) -> Path {
        let f = HeadGeo(r: r).face
        let rect = highlight ? CGRect(x: f.minX + 3, y: f.minY + 1, width: f.width - 6, height: f.height * 0.86) : f
        return blob(rect, open ? 0.85 : 0.6)
    }
}

struct CatWhiskers: Shape {
    func path(in r: CGRect) -> Path {
        let g = HeadGeo(r: r)
        var p = Path()
        for s in [CGFloat(-1), 1] {
            for k in 0..<3 {
                let kk = CGFloat(k)
                let sx = g.cx + s * g.eyeDX * 0.75
                let sy = g.eyeY + g.fh * (0.2 + 0.1 * kk)
                let room = s < 0 ? sx - r.minX : r.maxX - sx
                let len = min(r.height * 1.1, room - 4)
                p.move(to: CGPoint(x: sx, y: sy))
                p.addLine(to: CGPoint(x: sx + s * len, y: sy + g.fh * (-0.12 + 0.12 * kk)))
            }
        }
        return p
    }
}

struct CatEyes: Shape {
    var asleep: Bool
    var shine = false
    func path(in r: CGRect) -> Path {
        let g = HeadGeo(r: r)
        var p = Path()
        for s in [CGFloat(-1), 1] {
            let ex = g.cx + s * g.eyeDX, e = g.eyeR
            if asleep {
                p.move(to: CGPoint(x: ex - e * 1.2, y: g.eyeY))
                p.addQuadCurve(to: CGPoint(x: ex + e * 1.2, y: g.eyeY), control: CGPoint(x: ex, y: g.eyeY + e * 1.4))
            } else if shine {
                p.addEllipse(in: CGRect(x: ex + e * 0.3 - e * 0.35, y: g.eyeY - e * 0.35 - e * 0.35, width: e * 0.7, height: e * 0.7))
            } else {
                p.addEllipse(in: CGRect(x: ex - e, y: g.eyeY - e, width: 2 * e, height: 2 * e))
            }
        }
        return p
    }
}

struct CatNose: Shape {
    func path(in r: CGRect) -> Path {
        let g = HeadGeo(r: r)
        var p = Path()
        triangle(&p, [CGPoint(x: g.cx - g.noseW / 2, y: g.noseY), CGPoint(x: g.cx + g.noseW / 2, y: g.noseY),
                      CGPoint(x: g.cx, y: g.noseY + g.noseH)])
        return p
    }
}

/// "ω" under the nose; the shut mouth also gets a little chin smile.
struct CatMouthLine: Shape {
    var chin: Bool
    func path(in r: CGRect) -> Path {
        let g = HeadGeo(r: r)
        let cx = g.cx, mr = g.fh * 0.1
        let top = g.noseY + g.noseH, mY = top + g.fh * 0.06
        var p = Path()
        p.move(to: CGPoint(x: cx, y: top))
        p.addLine(to: CGPoint(x: cx, y: mY))
        p.addQuadCurve(to: CGPoint(x: cx - 2 * mr, y: mY - mr * 0.3), control: CGPoint(x: cx - mr, y: mY + mr * 1.6))
        p.move(to: CGPoint(x: cx, y: mY))
        p.addQuadCurve(to: CGPoint(x: cx + 2 * mr, y: mY - mr * 0.3), control: CGPoint(x: cx + mr, y: mY + mr * 1.6))
        if chin {
            let cy = g.face.minY + g.fh * 0.8
            p.move(to: CGPoint(x: cx - g.fh * 0.12, y: cy))
            p.addQuadCurve(to: CGPoint(x: cx + g.fh * 0.12, y: cy), control: CGPoint(x: cx, y: cy + g.fh * 0.1))
        }
        return p
    }
}

struct CatHeadView: View {
    var open: Bool
    var asleep: Bool

    var body: some View {
        let round = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
        ZStack {
            CatEars(inner: false).fill(Cat.cream)
            CatEars(inner: false).stroke(Cat.line, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            CatEars(inner: true).fill(Cat.earPink)
            CatFace(open: open).fill(Cat.shade)
            CatFace(open: open, highlight: true).fill(Cat.cream)
            CatFace(open: open).stroke(Cat.line, lineWidth: 2)
            CatWhiskers().stroke(Cat.line.opacity(0.8), lineWidth: 0.9)
            if asleep {
                CatEyes(asleep: true).stroke(Cat.line, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            } else {
                CatEyes(asleep: false).fill(Cat.line)
                CatEyes(asleep: false, shine: true).fill(Color.white)
            }
            CatNose().fill(Cat.nose)
            CatNose().stroke(Cat.line, style: StrokeStyle(lineWidth: 1, lineJoin: .round))
            CatMouthLine(chin: !open).stroke(Cat.line, style: round)
        }
    }
}

// MARK: - the open mouth (background of the release list)

private struct Fangs: Shape {
    func path(in r: CGRect) -> Path {
        let t = r.minY + Geo.overlap - 2, b = r.maxY - 10
        let fangs: [[CGPoint]] = [
            [CGPoint(x: r.minX + 22, y: t), CGPoint(x: r.minX + 42, y: t), CGPoint(x: r.minX + 30, y: t + 20)],
            [CGPoint(x: r.minX + 20, y: b), CGPoint(x: r.minX + 38, y: b), CGPoint(x: r.minX + 24, y: b - 18)],
        ]
        var p = Path()
        for f in fangs {
            triangle(&p, f)
            triangle(&p, f.map { CGPoint(x: 2 * r.midX - $0.x, y: $0.y) })
        }
        return p
    }
}

private struct Tongue: Shape {
    func path(in r: CGRect) -> Path {
        let tw = r.width * 0.42, cx = r.midX
        let x0 = cx - tw / 2, x1 = cx + tw / 2, yb = r.maxY - 10, yt = yb - 28
        var p = Path()
        p.move(to: CGPoint(x: x0, y: yb))
        p.addCurve(to: CGPoint(x: cx - tw * 0.05, y: yt + 4), control1: CGPoint(x: x0, y: yt), control2: CGPoint(x: cx - tw * 0.3, y: yt))
        p.addQuadCurve(to: CGPoint(x: cx + tw * 0.05, y: yt + 4), control: CGPoint(x: cx, y: yt + 9))
        p.addCurve(to: CGPoint(x: x1, y: yb), control1: CGPoint(x: cx + tw * 0.3, y: yt), control2: CGPoint(x: x1, y: yt))
        p.closeSubpath()
        return p
    }
}

private struct ChinSmile: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX - 14, y: r.maxY - 6))
        p.addQuadCurve(to: CGPoint(x: r.midX + 14, y: r.maxY - 6), control: CGPoint(x: r.midX, y: r.maxY - 1))
        return p
    }
}

struct MouthChrome: View {
    var body: some View {
        let o = Geo.overlap
        ZStack {
            RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Cat.cream)
            RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Cat.line, lineWidth: 2.2)
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Cat.rim)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Cat.line, lineWidth: 1.6))
                .padding(EdgeInsets(top: o - 6, leading: 9, bottom: 10, trailing: 9))
            RoundedRectangle(cornerRadius: 34, style: .continuous).fill(Cat.mid)
                .padding(EdgeInsets(top: o + 4, leading: 17, bottom: 18, trailing: 17))
            RoundedRectangle(cornerRadius: 46, style: .continuous).fill(Cat.throat)
                .padding(EdgeInsets(top: o + 12, leading: 26, bottom: 30, trailing: 26))
            Fangs().fill(Color.white)
            Fangs().stroke(Cat.line, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
            Tongue().fill(Cat.tongue)
            Tongue().stroke(Cat.line, lineWidth: 1.3)
            ChinSmile().stroke(Cat.line, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.25), radius: 10, y: 5)
    }
}
