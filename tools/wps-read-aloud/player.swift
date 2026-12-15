import AVFoundation
import Foundation

// A little-endian frame count precedes each PCM16 (24 kHz mono) buffer.
// A zero frame count is followed by a Float32 playback-rate command.
// UInt32.max is followed by a pause flag (1 = pause, 0 = resume).
// One player node queues every buffer in order on the same audio timeline.
final class SpeechPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private let queue = DispatchQueue(label: "wps-read-aloud.audio")
    private let completed = DispatchSemaphore(value: 0)
    private let timer: DispatchSourceTimer
    private var sent = 0
    private var played = 0
    private var queuedFrames: Int64 = 0
    private var playedFrames: Int64 = 0
    private var frameBase: Int64 = 0
    private var paused = false

    init(rate: Float) throws {
        timer = DispatchSource.makeTimerSource(queue: queue)
        engine.attach(node)
        engine.attach(timePitch)
        engine.connect(node, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        timePitch.rate = rate
        try engine.start()
        timer.schedule(deadline: .now(), repeating: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.reportPosition() }
        timer.resume()
    }

    func setRate(_ rate: Float) {
        queue.sync { timePitch.rate = rate }
    }

    func setPaused(_ value: Bool) {
        queue.sync {
            if value != paused {
                if value {
                    if node.isPlaying {
                        reportPosition()
                        node.pause()
                    }
                } else if sent > played {
                    node.play()
                }
                paused = value
            }
            send("paused \(paused ? 1 : 0)")
        }
    }

    private func send(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private func reportPosition() {
        guard engine.isRunning else { exit(1) }
        guard !paused, let renderTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: renderTime) else { return }
        let frame = min(queuedFrames, max(playedFrames, frameBase + playerTime.sampleTime))
        send("position \(frame)")
    }

    func enqueue(_ pcm: Data, frames: UInt32) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { throw PlayerError.buffer }
        buffer.frameLength = frames
        pcm.withUnsafeBytes { raw in
            for index in 0..<Int(frames) {
                let sample = raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                samples[index] = Float(Int16(littleEndian: sample)) / 32_768
            }
        }
        queue.sync {
            if sent == played && sent > 0 {
                // Resume on a fresh timeline after a network underrun.
                node.stop()
                frameBase = playedFrames
            }
            sent += 1
            queuedFrames += Int64(frames)
            let segment = sent
            let end = queuedFrames
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                self?.queue.async { [weak self] in
                    guard let self = self else { return }
                    self.played = max(self.played, segment)
                    self.playedFrames = max(self.playedFrames, end)
                    self.send("played \(segment)")
                    self.completed.signal()
                }
            }
            if !paused && !node.isPlaying {
                node.play()
            }
        }
    }

    func finish() {
        while queue.sync(execute: { !paused && played < sent }) {
            completed.wait()
        }
        queue.sync {
            timer.cancel()
            node.stop()
            engine.stop()
        }
    }
}

enum PlayerError: Error {
    case buffer, input
}

func readBytes(_ length: Int) throws -> Data {
    var bytes = Data()
    while bytes.count < length {
        guard let part = try FileHandle.standardInput.read(upToCount: length - bytes.count),
              !part.isEmpty else { break }
        bytes.append(part)
    }
    return bytes
}

func readWord(_ bytes: Data) throws -> UInt32 {
    guard bytes.count == 4 else { throw PlayerError.input }
    return bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
}

do {
    let rate = CommandLine.arguments.dropFirst().first.flatMap(Float.init) ?? 1
    guard (0.5...2).contains(rate) else { throw PlayerError.input }
    let player = try SpeechPlayer(rate: rate)
    while true {
        let header = try readBytes(4)
        if header.isEmpty { break }
        let frames = try readWord(header)
        if frames == UInt32.max {
            let flag = try readWord(readBytes(4))
            guard flag <= 1 else { throw PlayerError.input }
            player.setPaused(flag == 1)
            continue
        }
        if frames == 0 {
            let rate = Float(bitPattern: try readWord(readBytes(4)))
            guard (0.5...2).contains(rate) else { throw PlayerError.input }
            player.setRate(rate)
            continue
        }
        guard frames <= 24_000 * 180 else { throw PlayerError.input }
        let pcm = try readBytes(Int(frames) * 2)
        guard pcm.count == Int(frames) * 2 else { throw PlayerError.input }
        try player.enqueue(pcm, frames: frames)
    }
    player.finish()
} catch {
    FileHandle.standardError.write(Data("WPS Read Aloud player: \(error)\n".utf8))
    exit(1)
}
