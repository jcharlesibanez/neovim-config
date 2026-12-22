#!/usr/bin/env python3
"""Linux version of quran_audio.swift, the recitation player for alif/quran.lua.

Same protocol. Commands on stdin, one per line:
  add <id> <fromMs> <toMs> <path>   queue that range of the file (toMs -1 = to the end)
  pause | resume
Events on stdout, one per line: "start <id>", "idle", "error <id>".

Each range is decoded by ffmpeg and written to one mpv as a continuous stream of samples.
A range that carries on where the last one stopped keeps the same decoder, so neighbouring
verses join exactly. mpv's playback position says when each verse is being heard.
"""
import json
import os
import queue
import signal
import socket
import subprocess
import sys
import threading
import time

RATE, FRAME = 44100, 4  # 16-bit stereo
CHUNK = 4096 * FRAME


def emit(line):
    print(line, flush=True)


ours, theirs = socket.socketpair()
mpv = subprocess.Popen(
    ["mpv", "--no-config", "--no-terminal", "--no-video", "--cache=no", "--audio-buffer=0.2",
     "--demuxer=rawaudio", "--demuxer-rawaudio-rate=%d" % RATE, "--demuxer-rawaudio-channels=stereo",
     "--demuxer-rawaudio-format=s16le", "--input-ipc-client=fd://%d" % theirs.fileno(), "-"],
    stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, pass_fds=[theirs.fileno()])
theirs.close()

lock = threading.Lock()
todo = queue.Queue()
marks = []   # [id, first frame, end frame or None while still decoding], in play order
written = 0  # frames handed to mpv


class Decoder:
    """ffmpeg reading one file from one position onwards."""
    def __init__(self, path, from_ms):
        self.path, self.frame = path, round(from_ms * RATE / 1000)
        self.proc = subprocess.Popen(
            ["ffmpeg", "-nostdin", "-v", "error", "-ss", "%.3f" % (from_ms / 1000), "-i", path,
             "-f", "s16le", "-ac", "2", "-ar", str(RATE), "-"], stdout=subprocess.PIPE)

    def read(self, frames):
        data = self.proc.stdout.read(frames * FRAME)
        self.frame += len(data) // FRAME
        return data

    def close(self):
        self.proc.kill()
        self.proc.wait()


def write(data):
    global written
    mpv.stdin.write(data)
    mpv.stdin.flush()
    with lock:
        written += len(data) // FRAME


def feed():
    decoder = None
    while True:
        ident, from_ms, to_ms, path = todo.get()
        start = round(from_ms * RATE / 1000)
        if not (decoder and decoder.path == path and decoder.frame == start):
            if decoder:
                decoder.close()
            decoder = Decoder(path, from_ms)
        end = None if to_ms < 0 else round(to_ms * RATE / 1000)
        with lock:
            mark = [ident, written, None]
            marks.append(mark)
        while end is None or decoder.frame < end:
            data = decoder.read(CHUNK // FRAME if end is None else min(CHUNK // FRAME, end - decoder.frame))
            if not data:
                break
            write(data)
        with lock:
            mark[2] = written
            if mark[2] == mark[1]:
                marks.remove(mark)
                emit("error %s" % ident)
        if todo.empty():  # a little silence, so mpv isn't left holding the last samples
            write(bytes(RATE // 2 * FRAME))


replies = ours.makefile("r")


def command(*args):
    ours.sendall((json.dumps({"command": args, "request_id": 1}) + "\n").encode())
    for line in replies:
        reply = json.loads(line)
        if reply.get("request_id") == 1:
            return reply.get("data")
    raise SystemExit  # mpv is gone


paused = queue.Queue()
started = None  # the last range reported as playing


def watch():
    try:
        while True:
            while not paused.empty():
                command("set_property", "pause", paused.get())
            position = command("get_property", "time-pos")
            if position is not None:
                report(position * RATE)
            time.sleep(0.03)
    finally:  # mpv died: quit too, so the reader notices
        mpv.kill()
        os._exit(1)


def report(heard):
    """Say which range is being heard, and "idle" once the last one has ended."""
    global started
    with lock:
        while marks and marks[0][2] is not None and heard >= marks[0][2] - RATE * 0.05:
            done = marks.pop(0)
            if started != done[0]:  # too short to have been seen starting
                emit("start %s" % done[0])
            if not marks and todo.empty():
                emit("idle")
        if marks and started != marks[0][0] and heard >= marks[0][1]:
            started = marks[0][0]
            emit("start %s" % started)


def quit_player(*_):
    mpv.kill()
    sys.exit(0)


signal.signal(signal.SIGTERM, quit_player)
threading.Thread(target=feed, daemon=True).start()
threading.Thread(target=watch, daemon=True).start()
try:
    for line in sys.stdin:
        parts = line.rstrip("\n").split(" ", 4)
        if parts[0] == "add" and len(parts) == 5:
            todo.put((parts[1], float(parts[2]), float(parts[3]), parts[4]))
        elif parts[0] in ("pause", "resume"):
            paused.put(parts[0] == "pause")
finally:
    mpv.kill()
