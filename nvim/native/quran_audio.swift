// Gapless recitation player for the Neovim :Quran reader (alif/quran.lua).
//
// The reader plays each surah from one recording and queues it verse by verse: a verse
// is a time range of the surah's file. Ranges are queued back to back on one audio
// engine, so neighbouring verses join exactly where the recording continues, and the
// reader still learns when each verse begins. (A whole file per verse also works.)
//
// Reads commands on stdin, one per line:
//   add <id> <fromMs> <toMs> <path>   queue that range of the file (toMs -1 = to the end)
//   pause | resume
// Prints events on stdout, one per line:
//   start <id>   the range began playing
//   idle         everything queued has finished
//   error <id>   the file couldn't be read (it is skipped)
import AVFoundation
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let engine = AVAudioEngine()
let node = AVAudioPlayerNode()
engine.attach(node)
// One fixed output format. Every range is converted to it, so files with different sample
// rates (the surah recordings and the per-verse ones) can follow each other in the queue.
let output = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
engine.connect(node, to: engine.mainMixerNode, format: output)
var queued: [String] = []  // ids scheduled and not yet finished, in play order
var paused = false
let lock = NSLock()

func emit(_ s: String) { print(s) }

// Read [fromMs, toMs) of the file at `path`, converted to `output`.
func read(_ path: String, _ fromMs: Double, _ toMs: Double) -> AVAudioPCMBuffer? {
  guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
  let fmt = file.processingFormat
  let start = min(AVAudioFramePosition(fromMs / 1000 * fmt.sampleRate), file.length)
  let end = toMs < 0 ? file.length : min(AVAudioFramePosition(toMs / 1000 * fmt.sampleRate), file.length)
  let count = AVAudioFrameCount(max(0, end - start))
  guard count > 0, let raw = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: count) else { return nil }
  file.framePosition = start
  guard (try? file.read(into: raw, frameCount: count)) != nil else { return nil }
  if fmt == output { return raw }
  guard let conv = AVAudioConverter(from: fmt, to: output) else { return nil }
  let cap = AVAudioFrameCount(Double(raw.frameLength) * output.sampleRate / fmt.sampleRate) + 4096
  guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: cap) else { return nil }
  var fed = false
  var err: NSError?
  conv.convert(to: out, error: &err) { _, status in
    if fed { status.pointee = .endOfStream; return nil }
    fed = true
    status.pointee = .haveData
    return raw
  }
  return err == nil ? out : nil
}

func add(_ id: String, _ fromMs: Double, _ toMs: Double, _ path: String) {
  guard let buf = read(path, fromMs, toMs) else {
    emit("error \(id)")
    return
  }
  lock.lock()
  let wasEmpty = queued.isEmpty
  queued.append(id)
  lock.unlock()
  node.scheduleBuffer(buf, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
    lock.lock()
    if !queued.isEmpty { queued.removeFirst() }
    let next = queued.first
    lock.unlock()
    if let n = next { emit("start \(n)") } else { emit("idle") }
  }
  if !engine.isRunning { try? engine.start() }
  if wasEmpty {
    emit("start \(id)")
    if !paused { node.play() }
  }
}

while let line = readLine() {
  let parts = line.split(separator: " ", maxSplits: 4).map(String.init)
  switch parts.first {
  case "add" where parts.count == 5:
    add(parts[1], Double(parts[2]) ?? 0, Double(parts[3]) ?? -1, parts[4])
  case "pause": paused = true; node.pause()
  case "resume": paused = false; node.play()
  default: break
  }
}
exit(0)
