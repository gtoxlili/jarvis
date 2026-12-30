import AVFoundation
import Accelerate
import Foundation

// Native full-duplex audio engine for WebSocket realtime voice protocols.
// Enables macOS Voice Processing (hardware AEC) when available, captures Int16 mono PCM
// at the active model's required input sample rate (16kHz or 24kHz), plays 24kHz Int16 mono PCM
// with instant barge-in flush, and computes 16-band input/output spectra for WebGPU Resonance
// and CallInk menu-bar bars.
final class VoiceAudio: @unchecked Sendable {
  struct Spectrum: Sendable {
    let inputLevel: Int      // 0...10 for CallInk
    let outputLevel: Int     // 0...10 for CallInk
    let inputBands: [Float]  // 16 values in 0...1 for Resonance
    let outputBands: [Float] // 16 values in 0...1 for Resonance
  }

  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private let lock = NSLock()

  private let inputSampleRate: Double
  private let outputSampleRate: Double
  private let outputFormat: AVAudioFormat
  private let targetCaptureFormat: AVAudioFormat

  private var converter: AVAudioConverter?
  private var captureBuffer = Data()
  private let chunkBytes: Int // ~40ms PCM16 mono chunk
  private var muted = false
  private var quiet = false
  private var running = false

  private var latestInBands = [Float](repeating: 0, count: 16)
  private var latestOutBands = [Float](repeating: 0, count: 16)
  private var latestInLevel = 0
  private var latestOutLevel = 0
  private var activeBuffers = 0
  private var meterTimer: DispatchSourceTimer?

  var onCapturePCM: ((Data) -> Void)?
  var onSpectrum: ((Spectrum) -> Void)?

  init(inputSampleRate: Int = 16000, outputSampleRate: Int = 24000) {
    self.inputSampleRate = Double(max(8000, inputSampleRate))
    self.outputSampleRate = Double(max(8000, outputSampleRate))
    self.targetCaptureFormat = AVAudioFormat(
      commonFormat: .pcmFormatInt16, sampleRate: self.inputSampleRate, channels: 1,
      interleaved: true)!
    self.outputFormat = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: self.outputSampleRate, channels: 1,
      interleaved: false)!
    // 40ms of Int16 mono PCM = sampleRate * 0.04 * 2 bytes
    self.chunkBytes = max(640, Int(self.inputSampleRate * 0.04) * 2)
  }

  func start() throws {
    lock.lock()
    guard !running else {
      lock.unlock()
      return
    }
    lock.unlock()

    let inputNode = engine.inputNode
    // Best-effort macOS hardware acoustic echo cancellation for full-duplex barge-in.
    try? inputNode.setVoiceProcessingEnabled(true)

    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
    player.volume = quiet ? 0 : 1

    let hwFormat = inputNode.outputFormat(forBus: 0)
    guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
      throw Notice("未检测到可用的麦克风输入设备")
    }
    guard let conv = AVAudioConverter(from: hwFormat, to: targetCaptureFormat) else {
      throw Notice("无法初始化语音采样格式转换")
    }
    self.converter = conv

    let frameSize = AVAudioFrameCount(max(512, Int(hwFormat.sampleRate * 0.03)))
    inputNode.installTap(onBus: 0, bufferSize: frameSize, format: hwFormat) {
      [weak self] buffer, _ in
      self?.handleInput(buffer)
    }

    engine.prepare()
    try engine.start()
    player.play()

    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
    timer.schedule(deadline: .now() + .milliseconds(33), repeating: .milliseconds(33))
    timer.setEventHandler { [weak self] in
      self?.emitSpectrum()
    }
    timer.resume()

    lock.lock()
    running = true
    meterTimer = timer
    lock.unlock()
  }

  func stop() {
    lock.lock()
    guard running else {
      lock.unlock()
      return
    }
    running = false
    let timer = meterTimer
    meterTimer = nil
    captureBuffer.removeAll(keepingCapacity: false)
    activeBuffers = 0
    latestInBands = [Float](repeating: 0, count: 16)
    latestOutBands = [Float](repeating: 0, count: 16)
    latestInLevel = 0
    latestOutLevel = 0
    lock.unlock()

    timer?.cancel()
    engine.inputNode.removeTap(onBus: 0)
    player.stop()
    engine.stop()
    engine.reset()
  }

  func setMuted(_ value: Bool) {
    lock.lock()
    muted = value
    if value {
      captureBuffer.removeAll(keepingCapacity: true)
      latestInLevel = 0
      latestInBands = [Float](repeating: 0, count: 16)
    }
    lock.unlock()
  }

  func setQuiet(_ value: Bool) {
    lock.lock()
    quiet = value
    lock.unlock()
    player.volume = value ? 0 : 1
  }

  // Instant barge-in flush: discard queued assistant audio immediately.
  func flushPlayback() {
    lock.lock()
    let isRunning = running
    activeBuffers = 0
    latestOutLevel = 0
    latestOutBands = [Float](repeating: 0, count: 16)
    lock.unlock()
    guard isRunning else { return }
    player.stop()
    player.reset()
    player.play()
  }

  var isPlayingAudio: Bool {
    lock.lock()
    defer { lock.unlock() }
    return activeBuffers > 0
  }

  // Enqueues raw little-endian Int16 mono PCM audio from the realtime model.
  func enqueueOutputPCM16(_ data: Data) {
    let sampleCount = data.count / 2
    guard sampleCount > 0 else { return }
    lock.lock()
    guard running else {
      lock.unlock()
      return
    }
    lock.unlock()

    guard
      let buffer = AVAudioPCMBuffer(
        pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(sampleCount)),
      let dst = buffer.floatChannelData?[0]
    else { return }
    buffer.frameLength = AVAudioFrameCount(sampleCount)

    var floats = [Float](repeating: 0, count: sampleCount)
    data.withUnsafeBytes { raw in
      let src = raw.bindMemory(to: Int16.self)
      let scale: Float = 1.0 / 32768.0
      for i in 0..<sampleCount {
        let f = Float(Int16(littleEndian: src[i])) * scale
        dst[i] = f
        floats[i] = f
      }
    }

    let (level, bands) = Self.analyze(samples: floats)
    lock.lock()
    activeBuffers += 1
    latestOutLevel = level
    latestOutBands = bands
    lock.unlock()

    player.scheduleBuffer(buffer) { [weak self] in
      guard let self else { return }
      self.lock.lock()
      self.activeBuffers = max(0, self.activeBuffers - 1)
      if self.activeBuffers == 0 {
        self.latestOutLevel = 0
      }
      self.lock.unlock()
    }
  }

  private func handleInput(_ buffer: AVAudioPCMBuffer) {
    lock.lock()
    let isMuted = muted
    let isRunning = running
    let conv = converter
    lock.unlock()
    guard isRunning, !isMuted, let conv else { return }

    let ratio = targetCaptureFormat.sampleRate / buffer.format.sampleRate
    let outCapacity = AVAudioFrameCount(max(64, Int(ceil(Double(buffer.frameLength) * ratio)) + 16))
    guard
      let converted = AVAudioPCMBuffer(
        pcmFormat: targetCaptureFormat, frameCapacity: outCapacity)
    else { return }

    var consumed = false
    var error: NSError?
    let status = conv.convert(to: converted, error: &error) { _, outStatus in
      if consumed {
        outStatus.pointee = .noDataNow
        return nil
      }
      consumed = true
      outStatus.pointee = .haveData
      return buffer
    }
    guard status != .error, error == nil, converted.frameLength > 0,
      let int16Ptr = converted.int16ChannelData?[0]
    else { return }

    let count = Int(converted.frameLength)
    var floats = [Float](repeating: 0, count: count)
    let scale: Float = 1.0 / 32768.0
    for i in 0..<count { floats[i] = Float(int16Ptr[i]) * scale }
    let (level, bands) = Self.analyze(samples: floats)

    let rawBytes = Data(bytes: int16Ptr, count: count * 2)
    var chunks = [Data]()
    lock.lock()
    latestInLevel = level
    latestInBands = bands
    captureBuffer.append(rawBytes)
    while captureBuffer.count >= chunkBytes {
      chunks.append(Data(captureBuffer.prefix(chunkBytes)))
      captureBuffer.removeFirst(chunkBytes)
    }
    let callback = onCapturePCM
    lock.unlock()

    for chunk in chunks { callback?(chunk) }
  }

  private func emitSpectrum() {
    lock.lock()
    if activeBuffers == 0 {
      for i in 0..<16 { latestOutBands[i] *= 0.72 }
    }
    if muted {
      latestInLevel = 0
      for i in 0..<16 { latestInBands[i] *= 0.65 }
    } else {
      for i in 0..<16 { latestInBands[i] *= 0.92 }
    }
    let snapshot = Spectrum(
      inputLevel: latestInLevel,
      outputLevel: quiet ? 0 : latestOutLevel,
      inputBands: latestInBands,
      outputBands: quiet ? [Float](repeating: 0, count: 16) : latestOutBands)
    let handler = onSpectrum
    lock.unlock()
    handler?(snapshot)
  }

  // Fast 16-band energy + RMS analyzer using Accelerate/vDSP.
  private static func analyze(samples: [Float]) -> (Int, [Float]) {
    guard !samples.isEmpty else { return (0, [Float](repeating: 0, count: 16)) }
    var rms: Float = 0
    vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
    let scaled = min(1.0, rms * 5.2)
    let level = min(10, max(0, Int(round(scaled * 10))))

    var bands = [Float](repeating: 0, count: 16)
    let stride = max(1, samples.count / 16)
    for b in 0..<16 {
      let start = b * stride
      let end = min(samples.count, start + stride)
      if start < end {
        var segRMS: Float = 0
        samples.withUnsafeBufferPointer { ptr in
          vDSP_rmsqv(ptr.baseAddress! + start, 1, &segRMS, vDSP_Length(end - start))
        }
        // Subtle spectral tilt across the 16 buckets so the WebGPU field stays lively.
        let shaped = min(1.0, pow(segRMS * 5.8, 0.85))
        bands[b] = shaped
      }
    }
    return (level, bands)
  }
}
