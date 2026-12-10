// Frames of the basmala (U+FDFD, Damascus) being written by hand, for the Quran reader's loading
// screen. Run once; the frames go in assets/quran/loading/.
//
//   swiftc -O -o /tmp/bw basmala_write.swift && /tmp/bw <out dir> [frames] [hex colour]
//
// How: the glyph is drawn to a bitmap and thinned to its centre lines. Each separate shape is a
// stroke: letters right to left, each followed from its right-hand end along its centre line, then
// the dots and vowel marks over those letters, as a calligrapher adds them. Every inked pixel gets
// the time the pen reached the nearest centre-line point, and frame k shows what's inked by then.
import AppKit

let args = CommandLine.arguments
let outDir = args.count > 1 ? args[1] : "."
let frameCount = args.count > 2 ? Int(args[2])! : 40
let hex = args.count > 3 ? args[3] : "#ff4d4d"

// ── draw the glyph ───────────────────────────────────────────────────────────────
let fontSize: CGFloat = 280
let font = CTFontCreateWithName("Damascus" as CFString, fontSize, nil)
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{FDFD}", attributes: [.font: font]))
let bounds = CTLineGetImageBounds(line, nil)
let pad = 24
let W = Int(ceil(bounds.width)) + pad * 2, H = Int(ceil(bounds.height)) + pad * 2
var alpha = [UInt8](repeating: 0, count: W * H)
alpha.withUnsafeMutableBytes { buf in
  let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
  ctx.setShouldAntialias(true)
  ctx.textPosition = CGPoint(x: CGFloat(pad) - bounds.minX, y: CGFloat(pad) - bounds.minY)
  CTLineDraw(line, ctx)
}
// CG rows run bottom-up in memory for this context? It writes row 0 = top of the bitmap, so
// (x, y) below means y downward from the top.
@inline(__always) func at(_ x: Int, _ y: Int) -> Int { y * W + x }

var ink = alpha.map { $0 > 110 } // solid part of the strokes

// ── shapes: 8-connected components ──────────────────────────────────────────────
var comp = [Int](repeating: -1, count: W * H)
var comps: [[Int]] = []
for i in 0..<(W * H) where ink[i] && comp[i] < 0 {
  var stack = [i], members: [Int] = []
  comp[i] = comps.count
  while let p = stack.popLast() {
    members.append(p)
    let x = p % W, y = p / W
    for dy in -1...1 { for dx in -1...1 {
      let nx = x + dx, ny = y + dy
      if nx < 0 || ny < 0 || nx >= W || ny >= H { continue }
      let q = at(nx, ny)
      if ink[q] && comp[q] < 0 { comp[q] = comps.count; stack.append(q) }
    } }
  }
  comps.append(members)
}

// ── centre lines: Zhang–Suen thinning ───────────────────────────────────────────
var skel = ink
func thin() {
  var changed = true
  while changed {
    changed = false
    for pass in 0..<2 {
      var kill: [Int] = []
      for y in 1..<(H - 1) { for x in 1..<(W - 1) {
        let i = at(x, y)
        if !skel[i] { continue }
        let n = [skel[at(x, y - 1)], skel[at(x + 1, y - 1)], skel[at(x + 1, y)], skel[at(x + 1, y + 1)],
                 skel[at(x, y + 1)], skel[at(x - 1, y + 1)], skel[at(x - 1, y)], skel[at(x - 1, y - 1)]]
        let b = n.filter { $0 }.count
        if b < 2 || b > 6 { continue }
        var a = 0
        for k in 0..<8 where !n[k] && n[(k + 1) % 8] { a += 1 }
        if a != 1 { continue }
        if pass == 0 {
          if n[0] && n[2] && n[4] { continue }
          if n[2] && n[4] && n[6] { continue }
        } else {
          if n[0] && n[2] && n[6] { continue }
          if n[0] && n[4] && n[6] { continue }
        }
        kill.append(i)
      } }
      for i in kill { skel[i] = false }
      if !kill.isEmpty { changed = true }
    }
  }
}
thin()

// ── stroke order ─────────────────────────────────────────────────────────────────
struct Shape { let id: Int; let minX: Int; let maxX: Int; let cx: Double; let area: Int }
var shapes: [Shape] = comps.enumerated().map { (id, m) in
  let xs = m.map { $0 % W }
  return Shape(id: id, minX: xs.min()!, maxX: xs.max()!, cx: Double(xs.reduce(0, +)) / Double(xs.count), area: m.count)
}
let biggest = shapes.map { $0.area }.max()!
let isLetter: (Shape) -> Bool = { $0.area > biggest / 25 }
var letters = shapes.filter(isLetter).sorted { $0.maxX > $1.maxX }
var marks = shapes.filter { !isLetter($0) }.sorted { $0.cx > $1.cx }
var order: [Shape] = []
for l in letters {
  order.append(l)
  // the marks over/under this letter, once it's written
  let mine = marks.filter { $0.cx >= Double(l.minX) && $0.cx <= Double(l.maxX) }
  order += mine
  marks.removeAll { m in mine.contains { $0.id == m.id } }
}
order += marks // any left over

// time the pen reaches each centre-line pixel
var t = [Double](repeating: -1, count: W * H)
var clock = 0.0
let lift = 45.0 // pen lifted between strokes, in pixels of travel
func neighbours(_ p: Int) -> [Int] {
  let x = p % W, y = p / W
  var r: [Int] = []
  for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
    let nx = x + dx, ny = y + dy
    if nx >= 0 && ny >= 0 && nx < W && ny < H && skel[at(nx, ny)] { r.append(at(nx, ny)) }
  } }
  return r
}
for s in order {
  var pts = comps[s.id].filter { skel[$0] }
  if pts.isEmpty { pts = [comps[s.id][comps[s.id].count / 2]]; skel[pts[0]] = true }
  // start at the right-hand end of the stroke (an endpoint if it has one)
  while let start = pts.filter({ t[$0] < 0 }).max(by: { a, b in
    let ea = neighbours(a).count <= 1, eb = neighbours(b).count <= 1
    if ea != eb { return !ea }
    return a % W < b % W || (a % W == b % W && a / W > b / W)
  }) {
    // depth-first along the centre line, preferring to keep going the same way
    var stack: [(Int, Int, Int)] = [(start, 0, 0)] // pixel, previous dx, previous dy
    t[start] = clock
    while let (p, pdx, pdy) = stack.last {
      let x = p % W, y = p / W
      let next = neighbours(p).filter { t[$0] < 0 }.max { a, b in
        let sa = (a % W - x) * pdx + (a / W - y) * pdy, sb = (b % W - x) * pdx + (b / W - y) * pdy
        return sa < sb
      }
      if let n = next {
        clock += 1
        t[n] = clock
        stack.append((n, n % W - x, n / W - y))
      } else {
        stack.removeLast()
      }
    }
    clock += lift * 0.4 // a short lift inside one shape
  }
  clock += lift
}
let total = clock

// every inked pixel takes the time of the nearest centre-line pixel (breadth-first within the ink)
var pt = [Double](repeating: -1, count: W * H)
var queue: [Int] = []
for i in 0..<(W * H) where skel[i] && t[i] >= 0 { pt[i] = t[i]; queue.append(i) }
queue.sort { pt[$0] < pt[$1] }
var head = 0
while head < queue.count {
  let p = queue[head]; head += 1
  let x = p % W, y = p / W
  for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)] {
    let nx = x + dx, ny = y + dy
    if nx < 0 || ny < 0 || nx >= W || ny >= H { continue }
    let q = at(nx, ny)
    if pt[q] < 0 && alpha[q] > 4 { pt[q] = pt[p]; queue.append(q) }
  }
}

// smooth the timing a little so the wet edge is a clean curve, not a jagged line
for _ in 0..<3 {
  var next = pt
  for y in 1..<(H - 1) { for x in 1..<(W - 1) {
    let i = at(x, y)
    if pt[i] < 0 { continue }
    var sum = 0.0, n = 0.0
    for dy in -2...2 { for dx in -2...2 {
      let nx = x + dx, ny = y + dy
      if nx < 0 || ny < 0 || nx >= W || ny >= H { continue }
      let q = at(nx, ny)
      if pt[q] >= 0 && comp[q] == comp[i] || (comp[i] < 0 && pt[q] >= 0) { sum += pt[q]; n += 1 }
    } }
    if n > 0 { next[i] = sum / n }
  } }
  pt = next
}

// ── frames ───────────────────────────────────────────────────────────────────────
func rgb(_ h: String) -> (Double, Double, Double) {
  let v = Int(h.dropFirst(), radix: 16)!
  return (Double((v >> 16) & 255), Double((v >> 8) & 255), Double(v & 255))
}
let (r, g, b) = rgb(hex)
let soft = total * 0.035 // the wet edge where the ink is still going down
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
for k in 1...frameCount {
  let now = total * Double(k) / Double(frameCount) + (k == frameCount ? soft : 0)
  var px = [UInt8](repeating: 0, count: W * H * 4)
  for i in 0..<(W * H) where alpha[i] > 0 && pt[i] >= 0 {
    let f = min(1, max(0, (now - pt[i]) / soft))
    if f <= 0 { continue }
    let a = Double(alpha[i]) / 255 * f
    px[i * 4] = UInt8(r * a); px[i * 4 + 1] = UInt8(g * a); px[i * 4 + 2] = UInt8(b * a); px[i * 4 + 3] = UInt8(a * 255)
  }
  let data = Data(px)
  let provider = CGDataProvider(data: data as CFData)!
  let img = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
  let rep = NSBitmapImageRep(cgImage: img)
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: String(format: "%@/write_%02d.png", outDir, k)))
}
print("\(frameCount) frames, \(W)x\(H), \(letters.count) letter shapes, \(order.count - letters.count) marks")
