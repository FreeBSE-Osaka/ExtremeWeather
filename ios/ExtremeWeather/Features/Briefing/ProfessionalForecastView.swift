import AVKit
import SwiftUI
import UIKit

struct ProfessionalForecastView: View {
  @Environment(\.weatherAPIClient) private var api
  @StateObject private var locationStore = MonitoringLocationStore.shared
  @StateObject private var speech = ForecastSpeechController()
  @State private var mode: ProfessionalForecastMode = .flash
  @State private var briefing: ProfessionalForecastBriefing?
  @State private var phase: ForecastBriefingLoadPhase = .loading
  @State private var showsTelevisionSlides = false
  @State private var generatedSlideImages: [String: UIImage] = [:]
  @State private var generatedVideoURL: URL?
  @State private var videoGenerationPhase: ForecastSlideVideoGenerationPhase = .idle
  @State private var videoGenerationWarning: String?

  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Label("専門天気解説", systemImage: "waveform.and.magnifyingglass")
            .font(.title3.weight(.bold))
          Text("危険度・確信度・数値・時刻はアプリが固定し、文章部分だけを定型整理します。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Label("本文は外部AI未使用・画像とAI音声は任意", systemImage: "checkmark.shield")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.green)
        }
        .padding(.vertical, 4)
      }

      Section("解説モード") {
        Picker("長さと対象", selection: $mode) {
          ForEach(ProfessionalForecastMode.allCases.filter { $0 != .regional3D }) { item in
            Label(item.title, systemImage: item.systemImage).tag(item)
          }
        }
        .pickerStyle(.menu)
      }

      if locationStore.snapshot == nil {
        Section {
          ContentUnavailableView(
            "監視地点が未設定です",
            systemImage: "location.slash",
            description: Text("設定画面でGPSまたは手動の監視地点を設定してください。")
          )
        }
      } else {
        content
      }
    }
    .navigationTitle("専門解説")
    .task(id: loadTaskID) {
      await load()
    }
    .onDisappear {
      speech.stop()
    }
    .fullScreenCover(isPresented: $showsTelevisionSlides) {
      if let briefing, let generatedVideoURL {
        ForecastSlideVideoPlayerView(
          briefing: briefing,
          videoURL: generatedVideoURL,
          speechEngine: speech.engine
        )
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    switch phase {
    case .loading:
      Section {
        HStack(spacing: 10) {
          ProgressView()
          Text("事実と根拠を整理中")
        }
      }
    case .failed(let message):
      Section {
        ContentUnavailableView(
          "解説を生成できません",
          systemImage: "exclamationmark.triangle",
          description: Text(message)
        )
        Button("再読み込み") { Task { await load() } }
      }
    case .loaded:
      if let briefing {
        briefingHeader(briefing)
        speechControls(briefing)
        Section("ビジュアル解説") {
          NavigationLink {
            Regional3DWeatherView(tourBriefing: briefing, autoStartsTour: true)
          } label: {
            Label("3D遊覧付き解説を開始", systemImage: "cube.transparent.fill")
          }
          Text("西太平洋3Dに移動し、解説の話題に合わせて遊覧視点と予報時刻を自動で切り替えます。")
            .font(.caption)
            .foregroundStyle(.secondary)

          Button {
            Task { await generateTelevisionVideo(briefing) }
          } label: {
            Label(
              videoGenerationPhase.isBusy ? "解説スライド動画を生成中" : "解説スライド動画を生成",
              systemImage: "wand.and.stars.inverse"
            )
          }
          .buttonStyle(.borderedProminent)
          .disabled(videoGenerationPhase.isBusy)

          if videoGenerationPhase.isBusy {
            HStack(spacing: 10) {
              ProgressView()
              Text(videoGenerationPhase.statusText)
            }
            .font(.caption.weight(.semibold))
          } else if case .failed(let message) = videoGenerationPhase {
            Label(message, systemImage: "exclamationmark.triangle.fill")
              .font(.caption)
              .foregroundStyle(.red)
          } else if generatedVideoURL != nil {
            Label("解説スライド動画を生成しました", systemImage: "checkmark.circle.fill")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.green)
          }
          if let videoGenerationWarning {
            Label(videoGenerationWarning, systemImage: "exclamationmark.triangle.fill")
              .font(.caption)
              .foregroundStyle(.orange)
          }

          Button {
            showsTelevisionSlides = true
          } label: {
            Label("生成した動画を再生", systemImage: "play.rectangle.fill")
          }
          .buttonStyle(.bordered)
          .disabled(generatedVideoURL == nil || videoGenerationPhase.isBusy)

          Text("GPT Image 2で各ページを作成してから16:9の動画へ書き出します。再生時は選択中の音声エンジンで解説も開始します。")
            .font(.caption)
            .foregroundStyle(.secondary)
          Text("ボタン操作を画像生成の同意として、最大\(televisionSlideCount(briefing))回のOpenAI API通信・待ち時間・画像生成料金が発生します。画像はAI生成イメージであり、公式天気図ではありません。")
            .font(.caption2)
            .foregroundStyle(.orange)
        }
        Section("解説") {
          ForEach(briefing.sections) { section in
            ForecastNarrativeSection(
              section: section,
              isSpeaking: speech.currentSectionID == section.id
            )
          }
        }
        Section("固定された事実") {
          ForEach(briefing.facts) { fact in
            ForecastFactRow(fact: fact)
          }
        }
      }
    }
  }

  private func briefingHeader(_ briefing: ProfessionalForecastBriefing) -> some View {
    Section("生成状態") {
      LabeledContent("地点", value: briefing.locationName)
      LabeledContent("生成", value: briefing.generatedAt.formatted(date: .abbreviated, time: .shortened))
      LabeledContent("有効期限", value: briefing.validUntil.formatted(date: .abbreviated, time: .shortened))
      LabeledContent("文章処理", value: briefing.generatorLabel)
      if briefing.isStale || Date() > briefing.validUntil {
        Label("保存データが古いため、最新情報として扱わないでください。", systemImage: "clock.badge.exclamationmark")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.orange)
      }
    }
  }

  private func speechControls(_ briefing: ProfessionalForecastBriefing) -> some View {
    Section("日本語音声") {
      Picker("音声エンジン", selection: $speech.engine) {
        ForEach(ForecastSpeechEngine.allCases) { engine in
          Text(engine.title).tag(engine)
        }
      }
      .pickerStyle(.segmented)
      .onChange(of: speech.engine) { _, _ in speech.stop() }

      HStack(spacing: 10) {
        Button {
          speech.play(briefing)
        } label: {
          Label("再生", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)

        Button {
          speech.state == .paused ? speech.resume() : speech.pause()
        } label: {
          Label(speech.state == .paused ? "再開" : "一時停止", systemImage: speech.state == .paused ? "play" : "pause")
        }
        .buttonStyle(.bordered)
        .disabled(speech.state == .stopped)

        Button(role: .destructive) {
          speech.stop()
        } label: {
          Image(systemName: "stop.fill")
        }
        .buttonStyle(.bordered)
        .disabled(speech.state == .stopped)
        .accessibilityLabel("読み上げを停止")
      }

      HStack {
        Text("速度")
        Slider(value: $speech.rate, in: 0.36...0.60, step: 0.04)
        Text(String(format: "%.1fx", speechRateLabel))
          .font(.caption.monospacedDigit())
          .frame(width: 38)
      }
      Text("読み上げ原稿は端末にキャッシュされます。音声はiOSの日本語音声を端末内で合成します。")
        .font(.caption)
        .foregroundStyle(.secondary)
      if speech.engine == .openAI {
        Label("AI生成音声です。OpenAI API通信と利用料金が発生します。", systemImage: "sparkles")
          .font(.caption)
          .foregroundStyle(.orange)
      }
      if let error = speech.errorMessage {
        Text(error)
          .font(.caption)
          .foregroundStyle(.red)
      }
    }
  }

  private var speechRateLabel: Double {
    Double(speech.rate / 0.48)
  }

  private var loadTaskID: String {
    "\(locationStore.snapshot?.id ?? "none")|\(mode.rawValue)"
  }

  private func load() async {
    guard let location = locationStore.snapshot else {
      briefing = nil
      phase = .loaded
      return
    }
    speech.stop()
    generatedVideoURL = nil
    videoGenerationPhase = .idle
    videoGenerationWarning = nil
    phase = .loading
    do {
      let fetched = try await api.fetchStorms()
      let previewIDs = Set(StormSummary.previewCases.map(\.id))
      let officialStorms = fetched.filter { !previewIDs.contains($0.id) }
      briefing = try await ProfessionalForecastService.load(
        mode: mode,
        location: location,
        storms: officialStorms
      )
      phase = .loaded
    } catch is CancellationError {
      return
    } catch {
      if let cached = ProfessionalForecastService.cached(mode: mode, location: location) {
        briefing = cached
        phase = .loaded
      } else {
        briefing = nil
        phase = .failed(error.localizedDescription)
      }
    }
  }

  private func televisionSlideCount(_ briefing: ProfessionalForecastBriefing) -> Int {
    briefing.sections.count + (briefing.facts.contains(where: \.isAvailable) ? 3 : 2)
  }

  @MainActor
  private func generateTelevisionVideo(_ briefing: ProfessionalForecastBriefing) async {
    guard !videoGenerationPhase.isBusy else { return }
    let slides = televisionSlides(for: briefing)
    let missingSlides = slides.filter { generatedSlideImages[$0.id] == nil }
    videoGenerationWarning = nil
    videoGenerationPhase = .generatingImages(0, missingSlides.count)
    do {
      for (index, slide) in missingSlides.enumerated() {
        try Task.checkCancellation()
        do {
          let result = try await OpenAIBriefingImageService.generate(
            briefing: briefing,
            slideTitle: slide.title,
            slideBody: slide.body,
            slideEyebrow: slide.eyebrow
          )
          guard let image = UIImage(data: result.imageData) else {
            throw OpenAIWeatherAnalysisError.invalidImage
          }
          generatedSlideImages[slide.id] = image
          videoGenerationPhase = .generatingImages(index + 1, missingSlides.count)
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          videoGenerationWarning = "AI画像を生成できなかったため、未生成ページは字幕付き背景で動画化しました。"
          break
        }
      }

      let frames = slides.map { slide in
        ForecastSlideVideoFrame(
          id: slide.id,
          eyebrow: slide.eyebrow,
          title: slide.title,
          body: slide.body,
          footnote: slide.footnote,
          symbol: slide.symbol,
          tint: UIColor(slide.tint),
          image: generatedSlideImages[slide.id]
        )
      }
      videoGenerationPhase = .rendering(0, frames.count)
      generatedVideoURL = try await ForecastSlideVideoService.generate(
        frames: frames,
        briefingID: briefing.id
      ) { current, total in
        videoGenerationPhase = .rendering(current, total)
      }
      videoGenerationPhase = .ready
    } catch is CancellationError {
      videoGenerationPhase = .idle
    } catch {
      generatedVideoURL = nil
      videoGenerationPhase = .failed(error.localizedDescription)
    }
  }
}

private struct TelevisionForecastSlidesView: View {
  @Environment(\.dismiss) private var dismiss
  @StateObject private var speech = ForecastSpeechController()
  @State private var page = 0
  @State private var didStart = false
  @State private var isGeneratingImages = false
  @State private var generatedImageCount = 0
  @State private var generatingSlideID: String?
  @State private var imageGenerationError: String?
  let briefing: ProfessionalForecastBriefing
  @Binding var generatedImages: [String: UIImage]

  private var slides: [TelevisionForecastSlide] {
    televisionSlides(for: briefing)
  }

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      TabView(selection: $page) {
        ForEach(Array(slides.enumerated()), id: \.element.id) { index, slide in
          TelevisionForecastSlideCard(
            slide: slide,
            image: generatedImages[slide.id],
            isGenerating: generatingSlideID == slide.id,
            page: index + 1,
            count: slides.count
          )
            .tag(index)
        }
      }
      .tabViewStyle(.page(indexDisplayMode: .never))

      VStack {
        HStack(spacing: 12) {
          Button { dismiss() } label: {
            Image(systemName: "xmark").font(.headline).padding(12).background(.black.opacity(0.46), in: Circle())
          }
          Spacer()
          Picker("音声", selection: $speech.engine) {
            ForEach(ForecastSpeechEngine.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.menu)
          .tint(.white)
          Button {
            speech.state == .stopped ? speech.play(briefing) : speech.stop()
          } label: {
            Label(speech.state == .stopped ? "解説再生" : "停止", systemImage: speech.state == .stopped ? "play.fill" : "stop.fill")
              .padding(.horizontal, 12).padding(.vertical, 9)
              .background(.black.opacity(0.46), in: Capsule())
          }
        }
        .foregroundStyle(.white)
        .padding()
        Spacer()
        VStack(spacing: 5) {
          if isGeneratingImages {
            Label("GPT Image 2  \(generatedImageCount) / \(slides.count)", systemImage: "photo.badge.sparkles")
          }
          Label("AI生成イメージ・公式情報を確認", systemImage: "exclamationmark.triangle.fill")
          if let imageGenerationError {
            Text(imageGenerationError).lineLimit(2)
          }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(imageGenerationError == nil ? Color.white : Color.orange)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 12))
        .padding()
      }
    }
    .onChange(of: speech.currentSectionID) { _, sectionID in
      guard let sectionID, let index = slides.firstIndex(where: { $0.id == sectionID }) else { return }
      withAnimation(.easeInOut(duration: 0.45)) { page = index }
    }
    .task {
      guard !didStart else { return }
      didStart = true
      speech.play(briefing)
      await generateMissingImages()
    }
    .onDisappear { speech.stop() }
  }

  @MainActor
  private func generateMissingImages() async {
    let missingSlides = slides.filter { generatedImages[$0.id] == nil }
    generatedImageCount = slides.count - missingSlides.count
    guard !missingSlides.isEmpty else { return }
    isGeneratingImages = true
    imageGenerationError = nil
    defer {
      isGeneratingImages = false
      generatingSlideID = nil
    }
    for slide in missingSlides {
      guard !Task.isCancelled else { return }
      generatingSlideID = slide.id
      do {
        let result = try await OpenAIBriefingImageService.generate(
          briefing: briefing,
          slideTitle: slide.title,
          slideBody: slide.body,
          slideEyebrow: slide.eyebrow
        )
        guard let image = UIImage(data: result.imageData) else {
          throw OpenAIWeatherAnalysisError.invalidImage
        }
        generatedImages[slide.id] = image
        generatedImageCount += 1
      } catch {
        imageGenerationError = "\(slide.title): \(error.localizedDescription)"
        return
      }
    }
  }

  private func symbol(for cue: ForecastTourCue?) -> String {
    televisionSymbol(for: cue)
  }

  private func tint(for cue: ForecastTourCue?) -> Color {
    televisionTint(for: cue)
  }
}

private func televisionSlides(for briefing: ProfessionalForecastBriefing) -> [TelevisionForecastSlide] {
  var result = [TelevisionForecastSlide(
      id: "opening",
      eyebrow: "EXTREME WEATHER BRIEFING",
      title: briefing.locationName,
      body: "\(briefing.mode.title)\n\(briefing.generatedAt.formatted(date: .long, time: .shortened))",
      footnote: briefing.isStale ? "保存データです。最新情報として扱わないでください。" : "取得済みデータから構成",
      symbol: "cloud.sun.fill",
      tint: .cyan
    )]
    let availableFacts = briefing.facts.filter(\.isAvailable)
    if !availableFacts.isEmpty {
      result.append(TelevisionForecastSlide(
        id: "facts",
        eyebrow: "OBSERVATION & GUIDANCE",
        title: "いま押さえる数値",
        body: availableFacts.prefix(5).map { "\($0.label)  \($0.value)" }.joined(separator: "\n"),
        footnote: availableFacts.prefix(3).map(\.sourceName).joined(separator: " / "),
        symbol: "gauge.with.dots.needle.67percent",
        tint: .blue
      ))
    }
    result.append(contentsOf: briefing.sections.map { section in
      TelevisionForecastSlide(
        id: section.id,
        eyebrow: section.forecastHour.map { "FORECAST +\($0)H" } ?? "WEATHER ANALYSIS",
        title: section.title,
        body: section.text,
        footnote: section.evidence.first.map {
          "根拠: \($0.dataName) / 確信度: \($0.confidence) / 不確実性: \($0.uncertainty)"
        } ?? "利用可能な資料から整理",
        symbol: televisionSymbol(for: section.tourCue),
        tint: televisionTint(for: section.tourCue)
      )
    })
    result.append(TelevisionForecastSlide(
      id: "closing",
      eyebrow: "SAFETY CHECK",
      title: "最後に公式情報を確認",
      body: "警報・注意報、台風情報、避難情報は気象庁と自治体の最新発表を確認してください。",
      footnote: "この解説は観測・判断を補助するもので、公式情報を置き換えません。",
      symbol: "checkmark.shield.fill",
      tint: .orange
    ))
  return result
}

private func televisionSymbol(for cue: ForecastTourCue?) -> String {
  switch cue {
    case .cyclone: "tropicalstorm"
    case .clouds: "cloud.fill"
    case .precipitation: "cloud.heavyrain.fill"
    case .monitoringLocation: "location.fill"
    case .forecastTime: "clock.fill"
    default: "map.fill"
  }
}

private func televisionTint(for cue: ForecastTourCue?) -> Color {
  switch cue {
    case .cyclone: .purple
    case .clouds: .cyan
    case .precipitation: .blue
    case .monitoringLocation: .green
    case .forecastTime: .orange
    default: .teal
  }
}

private enum ForecastSlideVideoGenerationPhase: Equatable {
  case idle
  case generatingImages(Int, Int)
  case rendering(Int, Int)
  case ready
  case failed(String)

  var isBusy: Bool {
    switch self {
    case .generatingImages, .rendering: true
    default: false
    }
  }

  var statusText: String {
    switch self {
    case .generatingImages(let current, let total):
      total == 0 ? "画像を確認中" : "GPT Image 2  \(current) / \(total)"
    case .rendering(let current, let total):
      "動画を書き出し中  \(current) / \(total)"
    default: ""
    }
  }
}

private struct ForecastSlideVideoPlayerView: View {
  @Environment(\.dismiss) private var dismiss
  @StateObject private var speech = ForecastSpeechController()
  @State private var player: AVPlayer
  @State private var didStartNarration = false
  let briefing: ProfessionalForecastBriefing
  let speechEngine: ForecastSpeechEngine

  init(briefing: ProfessionalForecastBriefing, videoURL: URL, speechEngine: ForecastSpeechEngine) {
    self.briefing = briefing
    self.speechEngine = speechEngine
    _player = State(initialValue: AVPlayer(url: videoURL))
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.black.ignoresSafeArea()
      VideoPlayer(player: player)
        .ignoresSafeArea()
        .allowsHitTesting(false)
      Button {
        dismiss()
      } label: {
        Image(systemName: "xmark")
          .font(.headline)
          .foregroundStyle(.white)
          .padding(13)
          .background(.black.opacity(0.62), in: Circle())
      }
      .padding()
    }
    .task {
      speech.engine = speechEngine
      await player.seek(to: .zero)
      player.play()
      let slides = televisionSlides(for: briefing)
      let firstNarratedID = briefing.sections.first?.id
      let prefixCount = slides.firstIndex(where: { $0.id == firstNarratedID }) ?? 0
      let leadIn = min(max(Double(prefixCount) * 2.2, 1.8), 4.4)
      if leadIn > 0 {
        try? await Task.sleep(for: .seconds(leadIn))
      }
      guard !Task.isCancelled else { return }
      if let firstNarratedID {
        await showSlide(firstNarratedID)
      }
      didStartNarration = true
      speech.play(briefing)
    }
    .onChange(of: speech.currentSectionID) { _, sectionID in
      guard let sectionID else { return }
      Task { await showSlide(sectionID) }
    }
    .onChange(of: speech.state) { _, state in
      guard didStartNarration, state == .stopped else { return }
      Task { await showSlide("closing") }
    }
    .onDisappear {
      player.pause()
      speech.stop()
    }
  }

  @MainActor
  private func showSlide(_ id: String) async {
    let slides = televisionSlides(for: briefing)
    guard let targetIndex = slides.firstIndex(where: { $0.id == id }) else { return }
    let seconds = slides.prefix(targetIndex).reduce(0.0) {
      $0 + ForecastSlideVideoService.durationSeconds(forBody: $1.body)
    }
    await player.seek(
      to: CMTime(seconds: seconds, preferredTimescale: 600),
      toleranceBefore: .zero,
      toleranceAfter: .zero
    )
    player.pause()
  }
}

private struct TelevisionForecastSlide: Identifiable {
  let id: String
  let eyebrow: String
  let title: String
  let body: String
  let footnote: String
  let symbol: String
  let tint: Color
}

private struct TelevisionForecastSlideCard: View {
  let slide: TelevisionForecastSlide
  let image: UIImage?
  let isGenerating: Bool
  let page: Int
  let count: Int

  var body: some View {
    ZStack {
      LinearGradient(
        colors: [slide.tint.opacity(0.82), Color(red: 0.02, green: 0.08, blue: 0.16), .black],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
      if let image {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
          .ignoresSafeArea()
          .overlay(Color.black.opacity(0.42))
      }
      if isGenerating, image == nil {
        ProgressView()
          .tint(.white)
          .scaleEffect(1.25)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
          .padding(.top, 92)
          .padding(.trailing, 28)
      }
      Circle()
        .fill(slide.tint.opacity(0.28))
        .frame(width: 420, height: 420)
        .blur(radius: 24)
        .offset(x: 150, y: -260)
      VStack(alignment: .leading, spacing: 22) {
        Spacer(minLength: 90)
        HStack {
          Text(slide.eyebrow).font(.caption.weight(.black)).tracking(1.5)
          Spacer()
          Text("\(page) / \(count)").font(.caption.monospacedDigit())
        }
        .foregroundStyle(.white.opacity(0.8))
        Image(systemName: slide.symbol)
          .font(.system(size: 58, weight: .bold))
          .symbolRenderingMode(.hierarchical)
          .foregroundStyle(.white)
        Text(slide.title)
          .font(.system(size: 38, weight: .black, design: .rounded))
          .minimumScaleFactor(0.72)
        Text(slide.body)
          .font(.title3.weight(.semibold))
          .lineSpacing(8)
        Spacer()
        Text(slide.footnote)
          .font(.caption)
          .foregroundStyle(.white.opacity(0.72))
          .padding(.bottom, 94)
      }
      .foregroundStyle(.white)
      .padding(.horizontal, 30)
    }
    .ignoresSafeArea()
  }
}

private enum ForecastBriefingLoadPhase: Equatable {
  case loading
  case loaded
  case failed(String)
}

private struct ForecastNarrativeSection: View {
  var section: ProfessionalForecastSection
  var isSpeaking: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(section.title)
          .font(.headline)
        Spacer()
        if isSpeaking {
          Label("読み上げ中", systemImage: "waveform")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.blue)
        }
      }
      Text(section.text)
        .font(.body)

      if let cue = section.tourCue {
        HStack(spacing: 8) {
          Label("3D: \(tourCueTitle(cue))", systemImage: "cube.transparent")
          if let forecastHour = section.forecastHour {
            Text("+\(forecastHour)時間")
          }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
      }

      DisclosureGroup("根拠を表示") {
        ForEach(section.evidence) { evidence in
          VStack(alignment: .leading, spacing: 4) {
            LabeledContent("使用データ", value: evidence.dataName)
            LabeledContent("取得元", value: evidence.sourceName)
            if let time = evidence.dataTime {
              LabeledContent("データ時刻", value: time.formatted(date: .abbreviated, time: .shortened))
            }
            LabeledContent("判断理由", value: evidence.reason)
            LabeledContent("確信度", value: evidence.confidence)
            LabeledContent("前回から", value: evidence.change)
            Text("不確実性: \(evidence.uncertainty)")
              .foregroundStyle(.orange)
          }
          .font(.caption)
          .padding(.vertical, 4)
        }
      }
      .font(.caption.weight(.semibold))
    }
    .padding(.vertical, 5)
  }

  private func tourCueTitle(_ cue: ForecastTourCue) -> String {
    switch cue {
    case .overview: "俯瞰"
    case .cyclone: "台風・擾乱"
    case .monitoringLocation: "監視地点"
    case .clouds: "雲"
    case .precipitation: "降水"
    case .forecastTime: "予報時刻"
    }
  }
}

private struct ForecastFactRow: View {
  var fact: ProfessionalForecastFact

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(fact.kind.rawValue)
          .font(.caption.weight(.semibold))
          .foregroundStyle(fact.isAvailable ? .blue : .secondary)
        Spacer()
        Text(fact.confidence)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      Text(fact.label)
        .font(.headline)
      Text(fact.value)
        .font(.subheadline)
      HStack {
        Text(fact.sourceName)
        if let time = fact.dataTime {
          Text(time.formatted(date: .abbreviated, time: .shortened))
        }
      }
      .font(.caption2)
      .foregroundStyle(.secondary)
    }
    .padding(.vertical, 3)
  }
}

#Preview {
  NavigationStack {
    ProfessionalForecastView()
      .environment(\.weatherAPIClient, .preview)
  }
}
