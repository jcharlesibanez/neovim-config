// Gapless verse player for the Neovim :Quran reader (alif/quran.lua).
//
// The recitation comes as one MP3 per verse. Playing each with its own `afplay` left a
// pause and a click between verses while a new process opened the audio device. This
// keeps one audio engine open and queues the files back to back on it, so a surah
// plays as one continuous recording.
//
// Reads commands on stdin, one per line:
//   add <id> <path>   queue a file after the ones already queued
//   pause | resume
// Prints events on stdout, one per line:
//   start <id>   the file began playing
//   idle         everything queued has finished
//   error <id>   the file couldn't be opened (it is skipped)
import AVFoundation
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let engine = AVAudioEngine()
let node = AVAudioPlayerNode()
engine.attach(node)
var connected: AVAudioFormat? = nil
var queued: [String] = []  // ids scheduled and not yet finished, in play order
var paused = false
let lock = NSLock()

func emit(_ s: String) { print(s) }

// All files come from one recording set, so they share a format. The node is
// (re)connected only while nothing is queued, since that resets it.
func connect(_ format: AVAudioFormat) {
  if let c = connected, c == format { return }
  node.stop()
  engine.connect(node, to: engine.mainMixerNode, format: format)
  connected = format
}

func add(_ id: String, _ path: String) {
  guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else {
    emit("error \(id)")
    return
  }
  lock.lock()
  let wasEmpty = queued.isEmpty
  if wasEmpty { connect(file.processingFormat) }
  queued.append(id)
  lock.unlock()
  node.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in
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
  let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
  switch parts.first {
  case "add" where parts.count == 3: add(parts[1], parts[2])
  case "pause": paused = true; node.pause()
  case "resume": paused = false; node.play()
  default: break
  }
}
exit(0)
