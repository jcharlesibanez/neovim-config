// Typesets Quran verses into PNGs for the Neovim :Quran reader (dreamcore/quran.lua).
//
// Reads a JSON array of jobs on stdin. Each job is one image made of text blocks placed side by
// side or stacked (`after`); the image is `width` px wide and as tall as its tallest block plus padding, rounded up
// to whole terminal cells (`cellH`) so the terminal draws it 1:1. Prints "<rows>\t<out>" per job.
// Uses CoreText (via AppKit), so Arabic gets real shaping, mark placement and right-to-left.
import AppKit

struct Block: Codable {
  let text: String
  let font: String
  let size: Double
  let x: Double
  let width: Double
  let color: String
  var rtl: Bool? = false
  var align: String? = "left"      // left | right | center
  var lineHeight: Double? = 1.0    // multiple of the font's natural line height
  var dy: Double? = 0              // extra offset from the top
  var kern: Double? = 0
  var after: Int? = nil             // stack below this block (0-based index) instead of at the top
  var gap: Double? = 0              // space between it and the block it follows
  var supColor: String? = nil       // colour of [[^n]] footnote markers, drawn as superscripts
  var fontFile: String? = nil       // load the font from this file first (quran.com's page fonts)
  var glow: Double? = nil           // blur radius (px) of a soft glow behind the glyphs, in their shape
  var glowAlpha: Double? = 0.6
  var glowColor: String? = nil      // default: the text colour
}

// Font files are loaded for this run only (no system install needed), each once.
var loadedFonts = Set<String>()
func loadFont(_ path: String) {
  if loadedFonts.insert(path).inserted {
    CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: path) as CFURL, .process, nil)
  }
}

// Word-by-word grid (like quran.com's): each word is a column with the Arabic on top, then the
// transliteration and meaning; columns run right to left and wrap.
struct Words: Codable {
  let items: [[String]]             // [arabic, transliteration, meaning]
  let arFont: String
  let arSize: Double
  let enFont: String
  let enSize: Double
  let color: String
  let dim: String
  var gapX: Double? = 40
  var gapY: Double? = 30
  var maxColW: Double? = 360
}

struct Job: Codable {
  let out: String
  let width: Double
  let cellH: Double
  var padTop: Double? = 0
  var padBottom: Double? = 0
  var minRows: Int? = 1
  let blocks: [Block]
  var rules: [[Double]]? = nil      // vertical hairlines: [x, alpha]
  var ruleColor: String? = nil
  var hrule: Double? = nil          // alpha of a divider along the bottom edge
  var words: Words? = nil           // draw a word-by-word grid instead of blocks
  var reveal: Double? = nil         // 0…1: show only the right-hand part, as if being written right to left
  var revealEdge: Double? = 80      // width of the soft ink edge, in px
  var frame: Double? = nil          // alpha of a rounded border around the whole image (a card)
  var fill: String? = nil           // colour filling that card
  var radius: Double? = 18
  var vcenter: Bool? = false        // centre the blocks vertically in the (minRows-tall) image
}

func color(_ hex: String, _ alpha: Double = 1) -> NSColor {
  var v: UInt64 = 0
  Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
  return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                 blue: CGFloat(v & 0xff) / 255, alpha: CGFloat(alpha))
}

func attributed(_ b: Block) -> NSAttributedString {
  let size = CGFloat(b.size)
  if let f = b.fontFile { loadFont(f) }
  let font: NSFont
  switch b.font {
  case "system": font = NSFont.systemFont(ofSize: size)
  case "system-bold": font = NSFont.systemFont(ofSize: size, weight: .semibold)
  default: font = NSFont(name: b.font, size: size) ?? NSFont.systemFont(ofSize: size)
  }
  let p = NSMutableParagraphStyle()
  p.lineBreakMode = .byWordWrapping
  p.lineHeightMultiple = CGFloat(b.lineHeight ?? 1)
  if b.rtl ?? false { p.baseWritingDirection = .rightToLeft }
  switch b.align ?? "left" {
  case "right": p.alignment = .right
  case "center": p.alignment = .center
  default: p.alignment = .left
  }
  var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(b.color), .paragraphStyle: p]
  if let k = b.kern, k != 0 { attrs[.kern] = k }
  guard b.text.contains("[[^") else { return NSAttributedString(string: b.text, attributes: attrs) }
  // "[[^1]]" → a small raised 1, like quran.com's footnote markers
  let out = NSMutableAttributedString()
  var sup = attrs
  sup[.font] = NSFont(name: font.fontName, size: CGFloat(b.size) * 0.62) ?? font
  sup[.baselineOffset] = CGFloat(b.size) * 0.42
  sup[.foregroundColor] = color(b.supColor ?? b.color)
  let re = try! NSRegularExpression(pattern: "\\[\\[\\^(\\d+)\\]\\]")
  let ns = b.text as NSString
  var last = 0
  for m in re.matches(in: b.text, range: NSRange(location: 0, length: ns.length)) {
    out.append(NSAttributedString(string: ns.substring(with: NSRange(location: last, length: m.range.location - last)), attributes: attrs))
    out.append(NSAttributedString(string: ns.substring(with: m.range(at: 1)), attributes: sup))
    last = m.range.location + m.range.length
  }
  out.append(NSAttributedString(string: ns.substring(from: last), attributes: attrs))
  return out
}

func plain(_ text: String, _ fontName: String, _ size: Double, _ hex: String, italic: Bool = false) -> NSAttributedString {
  var font = NSFont(name: fontName, size: CGFloat(size)) ?? NSFont.systemFont(ofSize: CGFloat(size))
  if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
  let p = NSMutableParagraphStyle(); p.alignment = .center
  return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color(hex), .paragraphStyle: p])
}

// Lay out a word grid; returns the drawing closure and the content height.
func wordGrid(_ w: Words, width: Double) -> (Double, (Double) -> Void) {
  struct Cell { let ar: NSAttributedString; let tr: NSAttributedString; let en: NSAttributedString; let w: Double; let hs: [Double] }
  let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
  let maxW = w.maxColW ?? 360
  var cells: [Cell] = []
  for it in w.items {
    let ar = plain(it[0], w.arFont, w.arSize, w.color)
    let tr = plain(it.count > 1 ? it[1] : "", w.enFont, w.enSize * 0.85, w.dim, italic: true)
    let en = plain(it.count > 2 ? it[2] : "", w.enFont, w.enSize, w.color)
    let natural = [ar, tr, en].map { Double($0.boundingRect(with: NSSize(width: 100000, height: 1000), options: opts).width) }
    let cw = min(maxW, ceil(natural.max()!))
    let hs = [ar, tr, en].map { ceil(Double($0.boundingRect(with: NSSize(width: cw, height: 100000), options: opts).height)) }
    cells.append(Cell(ar: ar, tr: tr, en: en, w: cw, hs: hs))
  }
  // rows of cells, filled right to left
  var rows: [[Cell]] = [[]]
  var used = 0.0
  for c in cells {
    let need = c.w + (rows[rows.count - 1].isEmpty ? 0 : (w.gapX ?? 40))
    if used + need > width && !rows[rows.count - 1].isEmpty { rows.append([]); used = 0 }
    used += rows[rows.count - 1].isEmpty ? c.w : c.w + (w.gapX ?? 40)
    rows[rows.count - 1].append(c)
  }
  var heights: [Double] = []
  for r in rows { heights.append(r.map { $0.hs.reduce(0, +) + 6 }.max() ?? 0) }
  let total = heights.reduce(0, +) + Double(max(0, rows.count - 1)) * (w.gapY ?? 30)
  let draw: (Double) -> Void = { top in
    var y = top
    for (i, r) in rows.enumerated() {
      var x = width
      for c in r {
        x -= c.w
        var cy = y
        c.ar.draw(with: NSRect(x: x, y: cy, width: c.w, height: c.hs[0] + 40), options: opts); cy += c.hs[0]
        c.tr.draw(with: NSRect(x: x, y: cy, width: c.w, height: c.hs[1] + 40), options: opts); cy += c.hs[1] + 2
        c.en.draw(with: NSRect(x: x, y: cy, width: c.w, height: c.hs[2] + 40), options: opts)
        x -= (w.gapX ?? 40)
      }
      y += heights[i] + (w.gapY ?? 30)
    }
  }
  return (total, draw)
}

// Font files given as arguments are loaded for this run only (no system install needed).
for path in CommandLine.arguments.dropFirst() { loadFont(path) }

let input = FileHandle.standardInput.readDataToEndOfFile()
let jobs = try JSONDecoder().decode([Job].self, from: input)
let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

for job in jobs {
  let texts = job.blocks.map(attributed)
  var tallest = 0.0
  var heights: [Double] = []
  var tops: [Double] = []
  for (i, t) in texts.enumerated() {
    let b = job.blocks[i]
    let r = t.boundingRect(with: NSSize(width: b.width, height: 100000), options: opts)
    var top = b.dy ?? 0
    if let a = b.after, a < i { top += tops[a] + heights[a] + (b.gap ?? 0) }
    let h = ceil(Double(r.height))
    heights.append(h)
    tops.append(top)
    tallest = max(tallest, top + h)
  }
  var grid: ((Double) -> Void)? = nil
  if let w = job.words {
    let (h, d) = wordGrid(w, width: job.width)
    tallest = max(tallest, h)
    grid = d
  }
  let content = tallest + (job.padTop ?? 0) + (job.padBottom ?? 0)
  let rows = max(job.minRows ?? 1, Int(ceil(content / job.cellH)))
  let W = Int(job.width), H = Int(Double(rows) * job.cellH)
  let vshift = (job.vcenter ?? false) ? max(0, (Double(H) - tallest) / 2 - (job.padTop ?? 0)) : 0

  guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
  rep.size = NSSize(width: W, height: H)
  NSGraphicsContext.saveGraphicsState()
  let ctx = NSGraphicsContext(bitmapImageRep: rep)!
  NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
  ctx.cgContext.translateBy(x: 0, y: CGFloat(H))
  ctx.cgContext.scaleBy(x: 1, y: -1)
  ctx.shouldAntialias = true
  ctx.imageInterpolation = .high

  if job.frame != nil || job.fill != nil {
    let r = CGFloat(job.radius ?? 18)
    let card = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 1.5, width: Double(W) - 3, height: Double(H) - 3), xRadius: r, yRadius: r)
    if let f = job.fill { color(f).setFill(); card.fill() }
    if let a = job.frame { color(job.ruleColor ?? "#ff4d4d", a).setStroke(); card.lineWidth = 2; card.stroke() }
  }
  for (i, t) in texts.enumerated() {
    let b = job.blocks[i]
    let rect = NSRect(x: b.x, y: (job.padTop ?? 0) + vshift + tops[i], width: b.width, height: heights[i] + 50)
    if let g = b.glow {
      // the glow is the glyphs' own shadow, blurred, with no offset: a wide faint halo, then a
      // tighter one, so it hugs every stroke and fades out softly
      for (radius, alpha) in [(g, b.glowAlpha ?? 0.6), (g * 0.4, (b.glowAlpha ?? 0.6) * 0.6)] {
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowOffset = .zero
        sh.shadowBlurRadius = CGFloat(radius)
        sh.shadowColor = color(b.glowColor ?? b.color, alpha)
        sh.set()
        t.draw(with: rect, options: opts)
        NSGraphicsContext.restoreGraphicsState()
      }
    }
    t.draw(with: rect, options: opts)
  }
  grid?(job.padTop ?? 0)
  for r in job.rules ?? [] {
    color(job.ruleColor ?? "#ff4d4d", r.count > 1 ? r[1] : 0.25).setFill()
    NSRect(x: r[0], y: (job.padTop ?? 0) * 0.5, width: 1, height: Double(H) - (job.padTop ?? 0)).fill()
  }
  if let a = job.hrule {
    color(job.ruleColor ?? "#ff4d4d", a).setFill()
    NSRect(x: 0, y: Double(H) - 2, width: Double(W), height: 1).fill()
  }
  if let f = job.reveal, f < 1 {
    // erase everything left of the pen, fading in over a soft edge
    let cg = ctx.cgContext
    cg.setBlendMode(.destinationOut)
    let edge = job.revealEdge ?? 80
    let cut = Double(W) * (1 - f) + edge * (1 - f) // pen position; the edge is fully clear at f = 1
    cg.setFillColor(NSColor.black.cgColor)
    cg.fill(CGRect(x: 0, y: 0, width: max(0, cut - edge), height: Double(H)))
    var x = max(0, cut - edge)
    while x < cut {
      cg.setFillColor(NSColor(white: 0, alpha: CGFloat((cut - x) / edge)).cgColor)
      cg.fill(CGRect(x: x, y: 0, width: 1, height: Double(H)))
      x += 1
    }
    cg.setBlendMode(.normal)
  }
  NSGraphicsContext.restoreGraphicsState()

  if let png = rep.representation(using: .png, properties: [:]) {
    try? png.write(to: URL(fileURLWithPath: job.out))
    print("\(rows)\t\(job.out)")
  }
}
