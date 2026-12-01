import AVFoundation
import Foundation
import MediaPlayer
import NaturalLanguage
import Observation
import PixShaftCore

enum NovelSpeechLanguage: String, CaseIterable {
  case automatic = "自动"
  case simplifiedChinese = "普通话（简体）"
  case traditionalChinese = "普通话（繁体）"
  case cantonese = "粤语"
  case japanese = "日语"
  case english = "英语"

  func voice(for sample: String) -> AVSpeechSynthesisVoice? {
    let code: String?
    switch self {
    case .automatic:
      if sample.unicodeScalars.contains(where: { (0x3041...0x30FA).contains($0.value) }) {
        code = "ja-JP"
      } else {
        code = NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue
      }
    case .simplifiedChinese: code = "zh-CN"
    case .traditionalChinese: code = "zh-TW"
    case .cantonese: code = "zh-HK"
    case .japanese: code = "ja-JP"
    case .english: code = "en-US"
    }
    guard let code else { return nil }
    let locale = switch code {
    case "zh-Hans": "zh-CN"
    case "zh-Hant": "zh-TW"
    default: code
    }
    return AVSpeechSynthesisVoice(language: locale)
  }
}

@MainActor
@Observable
final class NovelSpeechPlayer: NSObject, AVSpeechSynthesizerDelegate {
  enum State { case idle, playing, paused }

  private(set) var state = State.idle
  private(set) var blockID: Int?
  private(set) var failure: String?

  @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
  @ObservationIgnored private let audioSession = AVAudioSession.sharedInstance()
  @ObservationIgnored private var segments: [NovelSpeechText.Segment] = []
  @ObservationIgnored private var index = 0
  @ObservationIgnored private var current: AVSpeechUtterance?
  @ObservationIgnored private var voice: AVSpeechSynthesisVoice?
  @ObservationIgnored private var rate = AVSpeechUtteranceDefaultSpeechRate
  @ObservationIgnored private var pitch: Float = 1
  @ObservationIgnored private var title = ""
  @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []

  override init() {
    super.init()
    synthesizer.delegate = self
    synthesizer.usesApplicationAudioSession = true
  }

  func start(
    _ segments: [NovelSpeechText.Segment], title: String, language: NovelSpeechLanguage,
    speed: Double, pitch: Double
  ) throws {
    stop()
    failure = nil
    guard !segments.isEmpty else { throw EmptySpeech() }
    do {
      try audioSession.setCategory(.playback, mode: .spokenAudio)
      try audioSession.setActive(true)
    } catch {
      try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
      throw error
    }
    self.segments = segments
    self.title = title
    index = 0
    configure(language: language, speed: speed, pitch: pitch)
    state = .playing
    installRemoteTargets()
    publishNowPlaying()
    speakNext()
  }

  func configure(language: NovelSpeechLanguage, speed: Double, pitch: Double) {
    let sample = segments.dropFirst(index).prefix(3).map(\.text).joined(separator: " ")
    voice = language.voice(for: String(sample.prefix(1_800)))
    rate = min(AVSpeechUtteranceMaximumSpeechRate, max(
      AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(speed)))
    self.pitch = Float(max(0.5, min(2, pitch)))
  }

  func togglePause() {
    switch state {
    case .playing: pause()
    case .paused: resume()
    case .idle: break
    }
  }

  func interrupt() {
    guard state == .playing else { return }
    pause()
  }

  func stop() {
    guard state != .idle else { return }
    current = nil
    _ = synthesizer.stopSpeaking(at: .immediate)
    finish()
  }

  private func pause() {
    guard state == .playing else { return }
    state = .paused
    _ = synthesizer.pauseSpeaking(at: .immediate)
    publishNowPlaying()
  }

  private func resume() {
    guard state == .paused else { return }
    do {
      try audioSession.setActive(true)
      state = .playing
      if current == nil {
        speakNext()
      } else if !synthesizer.continueSpeaking(), !synthesizer.isSpeaking {
        current = nil
        speakNext()
      }
      if state == .playing { publishNowPlaying() }
    } catch {
      failure = error.localizedDescription
    }
  }

  private func speakNext() {
    guard state == .playing else { return }
    guard segments.indices.contains(index) else {
      finish()
      return
    }
    let segment = segments[index]
    let utterance = AVSpeechUtterance(string: segment.text)
    utterance.voice = voice
    utterance.rate = rate
    utterance.pitchMultiplier = pitch
    utterance.postUtteranceDelay = 0.09
    blockID = segment.blockID
    current = utterance
    synthesizer.speak(utterance)
  }

  private func finish() {
    state = .idle
    blockID = nil
    segments = []
    current = nil
    for (command, target) in remoteTargets { command.removeTarget(target) }
    remoteTargets = []
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func publishNowPlaying() {
    MPNowPlayingInfoCenter.default().nowPlayingInfo = [
      MPMediaItemPropertyTitle: title,
      MPNowPlayingInfoPropertyPlaybackRate: state == .paused ? 0.0 : 1.0,
    ]
  }

  private func installRemoteTargets() {
    let center = MPRemoteCommandCenter.shared()
    let commands: [(MPRemoteCommand, @MainActor (NovelSpeechPlayer) -> Void)] = [
      (center.playCommand, { $0.resume() }),
      (center.pauseCommand, { $0.pause() }),
      (center.togglePlayPauseCommand, { $0.togglePause() }),
      (center.stopCommand, { $0.stop() }),
    ]
    for (command, action) in commands {
      command.isEnabled = true
      let target = command.addTarget { [weak self] _ in
        Task { @MainActor in
          if let self { action(self) }
        }
        return .success
      }
      remoteTargets.append((command, target))
    }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in
      guard let current, ObjectIdentifier(current) == id else { return }
      self.current = nil
      index += 1
      if index == segments.count { finish() } else { speakNext() }
    }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in
      guard let current, ObjectIdentifier(current) == id else { return }
      self.current = nil
      if state != .paused { finish() }
    }
  }

  private struct EmptySpeech: LocalizedError {
    let errorDescription: String? = "当前位置之后没有可朗读的正文。"
  }
}
