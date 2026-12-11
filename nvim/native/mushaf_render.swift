// Draws the mushaf view of the Neovim :Quran reader (dreamcore/quran_mushaf.lua): the book's
// cover, its open spreads (the Madinah mushaf's 15-line pages, in quran.com's page fonts) and its
// back cover, illuminated in red on black. Reads one JSON request on stdin:
//   { pagesDir, fontDir, suraFont, uthmani, basmala, names: [114 Arabic surah names],
//     jobs: [{ kind: "cover"|"back"|"spread", right, left, glow: "c:v", out, w, h }] }
// pagesDir/pNNN.json are quran.com's verses-by-page answers (words with code_v2 and line_number).
// Prints "ok\t<out>" for each picture written.
//
// Everything is drawn in a fixed 2932x1806 design space, scaled to fit the requested size.
import Cocoa
import CoreText

struct Job: Codable { let kind: String; let right: Int?; let left: Int?; let glow: String?; let out: String; let w: Int; let h: Int }
struct Request: Codable {
  let pagesDir: String; let fontDir: String; let suraFont: String?; let uthmani: String
  let basmala: String; let names: [String]; let jobs: [Job]
}
let req = try! JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
let W = 2932.0, H = 1806.0
var S = 1.0 // design space -> pixels, for shadow blurs (which ignore the transform)

func rgb(_ hex: Int, _ a: Double = 1) -> CGColor {
  CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: CGFloat(a))
}
let RED = 0xff4d4d, DIM = 0x9a4a4a, DEEP = 0x5a2020, PAPER = 0x110505, BANDF = 0x1d0808, EDGE = 0x1a0909, INK = 0x0c0303

var fontCache = [String: CTFontDescriptor]()
func fontFile(_ path: String, _ size: Double) -> CTFont {
  if fontCache[path] == nil {
    let d = CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: path) as CFURL) as? [CTFontDescriptor]
    fontCache[path] = d?.first ?? CTFontDescriptorCreateWithNameAndSize("Geeza Pro" as CFString, 12)
  }
  return CTFontCreateWithFontDescriptor(fontCache[path]!, CGFloat(size), nil)
}
// Thuluth for the decorative words (a macOS font); the Uthmanic font if it isn't there
let haveThuluth = (CTFontCopyPostScriptName(CTFontCreateWithName("DiwanThuluth" as CFString, 12, nil)) as String) == "DiwanThuluth"
func thuluth(_ size: Double) -> CTFont {
  haveThuluth ? CTFontCreateWithName("DiwanThuluth" as CFString, CGFloat(size), nil) : fontFile(req.uthmani, size)
}
func uthmani(_ size: Double) -> CTFont { fontFile(req.uthmani, size) }
func line(_ s: String, _ f: CTFont, _ c: CGColor) -> CTLine {
  CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
    NSAttributedString.Key(kCTFontAttributeName as String): f,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): c,
    NSAttributedString.Key(kCTLigatureAttributeName as String): 1]))
}
func width(_ l: CTLine) -> Double { Double(CTLineGetTypographicBounds(l, nil, nil, nil)) }

var ctx: CGContext!
func drawLine(_ l: CTLine, _ x: Double, _ y: Double) {
  ctx.saveGState(); ctx.translateBy(x: x, y: y); ctx.scaleBy(x: 1, y: -1)
  ctx.textPosition = .zero; CTLineDraw(l, ctx); ctx.restoreGState()
}
// the recited verse: a soft glow behind its glyphs, as in the reader
func glowing(_ on: Bool, _ draw: () -> Void) {
  if on {
    for (r, a) in [(16.0, 0.85), (6.4, 0.51)] {
      ctx.saveGState(); ctx.setShadow(offset: .zero, blur: CGFloat(r * S), color: rgb(RED, a)); draw(); ctx.restoreGState()
    }
  }
  draw()
}
// centre the ink of a line on (cx, cy)
func drawCentered(_ l: CTLine, _ cx: Double, _ cy: Double) {
  let ink = CTLineGetBoundsWithOptions(l, .useGlyphPathBounds)
  drawLine(l, cx - Double(ink.midX), cy + Double(ink.midY))
}
func fitText(_ s: String, _ font: (Double) -> CTFont, _ maxW: Double, _ maxH: Double, _ c: CGColor) -> CTLine {
  var size = maxH
  while size > 6 {
    let l = line(s, font(size), c); let b = CTLineGetBoundsWithOptions(l, .useGlyphPathBounds)
    if Double(b.width) <= maxW && Double(b.height) <= maxH { return l }
    size *= 0.94
  }
  return line(s, font(size), c)
}
func arabicDigits(_ n: Int) -> String { String(String(n).map { Character(UnicodeScalar(0x0660 + Int(String($0))!)!) }) }

// ── Pages: quran.com's verses-by-page, reduced to lines of glyphs ──────────────────────
struct Word { let code: String; let key: String }
struct Page {
  var lines = [Int: [Word]]()
  var juz = 1, chapter = 1
  var marks = [(line: Int, rub: Int)]() // a juz / hizb / quarter starts on this line
  var starts = [(line: Int, chapter: Int)]() // a surah starts on this line
  var lastRub = 0
}
var pageCache = [Int: Page?]()
func loadPage(_ p: Int) -> Page? {
  if let c = pageCache[p] { return c }
  var out: Page? = nil
  if let d = try? Data(contentsOf: URL(fileURLWithPath: String(format: "%@/p%03d.json", req.pagesDir, p))),
     let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
     let verses = j["verses"] as? [[String: Any]], !verses.isEmpty {
    var pg = Page()
    var prev: Int? = nil
    if p > 1, let before = loadPageShallow(p - 1) { prev = before }
    for v in verses {
      let key = v["verse_key"] as? String ?? "0:0"
      let parts = key.split(separator: ":").map { Int($0) ?? 0 }
      let rub = v["rub_el_hizb_number"] as? Int ?? 0
      let words = v["words"] as? [[String: Any]] ?? []
      let first = words.first?["line_number"] as? Int ?? 1
      if let pr = prev, rub != pr { pg.marks.append((first, rub)) }
      prev = rub
      if parts.count == 2 && parts[1] == 1 { pg.starts.append((first, parts[0])) }
      for w in words {
        let ln = w["line_number"] as? Int ?? 1
        let code = (w["code_v2"] as? String ?? "").replacingOccurrences(of: " ", with: "")
        pg.lines[ln, default: []].append(Word(code: code, key: key))
      }
    }
    pg.juz = verses[0]["juz_number"] as? Int ?? 1
    pg.chapter = Int((verses[0]["verse_key"] as? String ?? "1:1").split(separator: ":")[0]) ?? 1
    pg.lastRub = prev ?? 0
    if p == 1 { pg.marks = [] }
    out = pg
  }
  pageCache[p] = out
  return out
}
// the previous page's last quarter number, without recursing further back
func loadPageShallow(_ p: Int) -> Int? {
  guard let d = try? Data(contentsOf: URL(fileURLWithPath: String(format: "%@/p%03d.json", req.pagesDir, p))),
        let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
        let verses = j["verses"] as? [[String: Any]], let last = verses.last else { return nil }
  return last["rub_el_hizb_number"] as? Int
}

// ── Drawing primitives ─────────────────────────────────────────────────────────────
func stroke(_ p: CGPath, _ hex: Int, _ w: Double, glow: Bool = false, a: Double = 1) {
  ctx.saveGState()
  if glow { ctx.setShadow(offset: .zero, blur: CGFloat(7 * S), color: rgb(RED, 0.55)) }
  ctx.setStrokeColor(rgb(hex, a)); ctx.setLineWidth(CGFloat(w)); ctx.setLineJoin(.round); ctx.setLineCap(.round)
  ctx.addPath(p); ctx.strokePath(); ctx.restoreGState()
}
func fill(_ p: CGPath, _ hex: Int, _ a: Double = 1) { ctx.setFillColor(rgb(hex, a)); ctx.addPath(p); ctx.fillPath() }
func circle(_ cx: Double, _ cy: Double, _ r: Double) -> CGPath { CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r), transform: nil) }
func rectP(_ r: CGRect) -> CGPath { CGPath(rect: r, transform: nil) }

func polyStar(_ cx: Double, _ cy: Double, _ r: Double, _ rot: Double = 0) -> CGPath { // two squares
  let p = CGMutablePath()
  for q in [rot, rot + Double.pi / 4] {
    for i in 0..<4 {
      let t = q + Double(i) * Double.pi / 2
      let pt = CGPoint(x: cx + r * cos(t), y: cy + r * sin(t))
      if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    p.closeSubpath()
  }
  return p
}

// A rosette: pointed petals round a ringed centre.
func rosette(_ cx: Double, _ cy: Double, _ r: Double, petals: Int = 12, glow: Bool = true) {
  fill(circle(cx, cy, r * 1.02), INK)
  let outer = CGMutablePath(), inner = CGMutablePath()
  for i in 0..<petals {
    let t = Double(i) / Double(petals) * 2 * Double.pi, h = Double.pi / Double(petals)
    let b = CGPoint(x: cx + r * 0.36 * cos(t), y: cy + r * 0.36 * sin(t))
    let tip = CGPoint(x: cx + r * 0.96 * cos(t), y: cy + r * 0.96 * sin(t))
    let c1 = CGPoint(x: cx + r * 0.78 * cos(t - h * 0.95), y: cy + r * 0.78 * sin(t - h * 0.95))
    let c2 = CGPoint(x: cx + r * 0.78 * cos(t + h * 0.95), y: cy + r * 0.78 * sin(t + h * 0.95))
    outer.move(to: b); outer.addQuadCurve(to: tip, control: c1); outer.addQuadCurve(to: b, control: c2)
    let tip2 = CGPoint(x: cx + r * 0.74 * cos(t), y: cy + r * 0.74 * sin(t))
    let d1 = CGPoint(x: cx + r * 0.6 * cos(t - h * 0.5), y: cy + r * 0.6 * sin(t - h * 0.5))
    let d2 = CGPoint(x: cx + r * 0.6 * cos(t + h * 0.5), y: cy + r * 0.6 * sin(t + h * 0.5))
    inner.move(to: b); inner.addQuadCurve(to: tip2, control: d1); inner.addQuadCurve(to: b, control: d2)
  }
  fill(outer, BANDF)
  stroke(outer, RED, max(1.2, r * 0.022), glow: glow)
  stroke(inner, DIM, max(0.8, r * 0.012))
  stroke(circle(cx, cy, r), DIM, max(0.8, r * 0.012))
  fill(circle(cx, cy, r * 0.36), INK)
  stroke(circle(cx, cy, r * 0.36), RED, max(1, r * 0.018), glow: glow)
  stroke(polyStar(cx, cy, r * 0.28, Double.pi / 8), DIM, max(0.8, r * 0.012))
  fill(circle(cx, cy, r * 0.06), RED)
  if r > 50 { // ring of beads
    let n = Int(r / 6)
    for i in 0..<n {
      let t = Double(i) / Double(n) * 2 * Double.pi
      fill(circle(cx + r * 1.07 * cos(t), cy + r * 1.07 * sin(t), max(1.5, r * 0.012)), DIM)
    }
  }
}

// An 8-fold star lattice: stars whose tips touch, crosses in between.
func lattice(_ area: CGPath, _ bounds: CGRect, _ s: Double, _ a: Double = 1) {
  ctx.saveGState(); ctx.addPath(area); ctx.clip()
  fill(area, BANDF, a)
  let stars = CGMutablePath(), dots = CGMutablePath(), crosses = CGMutablePath()
  var y = Double(bounds.minY) - s
  while y < Double(bounds.maxY) + s {
    var x = Double(bounds.minX) - s
    while x < Double(bounds.maxX) + s {
      stars.addPath(polyStar(x, y, s / 2, Double.pi / 4))
      stars.addPath(polyStar(x, y, s * 0.3))
      dots.addPath(circle(x, y, s * 0.07))
      crosses.addPath(polyStar(x + s / 2, y + s / 2, s * 0.16, Double.pi / 4))
      x += s
    }
    y += s
  }
  stroke(stars, DIM, 1.1, a: a)
  stroke(crosses, DEEP, 1, a: a)
  fill(dots, RED, 0.7 * a)
  ctx.restoreGState()
}

// A guilloche chain: two waves crossing at nodes, a small star in each eye.
func chain(_ p0: CGPoint, _ p1: CGPoint, _ amp: Double, _ period: Double) {
  let dx = Double(p1.x - p0.x), dy = Double(p1.y - p0.y), L = hypot(dx, dy)
  let ux = dx / L, uy = dy / L, nx = -uy, ny = ux
  let k = max(1, Int((L / period).rounded())), p = L / Double(k)
  let a = CGMutablePath(), b = CGMutablePath(), beads = CGMutablePath(), nodes = CGMutablePath()
  let steps = k * 24
  for i in 0...steps {
    let t = L * Double(i) / Double(steps)
    let w = amp * sin(Double.pi * t / p)
    let x = Double(p0.x) + ux * t, y = Double(p0.y) + uy * t
    let pa = CGPoint(x: x + nx * w, y: y + ny * w), pb = CGPoint(x: x - nx * w, y: y - ny * w)
    if i == 0 { a.move(to: pa); b.move(to: pb) } else { a.addLine(to: pa); b.addLine(to: pb) }
  }
  for i in 0..<k {
    let t = p * (Double(i) + 0.5)
    beads.addPath(polyStar(Double(p0.x) + ux * t, Double(p0.y) + uy * t, amp * 0.42, Double.pi / 4))
    let tn = p * Double(i)
    nodes.addPath(circle(Double(p0.x) + ux * tn, Double(p0.y) + uy * tn, amp * 0.14))
  }
  stroke(a, RED, 1.6, glow: true); stroke(b, RED, 1.6, glow: true)
  stroke(beads, DIM, 1.1); fill(nodes, RED)
}

// A patterned border band between F and F inset by bw, rosettes at the corners.
func band(_ F: CGRect, _ bw: Double) {
  let G = F.insetBy(dx: bw, dy: bw)
  let ring = CGMutablePath(); ring.addRect(F); ring.addRect(G)
  ctx.saveGState(); ctx.addPath(ring); ctx.clip(using: .evenOdd); ctx.setFillColor(rgb(BANDF)); ctx.fill(F); ctx.restoreGState()
  let C = F.insetBy(dx: bw / 2, dy: bw / 2), amp = bw * 0.3, per = bw * 1.25
  chain(CGPoint(x: C.minX + bw / 2, y: C.minY), CGPoint(x: C.maxX - bw / 2, y: C.minY), amp, per)
  chain(CGPoint(x: C.minX + bw / 2, y: C.maxY), CGPoint(x: C.maxX - bw / 2, y: C.maxY), amp, per)
  chain(CGPoint(x: C.minX, y: C.minY + bw / 2), CGPoint(x: C.minX, y: C.maxY - bw / 2), amp, per)
  chain(CGPoint(x: C.maxX, y: C.minY + bw / 2), CGPoint(x: C.maxX, y: C.maxY - bw / 2), amp, per)
  stroke(rectP(F), RED, 2.2, glow: true); stroke(rectP(F.insetBy(dx: 5, dy: 5)), DIM, 1)
  stroke(rectP(G), RED, 2.2, glow: true); stroke(rectP(G.insetBy(dx: -5, dy: -5)), DIM, 1)
  for (x, y) in [(C.minX, C.minY), (C.maxX, C.minY), (C.minX, C.maxY), (C.maxX, C.maxY)] {
    rosette(Double(x), Double(y), bw * 0.66, petals: 8)
  }
}

// A panel with pointed, curving ends.
func cartouchePath(_ cx: Double, _ cy: Double, _ w: Double, _ h: Double) -> CGPath {
  let p = CGMutablePath(), e = h * 0.75
  p.move(to: CGPoint(x: cx - w / 2, y: cy))
  p.addCurve(to: CGPoint(x: cx - w / 2 + e, y: cy - h / 2), control1: CGPoint(x: cx - w / 2 + e * 0.2, y: cy - h * 0.1), control2: CGPoint(x: cx - w / 2 + e * 0.4, y: cy - h / 2))
  p.addLine(to: CGPoint(x: cx + w / 2 - e, y: cy - h / 2))
  p.addCurve(to: CGPoint(x: cx + w / 2, y: cy), control1: CGPoint(x: cx + w / 2 - e * 0.4, y: cy - h / 2), control2: CGPoint(x: cx + w / 2 - e * 0.2, y: cy - h * 0.1))
  p.addCurve(to: CGPoint(x: cx + w / 2 - e, y: cy + h / 2), control1: CGPoint(x: cx + w / 2 - e * 0.2, y: cy + h * 0.1), control2: CGPoint(x: cx + w / 2 - e * 0.4, y: cy + h / 2))
  p.addLine(to: CGPoint(x: cx - w / 2 + e, y: cy + h / 2))
  p.addCurve(to: CGPoint(x: cx - w / 2, y: cy), control1: CGPoint(x: cx - w / 2 + e * 0.4, y: cy + h / 2), control2: CGPoint(x: cx - w / 2 + e * 0.2, y: cy + h * 0.1))
  return p
}

// A surah's name: quran.com's calligraphic surah-name font (ligature "surahNNN"), else Thuluth.
func surahName(_ c: Int, _ maxW: Double, _ maxH: Double, _ color: CGColor) -> CTLine {
  if let f = req.suraFont, FileManager.default.fileExists(atPath: f) {
    return fitText(String(format: "surah%03d", c), { fontFile(f, $0) }, maxW, maxH, color)
  }
  return fitText("سورة " + req.names[c - 1], thuluth, maxW, maxH, color)
}

func surahHeader(_ chapter: Int, _ r: CGRect) {
  let panel = rectP(r)
  lattice(panel, r, Double(r.height) * 0.5)
  stroke(panel, RED, 2, glow: true); stroke(rectP(r.insetBy(dx: 4, dy: 4)), DIM, 1)
  let cw = Double(r.width) * 0.56, ch = Double(r.height) * 0.82
  let cp = cartouchePath(Double(r.midX), Double(r.midY), cw, ch)
  fill(cp, INK); stroke(cp, RED, 2, glow: true)
  stroke(cartouchePath(Double(r.midX), Double(r.midY), cw - 14, ch - 12), DIM, 1)
  drawCentered(surahName(chapter, cw * 0.62, ch * 0.78, rgb(RED)), Double(r.midX), Double(r.midY))
  rosette(Double(r.minX + r.height * 0.6), Double(r.midY), Double(r.height) * 0.42, petals: 8)
  rosette(Double(r.maxX - r.height * 0.6), Double(r.midY), Double(r.height) * 0.42, petals: 8)
}

// The medallion in the outer margin where a juz, hizb or quarter begins.
func marginMark(_ rub: Int, _ cx: Double, _ cy: Double, _ outward: Double, label given: String? = nil) {
  let r = 46.0
  let fin = CGMutablePath()
  fin.move(to: CGPoint(x: cx + outward * r * 0.8, y: cy - r * 0.35))
  fin.addQuadCurve(to: CGPoint(x: cx + outward * r * 1.75, y: cy), control: CGPoint(x: cx + outward * r * 1.4, y: cy - r * 0.35))
  fin.addQuadCurve(to: CGPoint(x: cx + outward * r * 0.8, y: cy + r * 0.35), control: CGPoint(x: cx + outward * r * 1.4, y: cy + r * 0.35))
  fin.closeSubpath()
  fill(fin, BANDF); stroke(fin, RED, 1.4, glow: true)
  fill(circle(cx + outward * r * 1.75, cy, 3.5), RED)
  rosette(cx, cy, r, petals: 12)
  let q = (rub - 1) % 4, hizb = (rub - 1) / 4 + 1, juz = (rub - 1) / 8 + 1
  let label: String
  if let g = given { label = g }
  else if (rub - 1) % 8 == 0 { label = "جزء " + arabicDigits(juz) }
  else if q == 0 { label = "حزب " + arabicDigits(hizb) }
  else { label = ["", "ربع", "نصف", "ثلاثة أرباع"][q] }
  fill(circle(cx, cy, r * 0.34), INK)
  drawCentered(fitText(label, thuluth, r * 0.62, r * 0.42, rgb(RED)), cx, cy)
}

func scallopedEllipse(_ e: CGRect) {
  let n = 64
  for i in 0..<n {
    let t = Double(i) / Double(n) * 2 * Double.pi
    let x = Double(e.midX) + Double(e.width) / 2 * cos(t), y = Double(e.midY) + Double(e.height) / 2 * sin(t)
    let c = circle(x, y, 13); fill(c, BANDF); stroke(c, RED, 1.3, glow: true)
    fill(circle(x, y, 3), RED)
  }
}

// The leaves under a page: n layers stepping outward (dir -1 left, +1 right) and down, on the
// board of the cover.
func stack(_ r: CGRect, _ n: Int, _ dir: Double) {
  let step = 1.7
  let board = CGRect(x: Double(r.minX) + dir * (Double(n) * step + 8), y: Double(r.minY) + 6, width: Double(r.width), height: Double(r.height) + Double(n) * step * 0.9 + 6)
  fill(rectP(board), INK); stroke(rectP(board), DIM, 2)
  for k in stride(from: n, through: 1, by: -1) {
    let o = Double(k) * step
    let lr = CGRect(x: Double(r.minX) + dir * o, y: Double(r.minY) + o * 0.9, width: Double(r.width), height: Double(r.height))
    fill(rectP(lr), EDGE); stroke(rectP(lr), RED, 1, a: 0.18 + 0.3 * Double(n - k) / Double(max(n, 1)))
  }
}

// ── A page ───────────────────────────────────────────────────────────────────────
let pw = 1040.0, ph = 1520.0
func textArea(_ r: CGRect) -> (CGRect, Double) {
  let F = CGRect(x: r.minX + 40, y: r.minY + 78, width: r.width - 80, height: r.height - 156)
  let T = F.insetBy(dx: 68, dy: 66)
  return (T, Double(T.height) / 15)
}
func basmalaLine(_ size: Double, _ c: CGColor) -> CTLine { line(req.basmala, fontFile("\(req.fontDir)/p1.woff2", size), c) }

func pageNumber(_ p: Int, _ r: CGRect) {
  rosette(Double(r.midX), Double(r.maxY - 40), 26, petals: 8)
  fill(circle(Double(r.midX), Double(r.maxY - 40), 12), INK)
  drawCentered(fitText(arabicDigits(p), uthmani, 20, 16, rgb(RED)), Double(r.midX), Double(r.maxY - 40))
}

func page(_ p: Int, _ r: CGRect, _ size: Double, _ glow: String?) {
  fill(rectP(r), PAPER)
  guard let pg = loadPage(p) else {
    drawCentered(fitText("…", uthmani, 200, 80, rgb(DIM)), Double(r.midX), Double(r.midY)); return
  }
  let outward = p % 2 == 1 ? 1.0 : -1.0 // odd pages are on the right
  let font = fontFile("\(req.fontDir)/p\(p).woff2", size)
  // running heads above the frame: the surah on the outer side, the juz on the inner
  let headY = Double(r.minY) + 42
  let sname = surahName(pg.chapter, 260, 40, rgb(RED, 0.85))
  let jl = fitText("الجزء " + arabicDigits(pg.juz), uthmani, 220, 30, rgb(RED, 0.85))
  let outerX = outward > 0 ? Double(r.maxX) - 190 : Double(r.minX) + 190, innerX = outward > 0 ? Double(r.minX) + 170 : Double(r.maxX) - 170
  drawCentered(sname, outerX, headY); drawCentered(jl, innerX, headY)
  for x in [Double(r.midX) - 70, Double(r.midX) + 70] { stroke(polyStar(x, headY, 9, Double.pi / 4), DIM, 1) }
  let F = CGRect(x: r.minX + 40, y: r.minY + 78, width: r.width - 80, height: r.height - 156)

  if p <= 2 { // the illuminated opening: the text in a window, framed by panels and pattern
    band(F, 56)
    let G = F.insetBy(dx: 56, dy: 56)
    lattice(rectP(G), G, 64, 0.9)
    let top = CGRect(x: G.minX + 30, y: G.minY + 30, width: G.width - 60, height: 130)
    let bot = CGRect(x: G.minX + 30, y: G.maxY - 160, width: G.width - 60, height: 130)
    surahHeader(p, top)
    let bp = rectP(bot); fill(bp, INK); stroke(bp, RED, 2, glow: true); stroke(rectP(bot.insetBy(dx: 5, dy: 5)), DIM, 1)
    let info = p == 1 ? "مكية · آياتها ٧" : "مدنية · آياتها ٢٨٦"
    let cp = cartouchePath(Double(bot.midX), Double(bot.midY), Double(bot.width) * 0.6, 100); fill(cp, BANDF); stroke(cp, RED, 1.6, glow: true)
    drawCentered(fitText(info, thuluth, Double(bot.width) * 0.45, 56, rgb(RED)), Double(bot.midX), Double(bot.midY))
    rosette(Double(bot.minX) + 70, Double(bot.midY), 48, petals: 8); rosette(Double(bot.maxX) - 70, Double(bot.midY), 48, petals: 8)
    let win = CGRect(x: G.minX + 46, y: top.maxY + 40, width: G.width - 92, height: bot.minY - top.maxY - 80)
    scallopedEllipse(win.insetBy(dx: -6, dy: -6))
    let ep = CGPath(ellipseIn: win, transform: nil); fill(ep, PAPER); stroke(ep, RED, 2, glow: true)
    stroke(CGPath(ellipseIn: win.insetBy(dx: 9, dy: 9), transform: nil), DIM, 1)
    let keys = pg.lines.keys.sorted()
    let rows = keys.count + (p == 2 ? 1 : 0)
    let lh = Double(win.height) * 0.78 / Double(rows)
    var y = Double(win.midY) - lh * Double(rows - 1) / 2
    if p == 2 {
      let b = basmalaLine(size, rgb(RED))
      glowing(glow == "2:0") { drawCentered(b, Double(win.midX), y) }
      y += lh
    }
    for k in keys {
      // a centred line, word by word, so the recited verse's words can glow on their own
      let words = pg.lines[k]!
      let ls = words.map { line($0.code, font, rgb(RED)) }
      let gap = size * 0.22
      let total = ls.map(width).reduce(0, +) + gap * Double(ls.count - 1)
      let ink = CTLineGetBoundsWithOptions(line(words.map { $0.code }.joined(separator: " "), font, rgb(RED)), .useGlyphPathBounds)
      var x = Double(win.midX) + total / 2
      for (i, l) in ls.enumerated() {
        x -= width(l)
        let xx = x
        glowing(words[i].key == glow) { drawLine(l, xx, y + Double(ink.midY)) }
        x -= gap
      }
      y += lh
    }
    let mx = outward > 0 ? Double(F.maxX) : Double(F.minX)
    marginMark(1, mx, Double(F.midY), outward, label: p == 1 ? "الفاتحة" : "البقرة")
    pageNumber(p, r)
    return
  }

  band(F, 44)
  let (T, lh) = textArea(r)
  var headerAt = [Int: Int]()
  for s in pg.starts where s.chapter != 1 { headerAt[s.line - (s.chapter == 9 ? 1 : 2)] = s.chapter }
  for k in 1...15 {
    let cy = Double(T.minY) + (Double(k) - 0.5) * lh
    if let c = headerAt[k] {
      surahHeader(c, CGRect(x: Double(T.minX) - 6, y: cy - lh * 0.46, width: Double(T.width) + 12, height: lh * 0.92))
      continue
    }
    if let c = headerAt[k - 1], pg.lines[k] == nil { // the basmala under a surah's header
      let b = basmalaLine(size, rgb(RED))
      glowing(glow == "\(c):0") { drawCentered(b, Double(T.midX), cy) }
      continue
    }
    guard let words = pg.lines[k] else { continue }
    let ls = words.map { line($0.code, font, rgb(RED)) }
    let ws = ls.map(width), total = ws.reduce(0, +)
    // justified to both edges, like the printed page
    let gap = words.count > 1 ? (Double(T.width) - total) / Double(words.count - 1) : 0
    var x = words.count > 1 ? Double(T.maxX) : Double(T.midX) + total / 2
    for (i, l) in ls.enumerated() {
      x -= ws[i]
      var a: CGFloat = 0, d: CGFloat = 0; _ = CTLineGetTypographicBounds(l, &a, &d, nil)
      let xx = x
      glowing(words[i].key == glow) { drawLine(l, xx, cy + Double(a - d) / 2 - lh * 0.08) }
      x -= gap
    }
  }
  for m in pg.marks {
    marginMark(m.rub, outward > 0 ? Double(F.maxX) : Double(F.minX), Double(T.minY) + (Double(m.line) - 0.5) * lh, outward)
  }
  pageNumber(p, r)
}

// one font size for both pages of a spread: the largest at which every line fits
func fitSize(_ ps: [Int], _ tw: Double) -> Double {
  var best = 1000.0
  for p in ps {
    guard let pg = loadPage(p) else { continue }
    let f = fontFile("\(req.fontDir)/p\(p).woff2", 100)
    for (_, ws) in pg.lines {
      let w = ws.map { width(line($0.code, f, rgb(RED))) }.reduce(0, +) + Double(ws.count - 1) * 10
      best = min(best, 100 * tw / w)
    }
  }
  return best == 1000 ? 50 : min(best, 60)
}

func spread(_ right: Int, _ left: Int, _ glow: String?) {
  let top = (H - ph) / 2 - 24
  let rr = CGRect(x: W / 2, y: top, width: pw, height: ph), lr = CGRect(x: W / 2 - pw, y: top, width: pw, height: ph)
  let read = Int((Double(right) / 604 * 28).rounded()) // leaves already turned pile up on the right
  stack(rr, max(read, 1), 1); stack(lr, max(28 - read, 1), -1)
  let (T, _) = textArea(rr)
  let size = right <= 2 ? fitSize([right, left], Double(T.width)) * 0.78 : fitSize([right, left], Double(T.width))
  page(right, rr, size, glow); page(left, lr, size, glow)
  let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [rgb(0, 0.8), rgb(0, 0)] as CFArray, locations: [0, 1])!
  for (rect, dx) in [(rr, 60.0), (lr, -60.0)] { // the gutter's shadow
    ctx.saveGState(); ctx.clip(to: rect)
    ctx.drawLinearGradient(g, start: CGPoint(x: W / 2, y: 0), end: CGPoint(x: W / 2 + dx, y: 0), options: [])
    ctx.restoreGState()
  }
  let spine = CGMutablePath(); spine.move(to: CGPoint(x: W / 2, y: top)); spine.addLine(to: CGPoint(x: W / 2, y: top + ph))
  stroke(spine, DIM, 1, a: 0.6)
}

// The closed book. The front has its spine on the right (an Arabic book opens from the right)
// and the title; the back is its mirror image, without the title.
func cover(front: Bool) {
  if !front { ctx.translateBy(x: W, y: 0); ctx.scaleBy(x: -1, y: 1) }
  let x = (W - pw) / 2 + 20, y = (H - ph) / 2 - 20
  let r = CGRect(x: x, y: y, width: pw, height: ph)
  let back = CGRect(x: x - 50, y: y + 50, width: pw, height: ph)
  fill(rectP(back), INK); stroke(rectP(back), DIM, 2)
  for k in stride(from: 26, through: 1, by: -1) { // the fore-edge of 604 pages
    let o = Double(k) * 1.7
    let lr = CGRect(x: x - o, y: y + o * 0.9, width: pw, height: ph)
    fill(rectP(lr), EDGE); stroke(rectP(lr), RED, 1, a: 0.3)
  }
  fill(rectP(r), 0x150505)
  let spine = CGRect(x: r.maxX - 74, y: r.minY, width: 74, height: r.height)
  fill(rectP(spine), BANDF); stroke(rectP(spine), DIM, 1.5)
  for i in 0..<6 {
    let cy = Double(spine.minY) + Double(spine.height) * (Double(i) + 0.5) / 6
    rosette(Double(spine.midX), cy, 22, petals: 8)
    let l = CGMutablePath(); let ly = cy + Double(spine.height) / 12
    l.move(to: CGPoint(x: Double(spine.minX) + 6, y: ly)); l.addLine(to: CGPoint(x: Double(spine.maxX) - 6, y: ly))
    stroke(l, DIM, 1)
  }
  stroke(rectP(r), DIM, 2)
  let F = CGRect(x: r.minX + 36, y: r.minY + 36, width: r.width - 146, height: r.height - 72)
  band(F, 70)
  let G = F.insetBy(dx: 70, dy: 70)
  lattice(rectP(G), G, 80, 0.45)
  let H2 = G.insetBy(dx: 28, dy: 28)
  stroke(rectP(H2), RED, 1.6, glow: true); stroke(rectP(H2.insetBy(dx: 6, dy: 6)), DIM, 1)
  for (cx, cy) in [(H2.minX, H2.minY), (H2.maxX, H2.minY), (H2.minX, H2.maxY), (H2.maxX, H2.maxY)] {
    ctx.saveGState(); ctx.clip(to: H2); rosette(Double(cx), Double(cy), 170, petals: 16); ctx.restoreGState()
  }
  let mx = Double(H2.midX), my = Double(H2.midY)
  for d in [-1.0, 1.0] { // pendants above and below the medallion
    let stem = CGMutablePath()
    stem.move(to: CGPoint(x: mx, y: my + d * 330)); stem.addLine(to: CGPoint(x: mx, y: my + d * 420))
    stroke(stem, RED, 2, glow: true)
    let sy = my + d * 470
    let spade = CGMutablePath()
    spade.move(to: CGPoint(x: mx, y: sy - d * 60))
    spade.addCurve(to: CGPoint(x: mx, y: sy + d * 70), control1: CGPoint(x: mx + 90, y: sy - d * 20), control2: CGPoint(x: mx + 40, y: sy + d * 40))
    spade.addCurve(to: CGPoint(x: mx, y: sy - d * 60), control1: CGPoint(x: mx - 40, y: sy + d * 40), control2: CGPoint(x: mx - 90, y: sy - d * 20))
    fill(spade, BANDF); stroke(spade, RED, 2, glow: true)
    rosette(mx, sy, 30, petals: 8)
    fill(circle(mx, sy + d * 92, 6), RED)
  }
  rosette(mx, my, 330, petals: 16)
  scallopedEllipse(CGRect(x: mx - 204, y: my - 204, width: 408, height: 408))
  let disc = circle(mx, my, 190)
  fill(disc, INK); stroke(disc, RED, 2.4, glow: true); stroke(circle(mx, my, 178), DIM, 1)
  if front {
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: CGFloat(14 * S), color: rgb(RED, 0.6))
    drawCentered(fitText("القرآن", thuluth, 320, 150, rgb(RED)), mx, my - 62)
    drawCentered(fitText("الكريم", thuluth, 320, 150, rgb(RED)), mx, my + 74)
    ctx.restoreGState()
  } else {
    rosette(mx, my, 120, petals: 16)
  }
}

for job in req.jobs {
  ctx = CGContext(data: nil, width: job.w, height: job.h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.setFillColor(rgb(0)); ctx.fill(CGRect(x: 0, y: 0, width: job.w, height: job.h))
  ctx.translateBy(x: 0, y: CGFloat(job.h)); ctx.scaleBy(x: 1, y: -1)
  // fit the drawing's busy part (about 2300x1680 round the middle) to the picture
  S = min(Double(job.w) / 2300, Double(job.h) / 1690)
  ctx.translateBy(x: CGFloat(Double(job.w) / 2), y: CGFloat(Double(job.h) / 2))
  ctx.scaleBy(x: CGFloat(S), y: CGFloat(S))
  ctx.translateBy(x: CGFloat(-W / 2), y: CGFloat(-H / 2 + 8))
  switch job.kind {
  case "cover": cover(front: true)
  case "back": cover(front: false)
  default: spread(job.right ?? 1, job.left ?? 2, job.glow)
  }
  let tmp = job.out + ".tmp.png"
  if let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:]),
     (try? png.write(to: URL(fileURLWithPath: tmp))) != nil {
    _ = try? FileManager.default.removeItem(atPath: job.out)
    try? FileManager.default.moveItem(atPath: tmp, toPath: job.out)
    print("ok\t\(job.out)")
  }
}
