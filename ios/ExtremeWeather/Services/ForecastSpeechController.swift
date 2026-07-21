import AVFoundation
import Foundation

enum ForecastSpeechEngine: String, CaseIterable, Identifiable {
  case system
  case openAI

  var id: String { rawValue }
  var title: String { self == .system ? "端末内TTS" : "AI音声" }
}

@MainActor
final class ForecastSpeechController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
  enum PlaybackState: Equatable {
    case stopped
    case speaking
    case paused
  }

  @Published private(set) var state: PlaybackState = .stopped
  @Published private(set) var currentSectionID: String?
  @Published var rate: Float = 0.48
  @Published var engine: ForecastSpeechEngine = .system
  @Published private(set) var errorMessage: String?

  private let synthesizer = AVSpeechSynthesizer()
  private var sectionByUtterance: [ObjectIdentifier: String] = [:]
  private var aiPlayer: AVAudioPlayer?
  private var aiSections: [ProfessionalForecastSection] = []
  private var aiSectionIndex = 0
  private var aiTask: Task<Void, Never>?

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  func play(_ briefing: ProfessionalForecastBriefing) {
    stop()
    configureAudioSession()
    errorMessage = nil
    if engine == .openAI {
      aiSections = briefing.sections
      aiSectionIndex = 0
      playNextAISection()
      return
    }
    for section in briefing.sections {
      let utterance = AVSpeechUtterance(string: spokenText(section.text))
      utterance.voice = AVSpeechSynthesisVoice(language: "ja-JP")
      utterance.rate = rate
      utterance.pitchMultiplier = 1
      utterance.preUtteranceDelay = 0.12
      utterance.postUtteranceDelay = 0.18
      sectionByUtterance[ObjectIdentifier(utterance)] = section.id
      synthesizer.speak(utterance)
    }
  }

  func pause() {
    if engine == .openAI, aiPlayer?.isPlaying == true {
      aiPlayer?.pause()
      state = .paused
      return
    }
    guard synthesizer.isSpeaking else { return }
    if synthesizer.pauseSpeaking(at: .word) { state = .paused }
  }

  func resume() {
    if engine == .openAI, aiPlayer != nil {
      aiPlayer?.play()
      state = .speaking
      return
    }
    guard synthesizer.isPaused else { return }
    if synthesizer.continueSpeaking() { state = .speaking }
  }

  func stop() {
    aiTask?.cancel()
    aiTask = nil
    aiPlayer?.stop()
    aiPlayer = nil
    aiSections.removeAll()
    aiSectionIndex = 0
    synthesizer.stopSpeaking(at: .immediate)
    sectionByUtterance.removeAll()
    currentSectionID = nil
    state = .stopped
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    let key = ObjectIdentifier(utterance)
    Task { @MainActor [weak self] in
      self?.currentSectionID = self?.sectionByUtterance[key]
      self?.state = .speaking
    }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let key = ObjectIdentifier(utterance)
    Task { @MainActor [weak self] in
      self?.sectionByUtterance.removeValue(forKey: key)
      if self?.sectionByUtterance.isEmpty == true {
        self?.currentSectionID = nil
        self?.state = .stopped
      }
    }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    let key = ObjectIdentifier(utterance)
    Task { @MainActor [weak self] in
      self?.sectionByUtterance.removeValue(forKey: key)
    }
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      aiSectionIndex += 1
      playNextAISection()
    }
  }

  private func playNextAISection() {
    guard aiSectionIndex < aiSections.count else {
      aiPlayer = nil
      currentSectionID = nil
      state = .stopped
      return
    }
    let section = aiSections[aiSectionIndex]
    currentSectionID = section.id
    state = .speaking
    aiTask = Task { [weak self] in
      guard let self else { return }
      do {
        let data = try await OpenAITextToSpeechService.synthesize(self.spokenText(section.text))
        try Task.checkCancellation()
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        player.prepareToPlay()
        aiPlayer = player
        player.play()
      } catch is CancellationError {
        return
      } catch {
        errorMessage = error.localizedDescription
        currentSectionID = nil
        state = .stopped
      }
    }
  }

  private func configureAudioSession() {
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
    try? session.setActive(true)
  }

  private func spokenText(_ value: String) -> String {
    value
      .replacingOccurrences(of: "hPa", with: "ヘクトパスカル")
      .replacingOccurrences(of: "m/s", with: "メートル毎秒")
      .replacingOccurrences(of: "mm", with: "ミリメートル")
      .replacingOccurrences(of: "cm", with: "センチメートル")
      .replacingOccurrences(of: "℃", with: "度")
  }
}
