import SceneKit
import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

struct TyphoonAnalysisView: View {
  @AppStorage("selectedStormID") private var selectedStormID = ""
  @Environment(\.weatherAPIClient) private var api
  @Environment(\.openURL) private var openURL
  @State private var analysis: TyphoonAnalysis?
  @State private var loadedTarget: TyphoonAnalysisTarget?
  @State private var phase: LoadingPhase = .loading
  @State private var showsRegional3D = false
  @State private var suspendsLocalRelief = false

  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Label("台風解析", systemImage: "eye")
            .font(.headline)
          Text("客観強度解析、米軍合同台風警報センターの予報解説、衛星環境場を分けて表示します。強度予想は鉛直シアー、海面水温、乾燥域、上層発散・下層収束を根拠として扱います。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
      }

      Section("広域3D") {
        Button {
          suspendsLocalRelief = true
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            showsRegional3D = true
          }
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            Label("西太平洋3D気象", systemImage: "globe.asia.australia.fill")
              .font(.headline)
            Text("日本から台風発生域までのGFS雲量・降水予想")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
      }

      Section("対象") {
        HStack {
          Label((loadedTarget ?? target).stormCode, systemImage: "tropicalstorm")
            .font(.headline)
          Spacer()
          Button {
            Task {
              await loadAnalysis()
            }
          } label: {
            Image(systemName: "arrow.clockwise")
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("再読み込み")
        }
        Text(targetDescription)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      switch phase {
      case .loading:
        Section {
          ProgressView()
            .frame(maxWidth: .infinity)
        }
      case .failed(let message):
        Section {
          ContentUnavailableView("解析を読み込めません", systemImage: "exclamationmark.triangle", description: Text(message))
        }
      case .loaded:
        if let analysis {
          Section("客観強度解析") {
            ADTAnalysisCard(adt: analysis.adt) {
              openURL(analysis.adt.sourceURL)
            }
          }

          Section("米軍合同台風警報センター解説") {
            JTWCReasoningCard(reasoning: analysis.jtwc) {
              openURL(analysis.jtwc.sourceURL)
            }
          }

          Section("強度環境") {
            IntensityEnvironmentCard(environment: analysis.environment)
          }

          Section("強度シナリオ・構造変化") {
            TyphoonScenarioOutlookView(input: scenarioInput(from: analysis))
          }

          Section("雲頂立体模式表示") {
            if let note = analysis.adt.availabilityNote {
              ContentUnavailableView(
                "ADT立体解析なし",
                systemImage: "satellite.slash",
                description: Text(note)
              )
            } else if suspendsLocalRelief {
              ProgressView()
                .frame(maxWidth: .infinity)
            } else {
              CloudTopReliefCard(adt: analysis.adt, imageURL: analysis.adt.satelliteImageURL)
            }
          }

          Section("衛星環境場解析（CIMSS）") {
            Label("上の強度環境・シナリオへ解析結果を反映済み", systemImage: "checkmark.seal")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.green)
            Text("鉛直シアー、海面水温、上層発散などをアプリ内で整理しています。元画像は必要なときだけ展開できます。")
              .font(.caption)
              .foregroundStyle(.secondary)
            DisclosureGroup("元画像・各種プロダクト") {
              CIMSSWindImagePanel(imageURL: analysis.environment.imageURL) {
                openURL(analysis.environment.productPageURL)
              }
              EnvironmentProductLinks(products: analysis.environment.products) { url in
                openURL(url)
              }
            }
          }

          Section("次に見るポイント") {
            ForEach(analysis.watchPoints, id: \.self) { item in
              Label(item, systemImage: "circle")
                .font(.subheadline)
            }
          }
        }
      }
    }
    .navigationTitle("解析")
    .fullScreenCover(isPresented: $showsRegional3D, onDismiss: {
      suspendsLocalRelief = false
    }) {
      NavigationStack {
        Regional3DWeatherView(officialCycloneFocus: regional3DCycloneFocus)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button {
                showsRegional3D = false
              } label: {
                Image(systemName: "xmark")
              }
              .accessibilityLabel("西太平洋3D気象を閉じる")
            }
          }
      }
    }
    .task(id: selectedStormID) {
      await loadAnalysis()
    }
    .refreshable {
      await loadAnalysis()
    }
  }

  private var regional3DCycloneFocus: RegionalTropicalCycloneCandidate? {
    guard let latitude = analysis?.adt.latitude,
          let longitude = analysis?.adt.longitude,
          (Regional3DMapDomain.southLatitude...Regional3DMapDomain.northLatitude).contains(latitude),
          (Regional3DMapDomain.westLongitude...Regional3DMapDomain.eastLongitude).contains(longitude) else {
      return nil
    }
    return RegionalTropicalCycloneCandidate(
      latitude: latitude,
      longitude: longitude,
      confidence: 1,
      cyclonicVorticity: 0,
      isOfficial: true
    )
  }

  private var target: TyphoonAnalysisTarget {
    TyphoonAnalysisTarget(selectionID: selectedStormID)
  }

  private var targetDescription: String {
    let selected = selectedStormID.isEmpty ? "未選択" : selectedStormID
    guard let loadedTarget, loadedTarget.fallbackStormCode != nil || loadedTarget.stormCode != target.stormCode else {
      return "選択中識別子: \(selected)"
    }
    return "選択中識別子: \(selected) / 解析対象: \(loadedTarget.stormCode)"
  }

  private func scenarioInput(from analysis: TyphoonAnalysis) -> TyphoonScenarioInput {
    TyphoonScenarioInput(
      stormID: (loadedTarget ?? target).stormCode,
      adtVmaxKT: analysis.adt.vmaxKT,
      adtPressureHPa: analysis.adt.pressureHPa,
      sceneType: analysis.adt.sceneType,
      eyeStatus: analysis.adt.eyeStatusText,
      jtwcDiscussionAvailable: analysis.jtwc.availabilityNote == nil
        && (!analysis.jtwc.rawText.isEmpty || !analysis.jtwc.keyFacts.isEmpty),
      factors: analysis.environment.factors.map {
        TyphoonScenarioFactorInput(id: $0.id, title: $0.title, level: $0.level)
      }
    )
  }

  private func loadAnalysis() async {
    phase = .loading
    do {
      let storms = (try? await api.fetchStorms()) ?? []
      let resolvedTarget = target.resolved(using: storms)
      #if DEBUG
      print("[ExtremeWeather][Analysis] targetId=\(target.selectionID), resolved=\(resolvedTarget.selectionID), fallback=\(resolvedTarget.fallbackStormCode ?? "-")")
      #endif
      loadedTarget = resolvedTarget
      analysis = try await TyphoonAnalysisClient.live.fetch(resolvedTarget)
      phase = .loaded
      #if DEBUG
      let stormCode = analysis?.adt.stormCode ?? "nil"
      let sceneText = analysis?.adt.sceneText ?? "-"
      print("[ExtremeWeather][Analysis] loaded storm=\(stormCode), scene=\(sceneText)")
      #endif
    } catch {
      #if DEBUG
      print("[ExtremeWeather][Analysis] failed: \(error)")
      #endif
      phase = .failed(error.localizedDescription)
    }
  }
}

private struct ADTAnalysisCard: View {
  var adt: ADTAnalysis
  var openSource: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(adt.displayName, systemImage: "satellite")
          .font(.headline)
        Spacer()
        Button(action: openSource) {
          Image(systemName: "safari")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("客観強度解析の元資料を開く")
      }

      if let note = adt.availabilityNote {
        Label(note, systemImage: "info.circle")
          .font(.subheadline)
        Text("米軍合同台風警報センターの解説と環境場は、ADTとは独立して表示しています。")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
          GridRow {
            AnalysisMetric(title: "客観強度番号", value: adt.ciText)
            AnalysisMetric(title: "推定気圧", value: adt.pressureText)
          }
          GridRow {
            AnalysisMetric(title: "最大風速", value: adt.vmaxText)
            AnalysisMetric(title: "雲パターン", value: adt.sceneText)
          }
          GridRow {
            AnalysisMetric(title: "最大風速半径", value: adt.rmwText)
            AnalysisMetric(title: "測位", value: adt.positioningText)
          }
          GridRow {
            AnalysisMetric(title: "眼の状態", value: adt.eyeStatusText)
            AnalysisMetric(title: "眼/雲頂温度差", value: adt.eyeContrastText)
          }
          GridRow {
            AnalysisMetric(title: "解析位置", value: adt.coordinateText)
            AnalysisMetric(title: "3D元画像", value: "TT台風画像優先")
          }
        }

        Text(adt.explanation)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
  }
}

private struct JTWCReasoningCard: View {
  var reasoning: JTWCReasoning
  var openSource: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(reasoning.displayTitle, systemImage: "doc.text.magnifyingglass")
          .font(.headline)
        Spacer()
        Button(action: openSource) {
          Image(systemName: "safari")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("予報解説の元資料を開く")
      }

      if let note = reasoning.availabilityNote {
        Label(note, systemImage: "info.circle")
          .font(.subheadline)
        Text("客観強度解析と衛星環境場は、予報解説とは独立して表示しています。")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(reasoning.keyFacts, id: \.self) { fact in
            Label(fact, systemImage: "checkmark.circle")
              .font(.subheadline)
          }
        }
      }

      Text(reasoning.japaneseForecastSummary)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(8)
    }
    .padding(.vertical, 4)
  }
}

private struct IntensityEnvironmentCard: View {
  var environment: TyphoonIntensityEnvironment

  var body: some View {
    VStack(spacing: 10) {
      ForEach(environment.factors) { factor in
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: factor.systemImage)
            .foregroundStyle(factor.tint)
            .frame(width: 24)
          VStack(alignment: .leading, spacing: 3) {
            HStack {
              Text(factor.title)
                .font(.headline)
              Spacer()
              Text(factor.level)
                .font(.caption.weight(.bold))
                .foregroundStyle(factor.tint)
            }
            Text(factor.detail)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
    }
    .padding(.vertical, 4)
  }
}

private struct CloudTopReliefCard: View {
  var adt: ADTAnalysis
  var imageURL: URL
  @State private var reliefPhase: CloudTopReliefImagePhase = .idle
  @State private var detailPresentation: CloudTopReliefDetailPresentation?
  @State private var refreshToken = 0
  @State private var cachedAt: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("雲頂3Dレリーフ", systemImage: "circle.hexagongrid")
          .font(.headline)
        Spacer()
      Text(adt.cloudReliefLevel)
          .font(.caption.weight(.bold))
          .foregroundStyle(.purple)
        Button {
          detailPresentation = CloudTopReliefDetailPresentation()
        } label: {
          Image(systemName: "arrow.up.left.and.arrow.down.right")
        }
        .buttonStyle(.borderless)
        .disabled(satelliteSample == nil)
        .accessibilityLabel("雲頂立体表示を拡大")
        Button {
          refreshToken += 1
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless)
        .disabled(reliefPhase == .loading)
        .accessibilityLabel("衛星画像と3D解析を更新")
      }

      ZStack {
        if usesRealityKitRelief && detailPresentation != nil {
          Color(uiColor: UIColor(white: 0.22, alpha: 1))
        } else if usesMetalRelief, let satelliteSample {
          TyphoonReliefMetalView(satelliteSample: usesLiveSatelliteRelief ? satelliteSample : nil)
            .overlay(alignment: .topTrailing) {
              Button {
                detailPresentation = CloudTopReliefDetailPresentation()
              } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                  .font(.system(size: 30, weight: .semibold))
                  .symbolRenderingMode(.hierarchical)
                  .foregroundStyle(.white)
                  .shadow(radius: 4)
              }
              .buttonStyle(.plain)
              .padding(10)
              .accessibilityLabel("雲頂立体表示を拡大")
            }
        } else if usesRealityKitRelief, let satelliteSample {
          TyphoonReliefRealityKitView(satelliteSample: usesLiveSatelliteRelief ? satelliteSample : nil)
            .overlay(alignment: .topTrailing) {
              Button {
                detailPresentation = CloudTopReliefDetailPresentation()
              } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                  .font(.system(size: 30, weight: .semibold))
                  .symbolRenderingMode(.hierarchical)
                  .foregroundStyle(.white)
                  .shadow(radius: 4)
              }
              .buttonStyle(.plain)
              .padding(10)
              .accessibilityLabel("雲頂立体表示を拡大")
            }
        } else if let satelliteSample {
          CloudTopReliefMacStyleImageView(adt: adt, satelliteSample: satelliteSample)
            .overlay(alignment: .topTrailing) {
              Button {
                detailPresentation = CloudTopReliefDetailPresentation()
              } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                  .font(.system(size: 30, weight: .semibold))
                  .symbolRenderingMode(.hierarchical)
                  .foregroundStyle(.white)
                  .shadow(radius: 4)
              }
              .buttonStyle(.plain)
              .padding(10)
              .accessibilityLabel("雲頂立体表示を拡大")
            }
        } else {
          CloudTopReliefLoadingPlaceholder()
        }
      }
      .frame(height: 300)
      .clipShape(RoundedRectangle(cornerRadius: 8))

      reliefStatus

      Text("青い基盤上へ雲域を高さマップ化した台風3D解析の模式表示です。3D元画像は台風専用赤外画像、Tropical Tidbitsの台風中心画像、または純赤外を使用し、水蒸気画像は避けています。客観強度解析の眼・渦構造も補助的に重ねます。実衛星画像そのものの厳密な立体復元ではありません。")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(.vertical, 4)
    .task(id: loadToken) {
      await loadSatelliteRelief(forceRefresh: refreshToken > 0)
    }
    .fullScreenCover(item: $detailPresentation) { _ in
      CloudTopReliefImmersiveView(
        adt: adt,
        satelliteSample: satelliteSample,
        reliefPhase: reliefPhase
      )
    }
  }

  private var satelliteSample: CloudTopReliefSatelliteSample? {
    if case .loaded(let sample) = reliefPhase {
      return sample
    }
    return nil
  }

  private var usesMetalRelief: Bool {
    DevicePerformanceProfile.current.tier == .constrained
      || ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "metalRelief"
      || ProcessInfo.processInfo.arguments.contains("--metal-relief")
  }

  private var usesRealityKitRelief: Bool {
    let mode = ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"]
    return mode == "realityKitRelief"
      || ProcessInfo.processInfo.arguments.contains("--realitykit-relief")
      || ((mode == nil || mode == "") && !usesMetalRelief)
  }

  private var usesLiveSatelliteRelief: Bool {
    ProcessInfo.processInfo.environment["EXTREMEWEATHER_LIVE_RELIEF_SAMPLE"] != "0"
      && !ProcessInfo.processInfo.arguments.contains("--reference-relief")
  }

  @ViewBuilder
  private var reliefStatus: some View {
    switch reliefPhase {
    case .idle, .loading:
      if usesMetalRelief {
        Label("Metalで参照heightmapを直接描画中", systemImage: "cpu")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else if usesRealityKitRelief {
        Label("RealityKitで共通heightmapを描画中", systemImage: "cube.transparent")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        Label("衛星画像から雲域の明暗を解析中", systemImage: "arrow.triangle.2.circlepath")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    case .loaded(let sample):
      Label(reliefLoadedStatus(sample), systemImage: cachedAt == nil ? "photo" : "internaldrive")
        .font(.caption)
        .foregroundStyle(.secondary)
    case .failed:
      Label("衛星画像高さマップは未使用。客観強度解析の推定形状で表示中", systemImage: "exclamationmark.triangle")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private var cacheKey: String {
    let year = Calendar(identifier: .gregorian).component(.year, from: Date())
    return "live-relief-v3|\(year)|\(adt.stormCode ?? adt.stormName)"
  }

  private var loadToken: String {
    "\(cacheKey)|\(refreshToken)"
  }

  private func reliefLoadedStatus(_ sample: CloudTopReliefSatelliteSample) -> String {
    if let cachedAt {
      return "生成済み3Dを再利用（\(cachedAt.formatted(date: .omitted, time: .shortened))）: \(sample.sourceDescription)"
    }
    return "衛星画像の明暗を高さへ反映: \(sample.sourceDescription)"
  }

  private func loadSatelliteRelief(forceRefresh: Bool) async {
    if !forceRefresh {
      let key = cacheKey
      let cached = await Task.detached(priority: .utility) {
        TyphoonReliefSampleCache.load(key: key)
      }.value
      if let cached {
        var sample = cached.sample
        sample.hasEye = adt.hasConfirmedEye
        cachedAt = cached.cachedAt
        reliefPhase = .loaded(sample)
        return
      }
    }
    cachedAt = nil
    reliefPhase = .loading
    #if DEBUG
    print("[ExtremeWeather][Relief] loading relief from url=\(imageURL)")
    #endif
    do {
      var sample: CloudTopReliefSatelliteSample
      if let stormCode = adt.stormCode {
        sample = try await CloudTopReliefSatelliteSource.fetchLatestTropicalTidbitsSample(
          stormCode: stormCode,
          preferredProducts: [.longwaveInfrared, .trueColor]
        )
      } else if imageURL.host()?.contains("ssec.wisc.edu") == true,
         imageURL.pathExtension.lowercased() == "gif" {
        sample = try await CloudTopReliefSatelliteSource.fetchSample(from: imageURL)
      } else if let latitude = adt.latitude, let longitude = adt.longitude {
        sample = try await CloudTopReliefSatelliteSource.fetchLatestJMAInfraredSample(
          centerLatitude: latitude,
          centerLongitude: longitude
        )
      } else {
        sample = try await CloudTopReliefSatelliteSource.fetchSample(from: imageURL)
      }
      sample.hasEye = adt.hasConfirmedEye
      reliefPhase = .loaded(sample)
      let key = cacheKey
      await Task.detached(priority: .utility) {
        try? TyphoonReliefSampleCache.store(sample, key: key)
      }.value
      #if DEBUG
      print("[ExtremeWeather][Relief] sample loaded: \(sample.sourceDescription), dimension=\(sample.dimension), sourceCount=\(sample.heights.count)")
      #endif
    } catch {
      #if DEBUG
      print("[ExtremeWeather][Relief] primary source failed: \(error)")
      #endif
      do {
        var fallbackSample: CloudTopReliefSatelliteSample
        if let latitude = adt.latitude, let longitude = adt.longitude {
          fallbackSample = try await CloudTopReliefSatelliteSource.fetchLatestJMAInfraredSample(
            centerLatitude: latitude,
            centerLongitude: longitude
          )
        } else {
          fallbackSample = try await CloudTopReliefSatelliteSource.fetchSample(from: imageURL)
        }
        fallbackSample.hasEye = adt.hasConfirmedEye
        reliefPhase = .loaded(fallbackSample)
        let key = cacheKey
        await Task.detached(priority: .utility) {
          try? TyphoonReliefSampleCache.store(fallbackSample, key: key)
        }.value
      } catch {
        reliefPhase = .failed(error.localizedDescription)
      }
    }
  }
}

private struct CloudTopReliefDetailPresentation: Identifiable {
  let id = UUID()
}

private struct CloudTopReliefLoadingPlaceholder: View {
  var body: some View {
    ZStack {
      Color(uiColor: UIColor(white: 0.22, alpha: 1))
      VStack(spacing: 10) {
        ProgressView()
          .tint(.white)
        Text("衛星画像を解析中")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.white.opacity(0.86))
      }
    }
  }
}

private struct CloudTopReliefMacStyleImageView: View {
  var adt: ADTAnalysis
  var satelliteSample: CloudTopReliefSatelliteSample
  @State private var product: CloudTopReliefMacStyleRenderProduct?

  var body: some View {
    ZStack {
      Color(uiColor: UIColor(white: 0.22, alpha: 1))
      if usesMetalRelief {
        TyphoonReliefMetalView()
      } else if let product {
        if product.prefersSwiftUIImage {
          Image(uiImage: product.image)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .padding(8)
        } else {
          CloudTopReliefMacStyleMeshSceneView(product: product)
        }
      } else {
        VStack(spacing: 10) {
          ProgressView()
            .tint(.white)
          Text("Mac方式でレリーフ生成中")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.86))
        }
      }
    }
    .clipped()
    .task(id: renderToken) {
      guard !usesMetalRelief else {
        product = nil
        return
      }
      let token = renderToken
      let renderedProduct = await Task.detached(priority: .userInitiated) {
        CloudTopReliefMacStyleRenderer.renderProduct(adt: adt, satelliteSample: satelliteSample)
      }.value
      guard token == renderToken else { return }
      product = renderedProduct
    }
  }

  private var usesMetalRelief: Bool {
    ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "metalRelief"
      || ProcessInfo.processInfo.arguments.contains("--metal-relief")
  }

  private var renderToken: String {
    [
      satelliteSample.sourceDescription,
      "\(satelliteSample.dimension)",
      String(format: "%.4f", satelliteSample.eyeCenterU),
      String(format: "%.4f", satelliteSample.eyeCenterV),
      "\(satelliteSample.heights.count)",
      adt.stormCode ?? adt.stormName
    ].joined(separator: "|")
  }
}

private struct CloudTopReliefMacStyleRenderProduct {
  var image: UIImage
  var reliefWidth: Int
  var reliefHeight: Int
  var relief: [Float]
  var eyeU: CGFloat?
  var eyeV: CGFloat?
  var prefersImagePlane: Bool = false
  var prefersSwiftUIImage: Bool = false
}

private struct CloudTopReliefMacStyleMeshSceneView: UIViewRepresentable {
  var product: CloudTopReliefMacStyleRenderProduct

  func makeUIView(context: Context) -> SCNView {
    let view = SCNView()
    view.backgroundColor = UIColor(white: 0.22, alpha: 1)
    view.antialiasingMode = .multisampling4X
    view.allowsCameraControl = true
    view.autoenablesDefaultLighting = false
    view.preferredFramesPerSecond = 30
    view.scene = Self.makeScene(product: product)
    return view
  }

  func updateUIView(_ uiView: SCNView, context: Context) {
    uiView.scene = Self.makeScene(product: product)
  }

  private static func makeScene(product: CloudTopReliefMacStyleRenderProduct) -> SCNScene {
    let scene = SCNScene()
    scene.background.contents = UIColor(white: 0.22, alpha: 1)

    let board = SCNNode(geometry: makeReliefGeometry(product: product))
    scene.rootNode.addChildNode(board)
    if !product.prefersImagePlane, let eyeNode = makeEyeAccentNode(product: product) {
      scene.rootNode.addChildNode(eyeNode)
    }

    let camera = SCNCamera()
    let projectionMode = ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_CAMERA_PROJECTION"] ?? "orthographic"
    camera.usesOrthographicProjection = projectionMode != "perspective"
    if camera.usesOrthographicProjection {
      camera.orthographicScale = CGFloat(environmentDouble(
        "EXTREMEWEATHER_MAC_STYLE_CAMERA_SCALE",
        defaultValue: product.prefersImagePlane ? 1.78 : 2.58
      ))
    } else {
      camera.fieldOfView = CGFloat(environmentDouble("EXTREMEWEATHER_MAC_STYLE_CAMERA_FOV", defaultValue: 38))
      camera.zNear = 0.01
      camera.zFar = 100
    }
    camera.wantsHDR = true
    let cameraNode = SCNNode()
    cameraNode.camera = camera
    cameraNode.position = SCNVector3(
      Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_CAMERA_X", defaultValue: 0.0)),
      Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_CAMERA_Y", defaultValue: product.prefersImagePlane ? -1.68 : -1.76)),
      Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_CAMERA_Z", defaultValue: 4.0))
    )
    cameraNode.look(at: SCNVector3(
      Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_LOOK_X", defaultValue: 0.0)),
      Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_LOOK_Y", defaultValue: 0.0)),
      Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_LOOK_Z", defaultValue: 0.08))
    ))
    scene.rootNode.addChildNode(cameraNode)

    let keyLight = SCNLight()
    keyLight.type = .directional
    keyLight.intensity = CGFloat(environmentDouble("EXTREMEWEATHER_MAC_STYLE_LIGHT_INTENSITY", defaultValue: 820))
    let keyNode = SCNNode()
    keyNode.light = keyLight
    keyNode.eulerAngles = SCNVector3(-0.70, -0.46, -0.18)
    scene.rootNode.addChildNode(keyNode)

    let ambient = SCNLight()
    ambient.type = .ambient
    ambient.intensity = CGFloat(environmentDouble("EXTREMEWEATHER_MAC_STYLE_AMBIENT_INTENSITY", defaultValue: 108))
    ambient.color = UIColor(white: 0.80, alpha: 1)
    let ambientNode = SCNNode()
    ambientNode.light = ambient
    scene.rootNode.addChildNode(ambientNode)

    return scene
  }

  private static func makeReliefGeometry(product: CloudTopReliefMacStyleRenderProduct) -> SCNGeometry {
    let width = product.reliefWidth
    let height = product.reliefHeight
    let aspect = CGFloat(width) / CGFloat(max(height, 1))
    let boardWidth: Float = 4.7
    let boardHeight = Float(CGFloat(boardWidth) / max(aspect, 0.1))
    let depthScale = Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_Z_SCALE", defaultValue: 0.22))
    let normalSlope = Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_NORMAL_SLOPE", defaultValue: 3.1))
    let displayMode = product.prefersImagePlane
      ? "imagePlane"
      : (ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_DISPLAY_MODE"] ?? "reliefMesh")

    var vertices: [SCNVector3] = []
    var normals: [SCNVector3] = []
    var texcoords: [CGPoint] = []
    vertices.reserveCapacity(width * height)
    normals.reserveCapacity(width * height)
    texcoords.reserveCapacity(width * height)

    func sample(_ x: Int, _ y: Int) -> Float {
      let xx = min(max(x, 0), width - 1)
      let yy = min(max(y, 0), height - 1)
      return product.relief[yy * width + xx]
    }

    for y in 0..<height {
      let v = Float(y) / Float(max(height - 1, 1))
      for x in 0..<width {
        let u = Float(x) / Float(max(width - 1, 1))
        let relief = sample(x, y)
        let px = (u - 0.5) * boardWidth
        let py = (0.5 - v) * boardHeight
        let pz = displayMode == "imagePlane" ? 0 : relief * depthScale
        vertices.append(SCNVector3(px, py, pz))

        let dx = displayMode == "imagePlane" ? 0 : sample(x + 1, y) - sample(x - 1, y)
        let dy = displayMode == "imagePlane" ? 0 : sample(x, y + 1) - sample(x, y - 1)
        let normal = normalize(SCNVector3(-dx * normalSlope, -dy * normalSlope, 1.0))
        normals.append(normal)
        texcoords.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
      }
    }

    var indices: [Int32] = []
    indices.reserveCapacity((width - 1) * (height - 1) * 6)
    for y in 0..<(height - 1) {
      for x in 0..<(width - 1) {
        let a = Int32(y * width + x)
        let b = Int32(y * width + x + 1)
        let c = Int32((y + 1) * width + x)
        let d = Int32((y + 1) * width + x + 1)
        indices.append(contentsOf: [a, c, b, b, c, d])
      }
    }

    let geometry = SCNGeometry(
      sources: [
        SCNGeometrySource(vertices: vertices),
        SCNGeometrySource(normals: normals),
        SCNGeometrySource(textureCoordinates: texcoords)
      ],
      elements: [
        SCNGeometryElement(indices: indices, primitiveType: .triangles)
      ]
    )
    let material = SCNMaterial()
    let textureMode = ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_TEXTURE_MODE"] ?? "image"
    if textureMode == "neutral" {
      material.diffuse.contents = UIColor(white: 0.94, alpha: 1)
    } else {
      material.diffuse.contents = product.image
    }
    material.lightingModel = (textureMode == "unlitImage" || displayMode == "imagePlane") ? .constant : .lambert
    material.ambient.contents = (textureMode == "unlitImage" || displayMode == "imagePlane")
      ? UIColor.white
      : UIColor(white: 0.76, alpha: 1)
    material.isDoubleSided = true
    material.diffuse.mipFilter = .linear
    material.diffuse.minificationFilter = .linear
    material.diffuse.magnificationFilter = .linear
    geometry.materials = [material]
    return geometry
  }

  private static func makeEyeAccentNode(product: CloudTopReliefMacStyleRenderProduct) -> SCNNode? {
    guard let eyeU = product.eyeU, let eyeV = product.eyeV else {
      return nil
    }
    let aspect = CGFloat(product.reliefWidth) / CGFloat(max(product.reliefHeight, 1))
    let boardWidth: Float = 4.7
    let boardHeight = Float(CGFloat(boardWidth) / max(aspect, 0.1))
    let depthScale = Float(environmentDouble("EXTREMEWEATHER_MAC_STYLE_Z_SCALE", defaultValue: 0.21))
    let relief = sampleRelief(product: product, u: Float(eyeU), v: Float(eyeV))
    let x = (Float(eyeU) - 0.5) * boardWidth
    let y = (0.5 - Float(eyeV)) * boardHeight
    let z = relief * depthScale + 0.014

    let geometry = SCNPlane(width: 0.33, height: 0.19)
    let material = SCNMaterial()
    material.diffuse.contents = makeEyeAccentTexture()
    material.lightingModel = .constant
    material.blendMode = .alpha
    material.isDoubleSided = true
    geometry.materials = [material]

    let node = SCNNode(geometry: geometry)
    node.position = SCNVector3(x, y, z + 0.024)
    return node
  }

  private static func makeEyeAccentTexture() -> UIImage {
    let size = CGSize(width: 96, height: 64)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { context in
      let cgContext = context.cgContext
      cgContext.clear(CGRect(origin: .zero, size: size))
      let center = CGPoint(x: size.width * 0.5, y: size.height * 0.52)
      let colors = [
        UIColor(white: 0.0, alpha: 1.0).cgColor,
        UIColor(white: 0.055, alpha: 0.94).cgColor,
        UIColor(white: 0.40, alpha: 0.48).cgColor,
        UIColor(white: 0.96, alpha: 0.28).cgColor,
        UIColor(white: 1.0, alpha: 0.0).cgColor
      ] as CFArray
      let locations: [CGFloat] = [0.0, 0.30, 0.50, 0.70, 1.0]
      guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) else {
        return
      }
      cgContext.translateBy(x: center.x, y: center.y)
      cgContext.scaleBy(x: 1.55, y: 0.82)
      cgContext.translateBy(x: -center.x, y: -center.y)
      cgContext.drawRadialGradient(
        gradient,
        startCenter: center,
        startRadius: 0,
        endCenter: center,
        endRadius: size.height * 0.47,
        options: []
      )
    }
  }

  private static func sampleRelief(product: CloudTopReliefMacStyleRenderProduct, u: Float, v: Float) -> Float {
    let width = product.reliefWidth
    let height = product.reliefHeight
    guard width > 0, height > 0, product.relief.count == width * height else {
      return 0
    }
    let x = min(max(Int(round(u * Float(width - 1))), 0), width - 1)
    let y = min(max(Int(round(v * Float(height - 1))), 0), height - 1)
    return product.relief[y * width + x]
  }

  private static func normalize(_ vector: SCNVector3) -> SCNVector3 {
    let length = max(sqrt(vector.x * vector.x + vector.y * vector.y + vector.z * vector.z), 0.0001)
    return SCNVector3(vector.x / length, vector.y / length, vector.z / length)
  }

  private static func environmentDouble(_ key: String, defaultValue: Double) -> Double {
    guard let raw = ProcessInfo.processInfo.environment[key],
          let value = Double(raw),
          value.isFinite else {
      return defaultValue
    }
    return value
  }
}

private struct CloudTopReliefImmersiveView: View {
  private static let referenceAspectRatio = 1.0
  @Environment(\.dismiss) private var dismiss
  @State private var showsAnnotations = false
  var adt: ADTAnalysis
  var satelliteSample: CloudTopReliefSatelliteSample?
  var reliefPhase: CloudTopReliefImagePhase

  var body: some View {
    GeometryReader { geometry in
      let sceneHeight = min(geometry.size.height, geometry.size.width / Self.referenceAspectRatio)
      let sceneWidth = min(geometry.size.width, sceneHeight * Self.referenceAspectRatio)

      ZStack {
        Color(white: 0.22)
          .ignoresSafeArea()

        if usesMetalRelief {
          TyphoonReliefMetalView(satelliteSample: usesLiveSatelliteRelief ? satelliteSample : nil)
            .frame(width: sceneWidth, height: sceneHeight)
            .position(x: geometry.size.width * 0.5, y: geometry.size.height * 0.52)
        } else if usesRealityKitRelief, let satelliteSample {
          TyphoonReliefRealityKitView(satelliteSample: usesLiveSatelliteRelief ? satelliteSample : nil)
            .frame(width: sceneWidth, height: sceneHeight)
            .position(x: geometry.size.width * 0.5, y: geometry.size.height * 0.52)
        } else if let satelliteSample {
          CloudTopReliefMacStyleImageView(adt: adt, satelliteSample: satelliteSample)
            .frame(width: sceneWidth, height: sceneHeight)
            .position(x: geometry.size.width * 0.5, y: geometry.size.height * 0.52)
        } else {
          CloudTopReliefSceneView(
            adt: adt,
            satelliteSample: satelliteSample,
            cameraMode: .landscapeClose
          )
          .frame(width: sceneWidth, height: sceneHeight)
          .position(x: geometry.size.width * 0.5, y: geometry.size.height * 0.52)
        }

        VStack(spacing: 0) {
          HStack(alignment: .top, spacing: 10) {
            if showsAnnotations {
              VStack(alignment: .leading, spacing: 4) {
                Label("雲頂立体表示", systemImage: "circle.hexagongrid")
                  .font(.headline)
                Text(adt.cloudReliefLevel)
                  .font(.caption.weight(.semibold))
              }
              .foregroundStyle(.white)
              .padding(.horizontal, 12)
              .padding(.vertical, 9)
              .background(.black.opacity(0.56), in: RoundedRectangle(cornerRadius: 8))
            }

            Spacer()

            Button {
              withAnimation(.easeInOut(duration: 0.18)) {
                showsAnnotations.toggle()
              }
            } label: {
              Image(systemName: showsAnnotations ? "eye.slash.circle.fill" : "info.circle.fill")
                .font(.system(size: 30, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
                .shadow(radius: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsAnnotations ? "説明を隠す" : "説明を表示")

            Button {
              dismiss()
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 34, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
                .shadow(radius: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("閉じる")
          }

          Spacer()

          if showsAnnotations {
            VStack(alignment: .leading, spacing: 6) {
              reliefStatus
              Text("衛星画像由来の雲域をMac実験版に近いz-bufferレリーフとして描画し、眼・眼壁・渦状バンドを補助的に重ねています。")
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.9))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 8))
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 20)
      }
    }
    .statusBarHidden(true)
  }

  @ViewBuilder
  private var reliefStatus: some View {
    switch reliefPhase {
    case .idle, .loading:
      Label("衛星画像から雲域の明暗を解析中", systemImage: "arrow.triangle.2.circlepath")
    case .loaded(let sample):
      Label("衛星画像の明暗を高さへ反映: \(sample.sourceDescription)", systemImage: "photo")
    case .failed:
      Label("衛星画像高さマップは未使用。客観強度解析の推定形状で表示中", systemImage: "exclamationmark.triangle")
    }
  }

  private var usesMetalRelief: Bool {
    ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "metalRelief"
      || ProcessInfo.processInfo.arguments.contains("--metal-relief")
  }

  private var usesRealityKitRelief: Bool {
    let mode = ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"]
    return mode == "realityKitRelief"
      || ProcessInfo.processInfo.arguments.contains("--realitykit-relief")
      || ((mode == nil || mode == "") && !usesMetalRelief)
  }

  private var usesLiveSatelliteRelief: Bool {
    ProcessInfo.processInfo.environment["EXTREMEWEATHER_LIVE_RELIEF_SAMPLE"] != "0"
      && !ProcessInfo.processInfo.arguments.contains("--reference-relief")
  }
}

private enum CloudTopReliefImagePhase: Equatable {
  case idle
  case loading
  case loaded(CloudTopReliefSatelliteSample)
  case failed(String)
}

struct CloudTopReliefSatelliteSample: Codable, Equatable, Sendable {
  var dimension: Int
  var heights: [Float]
  var sourceDescription: String
  var eyeCenterU: Double = 0
  var eyeCenterV: Double = 0
  var sourceHeights: [Float] = []
  var hasEye = false

  func heightAt(_ u: Double, _ v: Double) -> Double {
    guard dimension > 1, heights.count == dimension * dimension else {
      return 0
    }
    let x = min(max((u + 1.0) * 0.5, 0), 1) * Double(dimension - 1)
    let y = min(max((v + 1.0) * 0.5, 0), 1) * Double(dimension - 1)
    let x0 = min(max(Int(floor(x)), 0), dimension - 1)
    let y0 = min(max(Int(floor(y)), 0), dimension - 1)
    let x1 = min(x0 + 1, dimension - 1)
    let y1 = min(y0 + 1, dimension - 1)
    let fx = x - Double(x0)
    let fy = y - Double(y0)
    let top = sample(x: x0, y: y0) * (1 - fx) + sample(x: x1, y: y0) * fx
    let bottom = sample(x: x0, y: y1) * (1 - fx) + sample(x: x1, y: y1) * fx
    return top * (1 - fy) + bottom * fy
  }

  private func sample(x: Int, y: Int) -> Double {
    Double(heights[y * dimension + x])
  }
}

private enum CloudTopReliefSatelliteSource {
  private struct IRPaletteEntry {
    var red: Double
    var green: Double
    var blue: Double
    var temperatureC: Double

    var chroma: Double {
      max(red, green, blue) - min(red, green, blue)
    }
  }

  private struct IRPaletteDecode {
    var directScore: Float
    var ambiguousColdScore: Float
  }

  private struct TropicalTidbitsIRPalette {
    static let levels = 32
    var lookup: [IRPaletteDecode]

    func decode(red: Double, green: Double, blue: Double) -> IRPaletteDecode {
      let maxIndex = Self.levels - 1
      let r = min(max(Int((red * Double(maxIndex)).rounded()), 0), maxIndex)
      let g = min(max(Int((green * Double(maxIndex)).rounded()), 0), maxIndex)
      let b = min(max(Int((blue * Double(maxIndex)).rounded()), 0), maxIndex)
      return lookup[(r * Self.levels + g) * Self.levels + b]
    }
  }

  static func fetchLatestTropicalTidbitsSample(
    stormCode: String,
    preferredProducts: [TropicalTidbitsProduct]
  ) async throws -> CloudTopReliefSatelliteSample {
    var lastError: Error?
    for product in preferredProducts {
      do {
        let imageURL = try await latestTropicalTidbitsImageURL(stormCode: stormCode, product: product)
        return try await fetchSample(from: imageURL)
      } catch {
        lastError = error
      }
    }
    throw lastError ?? CloudTopReliefSatelliteError.badURL
  }

  private static func latestTropicalTidbitsImageURL(
    stormCode: String,
    product: TropicalTidbitsProduct
  ) async throws -> URL {
    guard let pageURL = URL(string: "https://www.tropicaltidbits.com/sat/satlooper.php?region=\(stormCode)&product=\(product.queryValue)") else {
      throw CloudTopReliefSatelliteError.badURL
    }
    var request = URLRequest(url: pageURL)
    request.timeoutInterval = 8
    request.cachePolicy = .reloadRevalidatingCacheData
    request.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await fetchData(for: request, timeout: 8)
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw CloudTopReliefSatelliteError.badStatus(httpResponse.statusCode)
    }

    let html = String(decoding: data, as: UTF8.self)
    let imagePattern = #"https://olorin\.tropicaltidbits\.com/satimages/[^'" <]+\.jpg"#
    guard let regex = try? NSRegularExpression(pattern: imagePattern) else {
      throw CloudTopReliefSatelliteError.badURL
    }
    let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
    let urls = matches.compactMap { match -> URL? in
      guard let range = Range(match.range, in: html) else {
        return nil
      }
      return URL(string: String(html[range]))
    }
    guard let latest = urls.max(by: { tropicalTidbitsTimestamp($0) < tropicalTidbitsTimestamp($1) }) else {
      throw CloudTopReliefSatelliteError.noSatelliteImage
    }
    return latest
  }

  private static func tropicalTidbitsTimestamp(_ url: URL) -> String {
    let name = url.lastPathComponent
    let pattern = #"_([0-9]{12})_"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
          let range = Range(match.range(at: 1), in: name) else {
      return ""
    }
    return String(name[range])
  }

  private static func withTimeout<T: Sendable>(
    seconds: UInt64,
    operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
      group.addTask {
        try await operation()
      }
      group.addTask {
        try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
        throw CloudTopReliefSatelliteError.timedOut
      }
      guard let result = try await group.next() else {
        throw CloudTopReliefSatelliteError.timedOut
      }
      group.cancelAll()
      return result
    }
  }

  private static func fetchData(for request: URLRequest, timeout: TimeInterval) async throws -> (Data, URLResponse) {
    try await withCheckedThrowingContinuation { continuation in
      let lock = NSLock()
      var didResume = false
      var task: URLSessionDataTask?

      func resumeOnce(_ result: Result<(Data, URLResponse), Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !didResume else {
          return
        }
        didResume = true
        switch result {
        case .success(let payload):
          continuation.resume(returning: payload)
        case .failure(let error):
          continuation.resume(throwing: error)
        }
      }

      task = URLSession.shared.dataTask(with: request) { data, response, error in
        if let error {
          resumeOnce(.failure(error))
          return
        }
        guard let data, let response else {
          resumeOnce(.failure(CloudTopReliefSatelliteError.unsupportedImage))
          return
        }
        resumeOnce(.success((data, response)))
      }

      task?.resume()
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
        lock.lock()
        let shouldCancel = !didResume
        lock.unlock()
        if shouldCancel {
          task?.cancel()
          resumeOnce(.failure(CloudTopReliefSatelliteError.timedOut))
        }
      }
    }
  }

  static func fetchLatestJMAInfraredSample(centerLatitude: Double, centerLongitude: Double) async throws -> CloudTopReliefSatelliteSample {
    let targetURL = URL(string: "https://www.jma.go.jp/bosai/himawari/data/satimg/targetTimes_fd.json")!
    var targetRequest = URLRequest(url: targetURL)
    targetRequest.timeoutInterval = 15
    targetRequest.cachePolicy = .reloadRevalidatingCacheData
    targetRequest.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
    let (targetData, targetResponse) = try await fetchData(for: targetRequest, timeout: 15)
    if let httpResponse = targetResponse as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw CloudTopReliefSatelliteError.badStatus(httpResponse.statusCode)
    }

    let targets = try JSONDecoder().decode([CloudTopReliefHimawariTargetTime].self, from: targetData)
    guard let latest = targets.last else {
      throw CloudTopReliefSatelliteError.noTargetTime
    }
    let imageTime = String(latest.basetime.dropLast(2))
    guard let imageURL = URL(string: "https://www.jma.go.jp/bosai/himawari/data/Fd_disk/sat_ir_\(imageTime).png") else {
      throw CloudTopReliefSatelliteError.badURL
    }

    var imageRequest = URLRequest(url: imageURL)
    imageRequest.timeoutInterval = 20
    imageRequest.cachePolicy = .reloadRevalidatingCacheData
    imageRequest.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
    let (imageData, imageResponse) = try await fetchData(for: imageRequest, timeout: 20)
    if let httpResponse = imageResponse as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw CloudTopReliefSatelliteError.badStatus(httpResponse.statusCode)
    }
    guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw CloudTopReliefSatelliteError.unsupportedImage
    }

    return try makeJMAInfraredSample(
      from: cgImage,
      centerLatitude: centerLatitude,
      centerLongitude: centerLongitude,
      sourceDescription: "気象庁ひまわり純赤外画像"
    )
  }

  static func fetchSample(from url: URL) async throws -> CloudTopReliefSatelliteSample {
    var request = URLRequest(url: url)
    request.timeoutInterval = 12
    request.cachePolicy = .reloadRevalidatingCacheData
    request.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await fetchData(for: request, timeout: 12)
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw CloudTopReliefSatelliteError.badStatus(httpResponse.statusCode)
    }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw CloudTopReliefSatelliteError.unsupportedImage
    }
    if isTropicalTidbitsImage(url) {
      return try makeTropicalTidbitsSample(from: cgImage, sourceDescription: displaySourceDescription(for: url), url: url)
    }
    return try makeSample(from: cgImage, sourceDescription: displaySourceDescription(for: url), url: url)
  }

  private static func isTropicalTidbitsImage(_ url: URL) -> Bool {
    url.host()?.contains("tropicaltidbits.com") == true
  }

  private static func displaySourceDescription(for url: URL) -> String {
    guard let host = url.host() else {
      return "衛星画像"
    }
    if host.contains("ssec.wisc.edu") {
      if url.lastPathComponent.range(of: #"^\d{2}W\.GIF$"#, options: [.regularExpression, .caseInsensitive]) != nil {
        return "ADT台風専用赤外画像"
      }
      return "ウィスコンシン大学衛星解析画像"
    }
    if host.contains("jma.go.jp") {
      return "気象庁衛星画像"
    }
    if host.contains("tropicaltidbits.com") {
      let fileName = url.lastPathComponent.lowercased()
      if fileName.contains("_truecolor_") {
        return "Tropical Tidbits台風中心可視画像"
      }
      if fileName.contains("_ir_") {
        return "Tropical Tidbits台風中心IR画像"
      }
      return "Tropical Tidbits衛星画像"
    }
    return host
  }

  private static func makeJMAInfraredSample(
    from cgImage: CGImage,
    centerLatitude: Double,
    centerLongitude: Double,
    sourceDescription: String
  ) throws -> CloudTopReliefSatelliteSample {
    let analysisSide = DevicePerformanceProfile.current.tier == .constrained ? 1_280 : 1_792
    let width = analysisSide
    let height = analysisSide
    let outputDimension = DevicePerformanceProfile.current.typhoonReliefSide
    let pixels = try rgbaPixels(from: cgImage, width: width, height: height)
    guard let center = himawariFullDiskPoint(
      latitude: centerLatitude,
      longitude: centerLongitude,
      width: width,
      height: height
    ) else {
      throw CloudTopReliefSatelliteError.projectionFailed
    }

    let cropRadius = Double(min(width, height)) * 0.215
    let clampedCenterX = min(max(Double(center.x), cropRadius), Double(width - 1) - cropRadius)
    let clampedCenterY = min(max(Double(center.y), cropRadius), Double(height - 1) - cropRadius)

    var rawHeights: [Double] = []
    rawHeights.reserveCapacity(outputDimension * outputDimension)
    for j in 0..<outputDimension {
      for i in 0..<outputDimension {
        let normalizedX = Double(i) / Double(outputDimension - 1) * 2.0 - 1.0
        let normalizedY = Double(j) / Double(outputDimension - 1) * 2.0 - 1.0
        let sourceX = clampedCenterX + normalizedX * cropRadius
        let sourceY = clampedCenterY + normalizedY * cropRadius
        rawHeights.append(infraredScoreAt(pixels: pixels, width: width, height: height, x: sourceX, y: sourceY))
      }
    }

    var eyeCenter = (u: 0.0, v: 0.0)
    let textured = structuredTyphoonHeightmap(
      from: rawHeights,
      dimension: outputDimension,
      detailStrength: 0.08,
      isInfrared: true,
      debugName: "jma_ir",
      eyeCenterOutput: { eyeCenter = ($0, $1) }
    )
    return CloudTopReliefSatelliteSample(
      dimension: outputDimension,
      heights: textured,
      sourceDescription: sourceDescription,
      eyeCenterU: eyeCenter.u,
      eyeCenterV: eyeCenter.v
    )
  }

  private static func makeSample(from cgImage: CGImage, sourceDescription: String, url: URL) throws -> CloudTopReliefSatelliteSample {
    let thumbnailSide = DevicePerformanceProfile.current.tier == .constrained ? 288 : 384
    let outputDimension = DevicePerformanceProfile.current.typhoonReliefSide
    let pixels = try rgbaPixels(from: cgImage, width: thumbnailSide, height: thumbnailSide)
    let scores = cloudScores(from: pixels)
    let isCenteredADTImage = url.lastPathComponent.range(of: #"^\d{2}W\.GIF$"#, options: [.regularExpression, .caseInsensitive]) != nil
    let center = isCenteredADTImage
      ? (x: Double(thumbnailSide - 1) * 0.5, y: Double(thumbnailSide - 1) * 0.48)
      : weightedCloudCenter(scores: scores, side: thumbnailSide)
    let cropRadius = Double(thumbnailSide) * (isCenteredADTImage ? 0.48 : 0.46)
    let clampedCenterX = min(max(center.x, cropRadius), Double(thumbnailSide - 1) - cropRadius)
    let clampedCenterY = min(max(center.y, cropRadius), Double(thumbnailSide - 1) - cropRadius)

    var rawHeights: [Double] = []
    rawHeights.reserveCapacity(outputDimension * outputDimension)
    for j in 0..<outputDimension {
      for i in 0..<outputDimension {
        let normalizedX = Double(i) / Double(outputDimension - 1) * 2.0 - 1.0
        let normalizedY = Double(j) / Double(outputDimension - 1) * 2.0 - 1.0
        let sourceX = clampedCenterX + normalizedX * cropRadius
        let sourceY = clampedCenterY + normalizedY * cropRadius
        rawHeights.append(scoreAt(scores, side: thumbnailSide, x: sourceX, y: sourceY))
      }
    }

    var eyeCenter = (u: 0.0, v: 0.0)
    let textured = structuredTyphoonHeightmap(
      from: rawHeights,
      dimension: outputDimension,
      detailStrength: isCenteredADTImage ? 0.10 : 0.16,
      isInfrared: isCenteredADTImage,
      debugName: isCenteredADTImage ? "adt_ir" : "satellite",
      eyeCenterOutput: { eyeCenter = ($0, $1) }
    )
    return CloudTopReliefSatelliteSample(
      dimension: outputDimension,
      heights: textured,
      sourceDescription: sourceDescription,
      eyeCenterU: eyeCenter.u,
      eyeCenterV: eyeCenter.v
    )
  }

  private static func makeTropicalTidbitsIRPalette(
    pixels: [UInt8],
    width: Int,
    height: Int
  ) -> TropicalTidbitsIRPalette? {
    guard width >= 400, height >= 300 else { return nil }
    let legendX = min(max(Int(Double(width) * 0.967), 0), width - 1)
    let topY = min(max(Int(Double(height) * 0.040), 0), height - 1)
    let bottomY = min(max(Int(Double(height) * 0.958), topY + 1), height - 1)
    let entryCount = 160
    var entries: [IRPaletteEntry] = []
    entries.reserveCapacity(entryCount)
    for index in 0..<entryCount {
      let fraction = Double(index) / Double(entryCount - 1)
      let y = Int((Double(topY) * (1 - fraction) + Double(bottomY) * fraction).rounded())
      let color = pixelColor(pixels: pixels, width: width, x: legendX, y: y)
      entries.append(IRPaletteEntry(
        red: color.red,
        green: color.green,
        blue: color.blue,
        temperatureC: 50 - fraction * 140
      ))
    }
    let colorfulCount = entries.filter { $0.chroma > 0.12 }.count
    guard colorfulCount >= entryCount / 4 else { return nil }

    let coldGrayEntries = entries.filter { $0.chroma < 0.09 && $0.temperatureC < -55 }
    guard !coldGrayEntries.isEmpty else { return nil }
    let levels = TropicalTidbitsIRPalette.levels
    var lookup: [IRPaletteDecode] = []
    lookup.reserveCapacity(levels * levels * levels)
    for redIndex in 0..<levels {
      let red = Double(redIndex) / Double(levels - 1)
      for greenIndex in 0..<levels {
        let green = Double(greenIndex) / Double(levels - 1)
        for blueIndex in 0..<levels {
          let blue = Double(blueIndex) / Double(levels - 1)
          let chroma = max(red, green, blue) - min(red, green, blue)
          let closest = entries.min { lhs, rhs in
            colorDistanceSquared(red: red, green: green, blue: blue, entry: lhs)
              < colorDistanceSquared(red: red, green: green, blue: blue, entry: rhs)
          }
          let directScore: Float
          if chroma > 0.075, let closest {
            directScore = Float(irCloudHeight(temperatureC: closest.temperatureC))
          } else {
            directScore = 0
          }
          let coldClosest = coldGrayEntries.min { lhs, rhs in
            colorDistanceSquared(red: red, green: green, blue: blue, entry: lhs)
              < colorDistanceSquared(red: red, green: green, blue: blue, entry: rhs)
          }
          let ambiguousColdScore: Float
          if chroma <= 0.075, let coldClosest {
            let distance = colorDistanceSquared(red: red, green: green, blue: blue, entry: coldClosest)
            ambiguousColdScore = Float(irCloudHeight(temperatureC: coldClosest.temperatureC) * exp(-distance * 18))
          } else {
            ambiguousColdScore = 0
          }
          lookup.append(IRPaletteDecode(
            directScore: directScore,
            ambiguousColdScore: ambiguousColdScore
          ))
        }
      }
    }
    return TropicalTidbitsIRPalette(lookup: lookup)
  }

  private static func colorDistanceSquared(
    red: Double,
    green: Double,
    blue: Double,
    entry: IRPaletteEntry
  ) -> Double {
    let dr = red - entry.red
    let dg = green - entry.green
    let db = blue - entry.blue
    return dr * dr + dg * dg + db * db
  }

  private static func irCloudHeight(temperatureC: Double) -> Double {
    min(max((-temperatureC - 15) / 70, 0), 1)
  }

  private static func makeTropicalTidbitsSample(
    from cgImage: CGImage,
    sourceDescription: String,
    url: URL
  ) throws -> CloudTopReliefSatelliteSample {
    let maximumInputWidth = DevicePerformanceProfile.current.tier == .constrained ? 1_024 : 1_440
    let scale = min(1, Double(maximumInputWidth) / Double(max(cgImage.width, 1)))
    let width = max(320, Int(Double(cgImage.width) * scale))
    let height = max(240, Int(Double(cgImage.height) * scale))
    let outputDimension = DevicePerformanceProfile.current.typhoonReliefSide
    let pixels = try rgbaPixels(from: cgImage, width: width, height: height)
    let isColorizedIR = url.lastPathComponent.lowercased().contains("_ir_")
    let irPalette = isColorizedIR
      ? makeTropicalTidbitsIRPalette(pixels: pixels, width: width, height: height)
      : nil
    let plotMinX = Double(width) * 0.034
    let plotMaxX = Double(width) * (isColorizedIR ? 0.958 : 0.984)
    let plotMinY = Double(height) * 0.035
    let plotMaxY = Double(height) * 0.973
    let plotWidth = plotMaxX - plotMinX
    let plotHeight = plotMaxY - plotMinY
    let centerX = plotMinX + plotWidth * 0.5
    let centerY = plotMinY + plotHeight * 0.5
    let cropRadius = min(plotWidth, plotHeight) * 0.45

    var rawHeights: [Double] = []
    rawHeights.reserveCapacity(outputDimension * outputDimension)
    var irDirect = [Float]()
    var irAmbiguous = [Float]()
    if irPalette != nil {
      irDirect.reserveCapacity(outputDimension * outputDimension)
      irAmbiguous.reserveCapacity(outputDimension * outputDimension)
    }
    for j in 0..<outputDimension {
      for i in 0..<outputDimension {
        let normalizedX = Double(i) / Double(outputDimension - 1) * 2.0 - 1.0
        let normalizedY = Double(j) / Double(outputDimension - 1) * 2.0 - 1.0
        let sourceX = min(max(centerX + normalizedX * cropRadius, plotMinX), plotMaxX)
        let sourceY = min(max(centerY + normalizedY * cropRadius, plotMinY), plotMaxY)
        if let irPalette {
          let color = colorAt(pixels: pixels, width: width, height: height, x: sourceX, y: sourceY)
          let decoded = irPalette.decode(red: color.red, green: color.green, blue: color.blue)
          irDirect.append(decoded.directScore)
          irAmbiguous.append(decoded.ambiguousColdScore)
          rawHeights.append(Double(decoded.directScore))
        } else {
          rawHeights.append(tropicalTidbitsCloudScoreAt(
            pixels: pixels,
            width: width,
            height: height,
            x: sourceX,
            y: sourceY,
            isColorizedIR: isColorizedIR
          ))
        }
      }
    }

    if irPalette != nil {
      let coldContext = smooth(irDirect, dimension: outputDimension, passes: 18)
      for index in rawHeights.indices {
        let context = smoothstep(edge0: 0.035, edge1: 0.23, value: Double(coldContext[index]))
        rawHeights[index] = Double(max(irDirect[index], irAmbiguous[index] * Float(context) * 0.92))
      }
      debugWriteHeightmap(irDirect, dimension: outputDimension, name: "tropicaltidbits_ir_lutDirect")
      debugWriteHeightmap(irAmbiguous, dimension: outputDimension, name: "tropicaltidbits_ir_lutAmbiguous")
      debugWriteHeightmap(coldContext, dimension: outputDimension, name: "tropicaltidbits_ir_lutContext")
    }
    let sourceHeights = isColorizedIR
      ? rawHeights.map { Float(min(max($0, 0), 1)) }
      : normalize(rawHeights)
    var eyeCenter = (u: 0.0, v: 0.0)
    let textured: [Float]
    if isColorizedIR {
      textured = sourceLoyalInfraredHeightmap(
        from: sourceHeights,
        dimension: outputDimension,
        debugName: "tropicaltidbits_ir"
      )
    } else {
      textured = structuredTyphoonHeightmap(
        from: rawHeights,
        dimension: outputDimension,
        detailStrength: 0.14,
        isInfrared: false,
        debugName: "tropicaltidbits_visible",
        eyeCenterOutput: { eyeCenter = ($0, $1) }
      )
    }
    return CloudTopReliefSatelliteSample(
      dimension: outputDimension,
      heights: textured,
      sourceDescription: sourceDescription,
      eyeCenterU: eyeCenter.u,
      eyeCenterV: eyeCenter.v,
      sourceHeights: sourceHeights
    )
  }

  private static func rgbaPixels(from cgImage: CGImage, width: Int, height: Int) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
          ) else {
      throw CloudTopReliefSatelliteError.pixelReadFailed
    }
    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return pixels
  }

  private static func cloudScores(from pixels: [UInt8]) -> [Double] {
    stride(from: 0, to: pixels.count, by: 4).map { index in
      let red = Double(pixels[index]) / 255.0
      let green = Double(pixels[index + 1]) / 255.0
      let blue = Double(pixels[index + 2]) / 255.0
      let alpha = Double(pixels[index + 3]) / 255.0
      guard alpha > 0.05 else {
        return 0
      }
      let maxChannel = max(red, green, blue)
      let minChannel = min(red, green, blue)
      let saturation = maxChannel == 0 ? 0 : (maxChannel - minChannel) / maxChannel
      let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
      let cloudBrightness = max(0, luminance - 0.16)
      let cloudWhiteness = 1.0 - min(max(saturation, 0), 1)
      return cloudBrightness * (0.62 + 0.38 * cloudWhiteness)
    }
  }

  private static func tropicalTidbitsCloudScoreAt(
    pixels: [UInt8],
    width: Int,
    height: Int,
    x: Double,
    y: Double,
    isColorizedIR: Bool
  ) -> Double {
    let color = colorAt(pixels: pixels, width: width, height: height, x: x, y: y)
    guard color.alpha > 0.05 else {
      return 0
    }
    let maxChannel = max(color.red, color.green, color.blue)
    let minChannel = min(color.red, color.green, color.blue)
    let saturation = maxChannel == 0 ? 0 : (maxChannel - minChannel) / maxChannel
    let luminance = 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
    let cloudWhiteness = 1.0 - min(max(saturation, 0), 1)

    if isColorizedIR {
      func ramp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max((value - low) / max(high - low, 0.000001), 0), 1)
      }
      let magenta = ramp(color.red, 0.42, 0.84)
        * ramp(color.blue, 0.28, 0.73)
        * ramp(color.red - color.green - 0.08, 0, 0.30)
      let red = ramp(color.red, 0.10, 0.65)
        * ramp(color.red - color.green + 0.02, 0, 0.38)
        * ramp(color.red - color.blue + 0.02, 0, 0.38)
      let yellow = ramp(color.red, 0.55, 0.90)
        * ramp(color.green, 0.25, 0.85)
        * ramp(color.red - color.blue - 0.18, 0, 0.40)
      let green = ramp(color.green, 0.35, 0.90)
        * ramp(color.green - color.blue + 0.02, 0, 0.45) * 0.58
      let cyan = ramp(color.blue, 0.35, 0.90)
        * ramp(color.green, 0.35, 0.90)
        * ramp(color.green - color.red - 0.05, 0, 0.45) * 0.42
      let blue = ramp(color.blue, 0.30, 0.90)
        * ramp(color.blue - color.red + 0.03, 0, 0.45) * 0.38
      let darkCold = ramp(0.40 - luminance, 0, 0.34) * 0.62
      let coldSignal = max(
        max(max(magenta, red * 0.92), max(yellow * 0.72, green)),
        max(max(cyan, blue), darkCold)
      )
      return min(max(coldSignal, 0), 1)
    }

    let cloudBrightness = min(max((luminance - 0.12) / 0.78, 0), 1)
    return pow(cloudBrightness * (0.58 + 0.42 * cloudWhiteness), 1.08)
  }

  private static func colorAt(pixels: [UInt8], width: Int, height: Int, x: Double, y: Double) -> (red: Double, green: Double, blue: Double, alpha: Double) {
    let clampedX = min(max(x, 0), Double(width - 1))
    let clampedY = min(max(y, 0), Double(height - 1))
    let x0 = Int(floor(clampedX))
    let y0 = Int(floor(clampedY))
    let x1 = min(x0 + 1, width - 1)
    let y1 = min(y0 + 1, height - 1)
    let fx = clampedX - Double(x0)
    let fy = clampedY - Double(y0)

    let c00 = pixelColor(pixels: pixels, width: width, x: x0, y: y0)
    let c10 = pixelColor(pixels: pixels, width: width, x: x1, y: y0)
    let c01 = pixelColor(pixels: pixels, width: width, x: x0, y: y1)
    let c11 = pixelColor(pixels: pixels, width: width, x: x1, y: y1)

    func blend(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
      let top = a * (1 - fx) + b * fx
      let bottom = c * (1 - fx) + d * fx
      return top * (1 - fy) + bottom * fy
    }

    return (
      red: blend(c00.red, c10.red, c01.red, c11.red),
      green: blend(c00.green, c10.green, c01.green, c11.green),
      blue: blend(c00.blue, c10.blue, c01.blue, c11.blue),
      alpha: blend(c00.alpha, c10.alpha, c01.alpha, c11.alpha)
    )
  }

  private static func pixelColor(pixels: [UInt8], width: Int, x: Int, y: Int) -> (red: Double, green: Double, blue: Double, alpha: Double) {
    let index = (y * width + x) * 4
    return (
      red: Double(pixels[index]) / 255.0,
      green: Double(pixels[index + 1]) / 255.0,
      blue: Double(pixels[index + 2]) / 255.0,
      alpha: Double(pixels[index + 3]) / 255.0
    )
  }

  private static func weightedCloudCenter(scores: [Double], side: Int) -> (x: Double, y: Double) {
    let margin = Int(Double(side) * 0.08)
    var total = 0.0
    var weightedX = 0.0
    var weightedY = 0.0
    for y in margin..<(side - margin) {
      for x in margin..<(side - margin) {
        let score = scores[y * side + x]
        let weight = pow(max(0, score - 0.08), 2.0)
        total += weight
        weightedX += Double(x) * weight
        weightedY += Double(y) * weight
      }
    }
    guard total > 0.0001 else {
      return (Double(side - 1) * 0.5, Double(side - 1) * 0.5)
    }
    return (weightedX / total, weightedY / total)
  }

  private static func scoreAt(_ scores: [Double], side: Int, x: Double, y: Double) -> Double {
    let clampedX = min(max(x, 0), Double(side - 1))
    let clampedY = min(max(y, 0), Double(side - 1))
    let x0 = Int(floor(clampedX))
    let y0 = Int(floor(clampedY))
    let x1 = min(x0 + 1, side - 1)
    let y1 = min(y0 + 1, side - 1)
    let fx = clampedX - Double(x0)
    let fy = clampedY - Double(y0)
    let top = scores[y0 * side + x0] * (1 - fx) + scores[y0 * side + x1] * fx
    let bottom = scores[y1 * side + x0] * (1 - fx) + scores[y1 * side + x1] * fx
    return top * (1 - fy) + bottom * fy
  }

  private static func infraredScoreAt(pixels: [UInt8], width: Int, height: Int, x: Double, y: Double) -> Double {
    let center = luminanceAt(pixels: pixels, width: width, height: height, x: x, y: y)
    let neighborhoodOffsets = [
      (-2.5, 0.0), (2.5, 0.0), (0.0, -2.5), (0.0, 2.5),
      (-1.8, -1.8), (1.8, -1.8), (-1.8, 1.8), (1.8, 1.8)
    ]
    let neighborhood = neighborhoodOffsets.reduce(0.0) { total, offset in
      total + luminanceAt(pixels: pixels, width: width, height: height, x: x + offset.0, y: y + offset.1)
    } / Double(neighborhoodOffsets.count)
    let lineExcess = max(0, center - neighborhood - 0.10)
    let cleaned = max(0, center - lineExcess * 0.88)
    let luminance = cleaned * 0.72 + neighborhood * 0.28
    let cloudBrightness = min(max((luminance - 0.08) / 0.78, 0), 1)
    return pow(cloudBrightness, 1.18)
  }

  private static func luminanceAt(pixels: [UInt8], width: Int, height: Int, x: Double, y: Double) -> Double {
    let clampedX = min(max(x, 0), Double(width - 1))
    let clampedY = min(max(y, 0), Double(height - 1))
    let x0 = Int(floor(clampedX))
    let y0 = Int(floor(clampedY))
    let x1 = min(x0 + 1, width - 1)
    let y1 = min(y0 + 1, height - 1)
    let fx = clampedX - Double(x0)
    let fy = clampedY - Double(y0)

    let top = pixelLuminance(pixels: pixels, width: width, x: x0, y: y0) * (1 - fx)
      + pixelLuminance(pixels: pixels, width: width, x: x1, y: y0) * fx
    let bottom = pixelLuminance(pixels: pixels, width: width, x: x0, y: y1) * (1 - fx)
      + pixelLuminance(pixels: pixels, width: width, x: x1, y: y1) * fx
    return top * (1 - fy) + bottom * fy
  }

  private static func pixelLuminance(pixels: [UInt8], width: Int, x: Int, y: Int) -> Double {
    let index = (y * width + x) * 4
    let red = Double(pixels[index]) / 255.0
    let green = Double(pixels[index + 1]) / 255.0
    let blue = Double(pixels[index + 2]) / 255.0
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue
  }

  private static func himawariFullDiskPoint(latitude: Double, longitude: Double, width: Int, height: Int) -> CGPoint? {
    let degreesToRadians = Double.pi / 180.0
    let equatorialRadius = 6_378.137
    let polarRadius = 6_356.7523
    let satelliteRadius = 42_164.0
    let subSatelliteLongitude = 140.7 * degreesToRadians
    let latitudeRadians = latitude * degreesToRadians
    let longitudeRadians = longitude * degreesToRadians - subSatelliteLongitude
    let radiusRatioSquared = pow(polarRadius / equatorialRadius, 2.0)
    let geocentricLatitude = atan(radiusRatioSquared * tan(latitudeRadians))
    let earthRadiusAtLatitude = polarRadius / sqrt(1.0 - (1.0 - radiusRatioSquared) * pow(cos(geocentricLatitude), 2.0))
    let sx = satelliteRadius - earthRadiusAtLatitude * cos(geocentricLatitude) * cos(longitudeRadians)
    let sy = -earthRadiusAtLatitude * cos(geocentricLatitude) * sin(longitudeRadians)
    let sz = earthRadiusAtLatitude * sin(geocentricLatitude)
    guard sx > 0 else {
      return nil
    }

    let xAngle = atan(sy / sx)
    let yAngle = atan(sz / sqrt(sx * sx + sy * sy))
    let maxAngle = asin(equatorialRadius / satelliteRadius)
    let diskSide = Double(min(width, height))
    let diskRadius = diskSide * 0.5
    let centerX = Double(width) * 0.5
    let centerY = diskSide * 0.5
    let pixelX = centerX - xAngle / maxAngle * diskRadius
    let pixelY = centerY - yAngle / maxAngle * diskRadius
    guard pixelX.isFinite, pixelY.isFinite else {
      return nil
    }
    return CGPoint(x: pixelX, y: pixelY)
  }

  private static func normalize(_ values: [Double]) -> [Float] {
    guard !values.isEmpty else {
      return []
    }
    let sorted = values.sorted()
    let low = sorted[min(sorted.count - 1, max(0, Int(Double(sorted.count) * 0.08)))]
    let high = sorted[min(sorted.count - 1, max(0, Int(Double(sorted.count) * 0.96)))]
    let span = max(0.05, high - low)
    return values.map { value in
      let normalized = min(max((value - low) / span, 0), 1)
      return Float(pow(normalized, 1.25))
    }
  }

  private static func smooth(_ values: [Float], dimension: Int, passes: Int) -> [Float] {
    guard values.count == dimension * dimension, dimension > 2, passes > 0 else {
      return values
    }
    var current = values
    for _ in 0..<passes {
      var next = current
      for y in 0..<dimension {
        for x in 0..<dimension {
          var total = 0.0
          var weightTotal = 0.0
          for dy in -1...1 {
            for dx in -1...1 {
              let sampleX = min(max(x + dx, 0), dimension - 1)
              let sampleY = min(max(y + dy, 0), dimension - 1)
              let weight = dx == 0 && dy == 0 ? 4.0 : (dx == 0 || dy == 0 ? 2.0 : 1.0)
              total += Double(current[sampleY * dimension + sampleX]) * weight
              weightTotal += weight
            }
          }
          next[y * dimension + x] = Float(total / weightTotal)
        }
      }
      current = next
    }
    return current
  }

  private static func blendDetail(base: [Float], detail: [Float], dimension: Int, strength: Double) -> [Float] {
    guard base.count == detail.count, base.count == dimension * dimension else {
      return base
    }
    let broad = smooth(detail, dimension: dimension, passes: 7)
    return base.indices.map { index in
      let highFrequency = Double(detail[index] - broad[index])
      let value = Double(base[index]) + highFrequency * strength
      return Float(min(max(value, 0), 1))
    }
  }

  private static func boolSetting(
    _ key: String,
    defaultValue: Bool
  ) -> Bool {
    guard let raw = ProcessInfo.processInfo.environment[key]?.lowercased() else {
      return defaultValue
    }
    switch raw {
    case "1", "true", "yes", "on":
      return true
    case "0", "false", "no", "off":
      return false
    default:
      return defaultValue
    }
  }

  private static func doubleSetting(
    _ key: String,
    defaultValue: Double
  ) -> Double {
    guard let raw = ProcessInfo.processInfo.environment[key],
          let value = Double(raw),
          value.isFinite else {
      return defaultValue
    }
    return value
  }

  private struct CloudTopReliefHeightmapFeatureToggles {
    let domeSuppressionEnabled: Bool
    let backgroundFlatteningEnabled: Bool
    let eyeDepressionEnabled: Bool
    let eyewallRingEnabled: Bool
    let spiralBandEnabled: Bool
    let finalSmoothingEnabled: Bool

    static let production = Self(
      domeSuppressionEnabled: true,
      backgroundFlatteningEnabled: true,
      eyeDepressionEnabled: true,
      eyewallRingEnabled: true,
      spiralBandEnabled: true,
      finalSmoothingEnabled: true
    )

    static let allDisabled = Self(
      domeSuppressionEnabled: false,
      backgroundFlatteningEnabled: false,
      eyeDepressionEnabled: false,
      eyewallRingEnabled: false,
      spiralBandEnabled: false,
      finalSmoothingEnabled: false
    )

    static let comparisonBaseline = Self(
      domeSuppressionEnabled: true,
      backgroundFlatteningEnabled: true,
      eyeDepressionEnabled: true,
      eyewallRingEnabled: true,
      spiralBandEnabled: true,
      finalSmoothingEnabled: true
    )

    func withToggles(
      domeSuppressionEnabled: Bool? = nil,
      backgroundFlatteningEnabled: Bool? = nil,
      eyeDepressionEnabled: Bool? = nil,
      eyewallRingEnabled: Bool? = nil,
      spiralBandEnabled: Bool? = nil,
      finalSmoothingEnabled: Bool? = nil
    ) -> Self {
      Self(
        domeSuppressionEnabled: domeSuppressionEnabled ?? self.domeSuppressionEnabled,
        backgroundFlatteningEnabled: backgroundFlatteningEnabled ?? self.backgroundFlatteningEnabled,
        eyeDepressionEnabled: eyeDepressionEnabled ?? self.eyeDepressionEnabled,
        eyewallRingEnabled: eyewallRingEnabled ?? self.eyewallRingEnabled,
        spiralBandEnabled: spiralBandEnabled ?? self.spiralBandEnabled,
        finalSmoothingEnabled: finalSmoothingEnabled ?? self.finalSmoothingEnabled
      )
    }

    func only(onlyDomeSuppression: Bool = false, onlyBackgroundFlattening: Bool = false, onlyEyeDepression: Bool = false, onlyEyewallRing: Bool = false, onlySpiralBand: Bool = false, onlyFinalSmoothing: Bool = false) -> Self {
      let selectedCount = [onlyDomeSuppression, onlyBackgroundFlattening, onlyEyeDepression, onlyEyewallRing, onlySpiralBand, onlyFinalSmoothing].filter { $0 }.count
      guard selectedCount == 1 else {
        return .allDisabled
      }

      return .allDisabled
        .withToggles(
          domeSuppressionEnabled: onlyDomeSuppression ? true : nil,
          backgroundFlatteningEnabled: onlyBackgroundFlattening ? true : nil,
          eyeDepressionEnabled: onlyEyeDepression ? true : nil,
          eyewallRingEnabled: onlyEyewallRing ? true : nil,
          spiralBandEnabled: onlySpiralBand ? true : nil,
          finalSmoothingEnabled: onlyFinalSmoothing ? true : nil
        )
    }

    func applyingEnvironmentOverrides() -> Self {
      Self(
        domeSuppressionEnabled: boolSetting("EXTREMEWEATHER_RELIEF_DOME_SUPPRESSION", defaultValue: domeSuppressionEnabled),
        backgroundFlatteningEnabled: boolSetting("EXTREMEWEATHER_RELIEF_BACKGROUND_FLATTENING", defaultValue: backgroundFlatteningEnabled),
        eyeDepressionEnabled: boolSetting("EXTREMEWEATHER_RELIEF_EYE_DEPRESSION", defaultValue: eyeDepressionEnabled),
        eyewallRingEnabled: boolSetting("EXTREMEWEATHER_RELIEF_EYEWALL_RING", defaultValue: eyewallRingEnabled),
        spiralBandEnabled: boolSetting("EXTREMEWEATHER_RELIEF_SPIRAL_BAND", defaultValue: spiralBandEnabled),
        finalSmoothingEnabled: boolSetting("EXTREMEWEATHER_RELIEF_FINAL_SMOOTHING", defaultValue: finalSmoothingEnabled)
      )
    }
  }

  private struct CloudTopReliefHeightmapParameters {
    let maskLow: Double
    let maskHigh: Double
    let baseCloudWeight: Double
    let detailWeight: Double
    let spiralBandWeight: Double
    let eyewallStrength: Double
    let eyeDepth: Double
    let eyeRadius: Double
    let eyewallInnerRadius: Double
    let eyewallOuterRadius: Double
    let eyewallWidth: Double
    let baseGamma: Double
    let finalGamma: Double
    let domeSuppression: Double
    let stormMaskGamma: Double
    let finalSmoothRadius: Int
    let outerBandStrength: Double
    let radialSpikeSuppression: Double
    let stormMaskFeather: Double
    let spiralBandBlurRadius: Int
    let spiralBandThreshold: Double
    let transitionFeather: Double
    let featureToggles: CloudTopReliefHeightmapFeatureToggles

    static func tunedForTyphoonRelief(
      isInfrared: Bool,
      detailStrength: Double,
      featureToggles: CloudTopReliefHeightmapFeatureToggles = .production
    ) -> Self {
      Self(
        maskLow: isInfrared ? 0.18 : 0.22,
        maskHigh: isInfrared ? 0.50 : 0.58,
        baseCloudWeight: isInfrared ? 0.24 : 0.21,
        detailWeight: min(detailStrength, isInfrared ? 0.055 : 0.070),
        spiralBandWeight: isInfrared ? 0.30 : 0.27,
        eyewallStrength: isInfrared ? 0.62 : 0.58,
        eyeDepth: isInfrared ? 0.58 : 0.54,
        eyeRadius: isInfrared ? 0.048 : 0.056,
        eyewallInnerRadius: isInfrared ? 0.118 : 0.128,
        eyewallOuterRadius: isInfrared ? 0.188 : 0.204,
        eyewallWidth: 0.040,
        baseGamma: isInfrared ? 1.26 : 1.18,
        finalGamma: 0.92,
        domeSuppression: isInfrared ? 0.58 : 0.52,
        stormMaskGamma: isInfrared ? 1.38 : 1.46,
        finalSmoothRadius: isInfrared ? 3 : 2,
        outerBandStrength: isInfrared ? 0.34 : 0.30,
        radialSpikeSuppression: isInfrared ? 0.62 : 0.54,
        stormMaskFeather: isInfrared ? 0.92 : 1.02,
        spiralBandBlurRadius: isInfrared ? 1 : 1,
        spiralBandThreshold: isInfrared ? 0.16 : 0.15,
        transitionFeather: isInfrared ? 1.18 : 1.10,
        featureToggles: featureToggles.applyingEnvironmentOverrides()
      )
    }

    func applyingEnvironmentOverrides() -> Self {
      Self(
        maskLow: doubleSetting("EXTREMEWEATHER_RELIEF_MASK_LOW", defaultValue: maskLow),
        maskHigh: doubleSetting("EXTREMEWEATHER_RELIEF_MASK_HIGH", defaultValue: maskHigh),
        baseCloudWeight: doubleSetting("EXTREMEWEATHER_RELIEF_BASE_CLOUD_WEIGHT", defaultValue: baseCloudWeight),
        detailWeight: doubleSetting("EXTREMEWEATHER_RELIEF_DETAIL_WEIGHT", defaultValue: detailWeight),
        spiralBandWeight: doubleSetting("EXTREMEWEATHER_RELIEF_SPIRAL_BAND_WEIGHT", defaultValue: spiralBandWeight),
        eyewallStrength: doubleSetting("EXTREMEWEATHER_RELIEF_EYEWALL_STRENGTH", defaultValue: eyewallStrength),
        eyeDepth: doubleSetting("EXTREMEWEATHER_RELIEF_EYE_DEPTH", defaultValue: eyeDepth),
        eyeRadius: doubleSetting("EXTREMEWEATHER_RELIEF_EYE_RADIUS", defaultValue: eyeRadius),
        eyewallInnerRadius: doubleSetting("EXTREMEWEATHER_RELIEF_EYEWALL_INNER_RADIUS", defaultValue: eyewallInnerRadius),
        eyewallOuterRadius: doubleSetting("EXTREMEWEATHER_RELIEF_EYEWALL_OUTER_RADIUS", defaultValue: eyewallOuterRadius),
        eyewallWidth: doubleSetting("EXTREMEWEATHER_RELIEF_EYEWALL_WIDTH", defaultValue: eyewallWidth),
        baseGamma: doubleSetting("EXTREMEWEATHER_RELIEF_BASE_GAMMA", defaultValue: baseGamma),
        finalGamma: doubleSetting("EXTREMEWEATHER_RELIEF_FINAL_GAMMA", defaultValue: finalGamma),
        domeSuppression: doubleSetting("EXTREMEWEATHER_RELIEF_DOME_SUPPRESSION_STRENGTH", defaultValue: domeSuppression),
        stormMaskGamma: doubleSetting("EXTREMEWEATHER_RELIEF_STORM_MASK_GAMMA", defaultValue: stormMaskGamma),
        finalSmoothRadius: Int(doubleSetting("EXTREMEWEATHER_RELIEF_FINAL_SMOOTH_RADIUS", defaultValue: Double(finalSmoothRadius)).rounded()),
        outerBandStrength: doubleSetting("EXTREMEWEATHER_RELIEF_OUTER_BAND_STRENGTH", defaultValue: outerBandStrength),
        radialSpikeSuppression: doubleSetting("EXTREMEWEATHER_RELIEF_RADIAL_SPIKE_SUPPRESSION", defaultValue: radialSpikeSuppression),
        stormMaskFeather: doubleSetting("EXTREMEWEATHER_RELIEF_STORM_MASK_FEATHER", defaultValue: stormMaskFeather),
        spiralBandBlurRadius: Int(doubleSetting("EXTREMEWEATHER_RELIEF_SPIRAL_BAND_BLUR_RADIUS", defaultValue: Double(spiralBandBlurRadius)).rounded()),
        spiralBandThreshold: doubleSetting("EXTREMEWEATHER_RELIEF_SPIRAL_BAND_THRESHOLD", defaultValue: spiralBandThreshold),
        transitionFeather: doubleSetting("EXTREMEWEATHER_RELIEF_TRANSITION_FEATHER", defaultValue: transitionFeather),
        featureToggles: featureToggles.applyingEnvironmentOverrides()
      )
    }
  }

  private static func sourceLoyalInfraredHeightmap(
    from normalized: [Float],
    dimension: Int,
    debugName: String
  ) -> [Float] {
    guard normalized.count == dimension * dimension, dimension > 8 else {
      return normalized
    }
    let cloudMask = normalized.map { value -> Float in
      Float(pow(smoothstep(edge0: 0.045, edge1: 0.30, value: Double(value)), 0.78))
    }
    let cloudOnly = normalized.indices.map { normalized[$0] * cloudMask[$0] }
    let mediumCloud = smooth(cloudOnly, dimension: dimension, passes: 3)
    let broadCloud = smooth(cloudOnly, dimension: dimension, passes: 13)
    let cloudShield = smooth(cloudOnly, dimension: dimension, passes: 30)
    let ridge = mediumCloud.indices.map { index -> Float in
      let signal = max(0, Double(mediumCloud[index]) - Double(broadCloud[index]) * 0.78)
      return Float(min(signal * 2.15, 1))
    }
    var final = [Float](repeating: 0, count: normalized.count)
    for index in final.indices {
      let body = Double(broadCloud[index]) * 0.38
        + Double(mediumCloud[index]) * 0.34
        + Double(cloudShield[index]) * 0.22
      let ridgeLift = Double(ridge[index]) * 0.06
      let shieldMask = smoothstep(edge0: 0.018, edge1: 0.22, value: Double(cloudShield[index]))
      let mask = max(Double(cloudMask[index]), shieldMask * 0.82)
      let compressed = pow(min(max(body + ridgeLift, 0), 1), 0.82)
      final[index] = Float(min(max(compressed * pow(mask, 0.58), 0), 0.78))
    }
    final = smooth(final, dimension: dimension, passes: 2)
    debugWriteHeightmap(normalized, dimension: dimension, name: "\(debugName)_sourceScore")
    debugWriteHeightmap(cloudMask, dimension: dimension, name: "\(debugName)_sourceMask")
    debugWriteHeightmap(broadCloud, dimension: dimension, name: "\(debugName)_sourceBroadCloud")
    debugWriteHeightmap(ridge, dimension: dimension, name: "\(debugName)_sourceRidge")
    debugWriteHeightmap(final, dimension: dimension, name: "\(debugName)_sourceLoyalFinal")
    return final
  }

  private static func structuredTyphoonHeightmap(
    from rawValues: [Double],
    dimension: Int,
    detailStrength: Double,
    isInfrared: Bool,
    debugName: String,
    eyeCenterOutput: ((Double, Double) -> Void)? = nil
  ) -> [Float] {
    let normalized = normalize(rawValues)
    guard normalized.count == dimension * dimension, dimension > 8 else {
      return normalized
    }

      let parameters = CloudTopReliefHeightmapParameters.tunedForTyphoonRelief(
      isInfrared: isInfrared,
      detailStrength: detailStrength,
      featureToggles: .comparisonBaseline
    ).applyingEnvironmentOverrides()
    let cloudMask = normalized.map { value -> Float in
      let soft = smoothstep(edge0: parameters.maskLow, edge1: parameters.maskHigh, value: Double(value))
      return Float(pow(soft, parameters.stormMaskGamma))
    }
    var stormMask = cloudMask
    let cloudOnly = normalized.indices.map { index -> Float in
      normalized[index] * cloudMask[index]
    }
    let broadCloud = smooth(cloudOnly, dimension: dimension, passes: isInfrared ? 11 : 8)
    let baseCloud = broadCloud.map { value -> Float in
      Float(pow(Double(value), parameters.baseGamma))
    }
    let domeTrend = smooth(baseCloud, dimension: dimension, passes: isInfrared ? 34 : 26)
    let domeSuppressedBase = baseCloud.indices.map { index -> Float in
      let value = max(0, Double(baseCloud[index]) - Double(domeTrend[index]) * parameters.domeSuppression)
      return Float(min(max(value, 0), 1))
    }
    let mediumCloud = smooth(cloudOnly, dimension: dimension, passes: isInfrared ? 3 : 2)
    let bandpassCloud = smooth(cloudOnly, dimension: dimension, passes: isInfrared ? 6 : 5)
    let imageRidgeBand = smooth(
      mediumCloud.indices.map { index -> Float in
        let ridge = max(0, Double(mediumCloud[index]) - Double(broadCloud[index]) * 0.78)
        return Float(min(max(ridge * Double(cloudMask[index]) * 3.7, 0), 1))
      },
      dimension: dimension,
      passes: 1
    )
    let outerRidgeBand = smooth(
      mediumCloud.indices.map { index -> Float in
        let dog = max(0, Double(mediumCloud[index]) - Double(bandpassCloud[index]) * 0.84)
        let ridge = pow(min(max(dog * 4.4, 0), 1), 0.82)
        return Float(ridge * Double(cloudMask[index]))
      },
      dimension: dimension,
      passes: 3
    )
    let blurredOriginal = smooth(normalized, dimension: dimension, passes: isInfrared ? 5 : 4)
    let fineDetail = normalized.indices.map { index -> Float in
      let highFrequency = max(0, Double(normalized[index] - blurredOriginal[index]))
      return Float(min(max(highFrequency * Double(cloudMask[index]), 0), 1))
    }
    let localContrast = localContrastMap(normalized, dimension: dimension)
    let estimatedEyeCenter = estimateEyeCenter(in: normalized, baseCloud: baseCloud, dimension: dimension)
    let eyeCenter = (
      u: estimatedEyeCenter.u * 0.60,
      v: estimatedEyeCenter.v * 0.60
    )
    eyeCenterOutput?(eyeCenter.u, eyeCenter.v)

    var baseProfile = [Float](repeating: 0, count: dimension * dimension)
    var suppressedBaseProfile = [Float](repeating: 0, count: dimension * dimension)
    var detailProfile = [Float](repeating: 0, count: dimension * dimension)
    var spiralProfile = [Float](repeating: 0, count: dimension * dimension)
    var eyewallProfile = [Float](repeating: 0, count: dimension * dimension)
    var eyeProfile = [Float](repeating: 0, count: dimension * dimension)
    var innerVortexProfile = [Float](repeating: 0, count: dimension * dimension)
    var eyeMask = [Float](repeating: 0, count: dimension * dimension)
    var eyewallMask = [Float](repeating: 0, count: dimension * dimension)
    var spiralMask = [Float](repeating: 0, count: dimension * dimension)
    var radialProfileMask = [Float](repeating: 0, count: dimension * dimension)
    for y in 0..<dimension {
      for x in 0..<dimension {
        let index = y * dimension + x
        let u = Double(x) / Double(dimension - 1) * 2.0 - 1.0
        let v = Double(y) / Double(dimension - 1) * 2.0 - 1.0
        let dx = u - eyeCenter.u
        let dy = (v - eyeCenter.v) / 0.86
        let radius = sqrt(dx * dx + dy * dy)
        let angle = atan2(dy, dx)
        let radialProfile = typhoonRadialLayerProfile(radius: radius, angle: angle)
        let rawMask = Double(cloudMask[index])
        let eyeCoreExclusion = 1.0 - gaussian(radius, width: parameters.eyeRadius * 1.15) * 0.96
        let innerVortexFill = gaussian(radius - 0.34, width: 0.32)
          * smoothstep(edge0: 0.10, edge1: 0.48, value: radius)
          * max(eyeCoreExclusion, 0)
          * 0.50
        let radialFeather = smoothstep(edge0: parameters.transitionFeather + 0.10, edge1: 0.58, value: radius)
        let mask = max(rawMask, innerVortexFill) * radialFeather
        stormMask[index] = Float(min(max(mask, 0), 1))
        radialProfileMask[index] = Float(radialProfile.height)
        let rainbandZone = min(
          max(radialProfile.rainband * 0.95 + radialProfile.outerBand * 0.74 + radialProfile.outflow * 0.28, 0),
          1
        ) * mask
        let annular = min(
          max(radialProfile.eyewall * 0.22 + radialProfile.rainband * 0.78 + radialProfile.outerBand * 0.58, 0),
          1
        ) * mask
        let syntheticSpiral = max(
          spiralBand(radius: radius, angle: angle, turn: 7.1, offset: 0.35, width: 0.125),
          spiralBand(radius: radius, angle: angle, turn: 6.1, offset: 2.18, width: 0.15)
        ) * annular
        let contrastBand = min(Double(localContrast[index]) * (isInfrared ? 1.55 : 1.25), 1.0) * annular
        let outerSpiralRidges = typhoonOuterSpiralRidges(radius: radius, angle: angle)
        let outerImageRidge = Double(outerRidgeBand[index])
          * mask
          * (radialProfile.outerBand * 0.74 + radialProfile.rainband * 0.38 + radialProfile.outflow * 0.18)
        let imageRidge = Double(imageRidgeBand[index])
          * rainbandZone
          * smoothstep(edge0: 0.20, edge1: 0.92, value: radius)
        let polarRidge = polarBandRidge(
          imageRidgeBand,
          dimension: dimension,
          u: u,
          v: v,
          eyeCenter: eyeCenter
        ) * rainbandZone * smoothstep(edge0: 0.22, edge1: 0.96, value: radius)
        let transversePhase = sin(u * 18.0 - v * 10.5 + angle * 1.8)
        let transverseLine = pow(max(0, transversePhase), 3.0)
          * rainbandZone
          * (radialProfile.outflow * 0.74 + radialProfile.outerBand * 0.26)
          * (1.0 - parameters.radialSpikeSuppression * 0.55)
        let spiralBand = min(max(
          syntheticSpiral * 0.055
            + contrastBand * 0.16
            + imageRidge * 0.34
            + polarRidge * 0.18
            + transverseLine * 0.020
            + outerImageRidge * 0.42
            + outerSpiralRidges * parameters.outerBandStrength * 0.46,
          0
        ), 1)
        let eyeCore = gaussian(radius, width: parameters.eyeRadius * 0.72)
        let eyeMoat = gaussian(radius - parameters.eyeRadius * 1.55, width: parameters.eyeRadius * 0.82) * 0.28
        let eyeDepression = min(max(eyeCore + eyeMoat, 0), 1)
          * smoothstep(edge0: 0.14, edge1: 0.50, value: Double(baseCloud[index]) + mask * 0.54)
        let ringPlateau = smoothstep(edge0: parameters.eyewallInnerRadius - parameters.eyewallWidth, edge1: parameters.eyewallInnerRadius, value: radius)
          * smoothstep(edge0: parameters.eyewallOuterRadius + parameters.eyewallWidth, edge1: parameters.eyewallOuterRadius, value: radius)
        let ringCrestRadius = (parameters.eyewallInnerRadius + parameters.eyewallOuterRadius) * 0.5
        let ringCrest = gaussian(radius - ringCrestRadius, width: parameters.eyewallWidth)
        let eyewallRing = min(max(ringPlateau * 0.36 + ringCrest * 0.62, 0), 1)
          * smoothstep(edge0: 0.16, edge1: 0.62, value: Double(baseCloud[index]) + mask * 0.42)

        let radialScale = radialProfile.height
        baseProfile[index] = Float(parameters.baseCloudWeight * Double(baseCloud[index]) * radialScale)
        suppressedBaseProfile[index] = Float(parameters.baseCloudWeight * Double(domeSuppressedBase[index]) * radialScale)
        detailProfile[index] = Float(parameters.detailWeight * Double(fineDetail[index]) * radialScale)
        spiralProfile[index] = Float(min(max(spiralBand, 0), 1))
        eyewallProfile[index] = Float(parameters.eyewallStrength * eyewallRing)
        eyeProfile[index] = Float(parameters.eyeDepth * eyeDepression)
        innerVortexProfile[index] = Float(0.045 * innerVortexFill)
        eyeMask[index] = Float(min(max(eyeDepression, 0), 1))
        eyewallMask[index] = Float(min(max(eyewallRing, 0), 1))
        spiralMask[index] = Float(min(max(spiralBand, 0), 1))
      }
    }

    let spiralRaw = smooth(spiralProfile, dimension: dimension, passes: max(1, parameters.spiralBandBlurRadius))
    let spiralBandFiltered = spiralRaw.map { value -> Float in
      let threshold = min(max(parameters.spiralBandThreshold, 0), 0.95)
      let shifted = (Double(value) - threshold) / max(1 - threshold, 0.05)
      return Float(min(max(shifted, 0), 1))
    }

    func composeHeightmap(using toggles: CloudTopReliefHeightmapFeatureToggles) -> [Float] {
      var heightmap = [Float](repeating: 0, count: dimension * dimension)
      for index in 0..<dimension * dimension {
        let base = Double(toggles.domeSuppressionEnabled ? suppressedBaseProfile[index] : baseProfile[index])
        let detail = Double(detailProfile[index])
        let spiral = Double(spiralBandFiltered[index]) * parameters.spiralBandWeight
        let eye = Double(eyeProfile[index])
        let eyewall = Double(eyewallProfile[index])
        let inner = Double(innerVortexProfile[index])
        let mask = Double(stormMask[index])
        var height = base
          + detail
          + (toggles.spiralBandEnabled ? spiral : 0)
          + (toggles.eyewallRingEnabled ? eyewall : 0)
          - (toggles.eyeDepressionEnabled ? eye : 0)
          + inner
        if !toggles.backgroundFlatteningEnabled {
          // keep explicit shape in core while comparing feature deltas
        } else {
          height *= pow(mask, parameters.stormMaskFeather)
        }
        height += pow(mask, 1.8) * Double(radialProfileMask[index]) * 0.030
        heightmap[index] = Float(min(max(height, 0), 1))
      }
      if toggles.finalSmoothingEnabled && parameters.finalSmoothRadius > 0 {
        heightmap = smooth(heightmap, dimension: dimension, passes: parameters.finalSmoothRadius)
      }
      return heightmap.map { Float(pow(min(max(Double($0), 0), 1), parameters.finalGamma)) }
    }

    let final = composeHeightmap(using: parameters.featureToggles)
    debugWriteHeightmap(baseCloud, dimension: dimension, name: "\(debugName)_baseCloud")
    debugWriteHeightmap(domeTrend, dimension: dimension, name: "\(debugName)_domeTrend")
    debugWriteHeightmap(parameters.featureToggles.domeSuppressionEnabled ? domeSuppressedBase : baseCloud, dimension: dimension, name: "\(debugName)_detrendedBase")
    debugWriteHeightmap(fineDetail, dimension: dimension, name: "\(debugName)_detail")
    debugWriteHeightmap(stormMask, dimension: dimension, name: "\(debugName)_stormMask")
    debugWriteHeightmap(radialProfileMask, dimension: dimension, name: "\(debugName)_radialProfile")
    debugWriteHeightmap(eyeMask, dimension: dimension, name: "\(debugName)_eyeMask")
    debugWriteHeightmap(eyewallMask, dimension: dimension, name: "\(debugName)_eyewallRing")
    debugWriteHeightmap(spiralRaw, dimension: dimension, name: "\(debugName)_spiralBandRaw")
    debugWriteHeightmap(spiralBandFiltered, dimension: dimension, name: "\(debugName)_spiralBandFiltered")
    debugWriteHeightmap(final, dimension: dimension, name: "\(debugName)_finalHeightmap")
    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_RELIEF_VARIANTS"] == "1" {
      let baselineToggles = parameters.featureToggles
      let singleDisabledToggles = CloudTopReliefHeightmapFeatureToggles.allDisabled
      let baseline = composeHeightmap(using: baselineToggles)
      let domeSuppressionOff = composeHeightmap(using: baselineToggles.withToggles(domeSuppressionEnabled: false))
      let backgroundFlatteningOff = composeHeightmap(
        using: baselineToggles.withToggles(backgroundFlatteningEnabled: false)
      )
      let eyeDepressionOff = composeHeightmap(using: baselineToggles.withToggles(eyeDepressionEnabled: false))
      let eyewallRingOff = composeHeightmap(using: baselineToggles.withToggles(eyewallRingEnabled: false))
      let spiralBandOff = composeHeightmap(using: baselineToggles.withToggles(spiralBandEnabled: false))
      let smoothingOff = composeHeightmap(using: baselineToggles.withToggles(finalSmoothingEnabled: false))
      let domeSuppressionOnly = composeHeightmap(using: singleDisabledToggles.only(onlyDomeSuppression: true))
      let backgroundFlatteningOnly = composeHeightmap(using: singleDisabledToggles.only(onlyBackgroundFlattening: true))
      let eyeDepressionOnly = composeHeightmap(using: singleDisabledToggles.only(onlyEyeDepression: true))
      let eyewallRingOnly = composeHeightmap(using: singleDisabledToggles.only(onlyEyewallRing: true))
      let spiralBandOnly = composeHeightmap(using: singleDisabledToggles.only(onlySpiralBand: true))
      let smoothingOnly = composeHeightmap(using: singleDisabledToggles.only(onlyFinalSmoothing: true))
      debugWriteHeightmap(baseline, dimension: dimension, name: "\(debugName)_baseline")
      debugWriteHeightmap(domeSuppressionOff, dimension: dimension, name: "\(debugName)_baseline_minus_dome")
      debugWriteHeightmap(backgroundFlatteningOff, dimension: dimension, name: "\(debugName)_baseline_minus_background")
      debugWriteHeightmap(eyeDepressionOff, dimension: dimension, name: "\(debugName)_baseline_minus_eye")
      debugWriteHeightmap(eyewallRingOff, dimension: dimension, name: "\(debugName)_baseline_minus_eyewall")
      debugWriteHeightmap(spiralBandOff, dimension: dimension, name: "\(debugName)_baseline_minus_spiral")
      debugWriteHeightmap(smoothingOff, dimension: dimension, name: "\(debugName)_baseline_minus_smoothing")
      debugWriteHeightmap(domeSuppressionOnly, dimension: dimension, name: "\(debugName)_baseline_plus_dome")
      debugWriteHeightmap(backgroundFlatteningOnly, dimension: dimension, name: "\(debugName)_baseline_plus_background")
      debugWriteHeightmap(eyeDepressionOnly, dimension: dimension, name: "\(debugName)_baseline_plus_eye")
      debugWriteHeightmap(eyewallRingOnly, dimension: dimension, name: "\(debugName)_baseline_plus_eyewall")
      debugWriteHeightmap(spiralBandOnly, dimension: dimension, name: "\(debugName)_baseline_plus_spiral")
      debugWriteHeightmap(smoothingOnly, dimension: dimension, name: "\(debugName)_baseline_plus_smoothing")
    }
    return final
  }

  private static func typhoonRadialLayerProfile(
    radius: Double,
    angle: Double
  ) -> (height: Double, eyewall: Double, rainband: Double, outerBand: Double, outflow: Double) {
    let eyewall = gaussian(radius - 0.165, width: 0.050)
    let rainband = gaussian(radius - 0.49, width: 0.22)
    let outerBand = gaussian(radius - 0.86, width: 0.30)
    let outflow = gaussian(radius - 1.12, width: 0.34)
      * smoothstep(edge0: 0.58, edge1: 0.92, value: radius)
    let innerSpiral = max(
      spiralBand(radius: radius, angle: angle, turn: 7.0, offset: 0.35, width: 0.18),
      spiralBand(radius: radius, angle: angle, turn: 6.2, offset: 2.18, width: 0.20)
    )
    let outerSpiral = max(
      spiralBand(radius: radius, angle: angle, turn: 5.4, offset: -0.95, width: 0.22),
      spiralBand(radius: radius, angle: angle, turn: 4.9, offset: 2.70, width: 0.18)
    )
    let transverse = pow(max(0, sin(angle * 7.0 + radius * 26.0)), 2.4)
    let eyeFloor = 1.0 - gaussian(radius, width: 0.074) * 0.98
    let eyewallTexture = 0.78 + innerSpiral * 0.22
    let rainbandTexture = 0.42 + innerSpiral * 0.46 + outerSpiral * 0.22
    let outerBandTexture = 0.34 + outerSpiral * 0.50 + innerSpiral * 0.12
    let outflowTexture = 0.24 + transverse * 0.42 + outerSpiral * 0.24
    let layered = min(max(
      eyewall * 1.00 * eyewallTexture
        + rainband * 0.78 * rainbandTexture
        + outerBand * 0.58 * outerBandTexture
        + outflow * 0.34 * outflowTexture,
      0
    ), 1)
    return (
      height: layered * max(eyeFloor, 0),
      eyewall: eyewall,
      rainband: rainband,
      outerBand: outerBand,
      outflow: outflow
    )
  }

  private static func typhoonOuterSpiralRidges(radius: Double, angle: Double) -> Double {
    let outerGate = gaussian(radius - 0.84, width: 0.36)
      * smoothstep(edge0: 0.30, edge1: 0.58, value: radius)
      * smoothstep(edge0: 1.26, edge1: 1.00, value: radius)
    let band1 = spiralBand(radius: radius, angle: angle, turn: 5.55, offset: -0.85, width: 0.13)
    let band2 = spiralBand(radius: radius, angle: angle, turn: 4.85, offset: 2.62, width: 0.15)
    let band3 = spiralBand(radius: radius, angle: angle, turn: 6.35, offset: 0.82, width: 0.19)
    let ridge = max(band1, max(band2 * 0.86, band3 * 0.62))
    return min(max(pow(ridge, 1.35) * outerGate, 0), 1)
  }

  private static func localContrastMap(_ values: [Float], dimension: Int) -> [Float] {
    guard values.count == dimension * dimension, dimension > 2 else {
      return values
    }
    var contrast = [Float](repeating: 0, count: values.count)
    for y in 0..<dimension {
      for x in 0..<dimension {
        let center = Double(values[y * dimension + x])
        var total = 0.0
        var count = 0.0
        for dy in -1...1 {
          for dx in -1...1 where dx != 0 || dy != 0 {
            let sampleX = min(max(x + dx, 0), dimension - 1)
            let sampleY = min(max(y + dy, 0), dimension - 1)
            total += abs(center - Double(values[sampleY * dimension + sampleX]))
            count += 1
          }
        }
        contrast[y * dimension + x] = Float(min(total / max(count, 1) * 5.0, 1.0))
      }
    }
    return contrast
  }

  private static func estimateEyeCenter(
    in values: [Float],
    baseCloud: [Float],
    dimension: Int
  ) -> (u: Double, v: Double) {
    var bestScore = -Double.infinity
    var best = (x: dimension / 2, y: dimension / 2)
    let center = Double(dimension - 1) * 0.5
    let searchRadius = Double(dimension) * 0.34

    for y in 0..<dimension {
      for x in 0..<dimension {
        let dx = Double(x) - center
        let dy = Double(y) - center
        let distance = sqrt(dx * dx + dy * dy)
        guard distance <= searchRadius else {
          continue
        }
        let index = y * dimension + x
        let centerValue = Double(values[index])
        let ringAverage = annulusAverage(values, dimension: dimension, x: x, y: y, inner: 9, outer: 22)
        let base = Double(baseCloud[index])
        let centerBias = exp(-pow(distance / max(searchRadius, 1), 2.0))
        let score = max(0, ringAverage - centerValue) * 0.60
          + (1.0 - centerValue) * 0.22
          + base * 0.10
          + centerBias * 0.08
        if ringAverage > 0.18, score > bestScore {
          bestScore = score
          best = (x, y)
        }
      }
    }

    return (
      u: Double(best.x) / Double(dimension - 1) * 2.0 - 1.0,
      v: Double(best.y) / Double(dimension - 1) * 2.0 - 1.0
    )
  }

  private static func annulusAverage(
    _ values: [Float],
    dimension: Int,
    x: Int,
    y: Int,
    inner: Int,
    outer: Int
  ) -> Double {
    var total = 0.0
    var count = 0.0
    for dy in -outer...outer {
      for dx in -outer...outer {
        let radius = sqrt(Double(dx * dx + dy * dy))
        guard radius >= Double(inner), radius <= Double(outer) else {
          continue
        }
        let sampleX = min(max(x + dx, 0), dimension - 1)
        let sampleY = min(max(y + dy, 0), dimension - 1)
        total += Double(values[sampleY * dimension + sampleX])
        count += 1
      }
    }
    return total / max(count, 1)
  }

  private static func polarBandRidge(
    _ values: [Float],
    dimension: Int,
    u: Double,
    v: Double,
    eyeCenter: (u: Double, v: Double)
  ) -> Double {
    let dx = u - eyeCenter.u
    let dy = (v - eyeCenter.v) / 0.86
    let radius = sqrt(dx * dx + dy * dy)
    guard radius > 0.16, radius < 1.12 else {
      return 0
    }
    let angle = atan2(dy, dx)
    let current = Double(sample(values, dimension: dimension, u: u, v: v))
    let radialStep = 0.065
    let angularStep = 0.090
    let inner = samplePolar(values, dimension: dimension, radius: radius - radialStep, angle: angle, eyeCenter: eyeCenter)
    let outer = samplePolar(values, dimension: dimension, radius: radius + radialStep, angle: angle, eyeCenter: eyeCenter)
    let left = samplePolar(values, dimension: dimension, radius: radius, angle: angle - angularStep, eyeCenter: eyeCenter)
    let right = samplePolar(values, dimension: dimension, radius: radius, angle: angle + angularStep, eyeCenter: eyeCenter)
    let leftWide = samplePolar(values, dimension: dimension, radius: radius, angle: angle - angularStep * 1.85, eyeCenter: eyeCenter)
    let rightWide = samplePolar(values, dimension: dimension, radius: radius, angle: angle + angularStep * 1.85, eyeCenter: eyeCenter)
    let angularMean = (Double(leftWide) + Double(left) + current + Double(right) + Double(rightWide)) / 5.0
    let localFloor = (Double(inner) + Double(outer)) * 0.38 + (Double(left) + Double(right)) * 0.12
    let ridge = max(0, angularMean - localFloor)
    let bandContinuity = min(max((angularMean + Double(left) + Double(right)) / 2.5, 0), 1)
    return min(max(ridge * 2.8 + bandContinuity * 0.12, 0), 1)
  }

  private static func samplePolar(
    _ values: [Float],
    dimension: Int,
    radius: Double,
    angle: Double,
    eyeCenter: (u: Double, v: Double)
  ) -> Float {
    let u = eyeCenter.u + cos(angle) * radius
    let v = eyeCenter.v + sin(angle) * radius * 0.86
    return sample(values, dimension: dimension, u: u, v: v)
  }

  private static func sample(_ values: [Float], dimension: Int, u: Double, v: Double) -> Float {
    guard values.count == dimension * dimension, dimension > 1 else {
      return 0
    }
    let x = min(max((u + 1.0) * 0.5 * Double(dimension - 1), 0), Double(dimension - 1))
    let y = min(max((v + 1.0) * 0.5 * Double(dimension - 1), 0), Double(dimension - 1))
    let x0 = Int(floor(x))
    let y0 = Int(floor(y))
    let x1 = min(x0 + 1, dimension - 1)
    let y1 = min(y0 + 1, dimension - 1)
    let tx = x - Double(x0)
    let ty = y - Double(y0)
    let a = Double(values[y0 * dimension + x0])
    let b = Double(values[y0 * dimension + x1])
    let c = Double(values[y1 * dimension + x0])
    let d = Double(values[y1 * dimension + x1])
    let top = a * (1 - tx) + b * tx
    let bottom = c * (1 - tx) + d * tx
    return Float(top * (1 - ty) + bottom * ty)
  }

  private static func gaussian(_ value: Double, width: Double) -> Double {
    exp(-pow(value / width, 2.0))
  }

  private static func spiralBand(radius: Double, angle: Double, turn: Double, offset: Double, width: Double) -> Double {
    exp(-pow(sin(angle + radius * turn + offset), 2.0) / width)
  }

  private static func smoothstep(edge0: Double, edge1: Double, value: Double) -> Double {
    let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
  }

  private static func debugWriteHeightmap(_ values: [Float], dimension: Int, name: String) {
    let processInfo = ProcessInfo.processInfo
    guard (processInfo.environment["EXTREMEWEATHER_WRITE_HEIGHTMAP_DEBUG"] == "1"
           || processInfo.arguments.contains("--write-heightmap-debug")),
          values.count == dimension * dimension else {
      return
    }
    var bytes = values.map { UInt8(min(max(Double($0), 0), 1) * 255.0) }
    bytes.withUnsafeMutableBytes { buffer in
      guard let base = buffer.baseAddress,
            let context = CGContext(
              data: base,
              width: dimension,
              height: dimension,
              bitsPerComponent: 8,
              bytesPerRow: dimension,
              space: CGColorSpaceCreateDeviceGray(),
              bitmapInfo: CGImageAlphaInfo.none.rawValue
            ),
            let image = context.makeImage() else {
        return
      }
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ExtremeWeatherHeightmaps", isDirectory: true)
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let url = directory.appendingPathComponent("\(name).png")
      guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        return
      }
      CGImageDestinationAddImage(destination, image, nil)
      CGImageDestinationFinalize(destination)
    }
  }
}

private struct CloudTopReliefHimawariTargetTime: Decodable {
  var basetime: String
  var validtime: String
}

private enum TropicalTidbitsProduct {
  case trueColor
  case longwaveInfrared

  var queryValue: String {
    switch self {
    case .trueColor:
      return "truecolor"
    case .longwaveInfrared:
      return "ir"
    }
  }
}

private enum CloudTopReliefSatelliteError: LocalizedError {
  case badStatus(Int)
  case unsupportedImage
  case pixelReadFailed
  case noTargetTime
  case noSatelliteImage
  case badURL
  case projectionFailed
  case timedOut

  var errorDescription: String? {
    switch self {
    case .badStatus(let status):
      return "衛星画像の取得に失敗しました。HTTP \(status)"
    case .unsupportedImage:
      return "衛星画像の形式を読み取れませんでした。"
    case .pixelReadFailed:
      return "衛星画像のピクセルを読み取れませんでした。"
    case .noTargetTime:
      return "利用可能なひまわり赤外画像時刻がありません。"
    case .noSatelliteImage:
      return "利用可能なTropical Tidbits衛星画像URLがありません。"
    case .badURL:
      return "ひまわり赤外画像URLを作成できませんでした。"
    case .projectionFailed:
      return "台風中心をひまわり画像上へ投影できませんでした。"
    case .timedOut:
      return "衛星画像の取得がタイムアウトしました。"
    }
  }
}

private struct CloudTopReliefSceneView: UIViewRepresentable {
  var adt: ADTAnalysis
  var satelliteSample: CloudTopReliefSatelliteSample?
  var cameraMode: CloudTopReliefCameraMode

  func makeUIView(context: Context) -> SCNView {
    let view = SCNView()
    view.backgroundColor = UIColor(white: 0.22, alpha: 1)
    view.antialiasingMode = .multisampling4X
    view.allowsCameraControl = true
    view.autoenablesDefaultLighting = false
    view.preferredFramesPerSecond = 30
    view.scene = CloudTopReliefSceneBuilder.scene(for: adt, satelliteSample: satelliteSample, cameraMode: cameraMode)
    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_RELIEF_RENDER_VARIANTS"] == "1" {
      CloudTopReliefSceneBuilder.captureRenderVariantsIfNeeded(
        for: adt,
        satelliteSample: satelliteSample,
        cameraMode: cameraMode
      )
    }
    return view
  }

  func updateUIView(_ uiView: SCNView, context: Context) {
    uiView.scene = CloudTopReliefSceneBuilder.scene(for: adt, satelliteSample: satelliteSample, cameraMode: cameraMode)
  }
}

private enum CloudTopReliefCameraMode: Equatable {
  case card
  case reference
  case gallery
  case wideGallery
  case landscapeReference
  case landscapeClose
}

private enum CloudTopReliefSceneBuilder {
  fileprivate struct RenderParameters {
    let zScale: Float
    let meshSubdivisionEnabled: Bool
    let normalSmoothingEnabled: Bool

    func with(
      zScale: Float? = nil,
      meshSubdivisionEnabled: Bool? = nil,
      normalSmoothingEnabled: Bool? = nil
    ) -> Self {
      Self(
        zScale: zScale ?? self.zScale,
        meshSubdivisionEnabled: meshSubdivisionEnabled ?? self.meshSubdivisionEnabled,
        normalSmoothingEnabled: normalSmoothingEnabled ?? self.normalSmoothingEnabled
      )
    }

    static let production = Self(
      zScale: 1.10,
      meshSubdivisionEnabled: true,
      normalSmoothingEnabled: true
    )

    static var active: Self {
      Self(
        zScale: Float(environmentDouble("EXTREMEWEATHER_RELIEF_Z_SCALE", defaultValue: Double(production.zScale))),
        meshSubdivisionEnabled: environmentBool("EXTREMEWEATHER_RELIEF_MESH_SUBDIVISION", defaultValue: production.meshSubdivisionEnabled),
        normalSmoothingEnabled: environmentBool("EXTREMEWEATHER_RELIEF_NORMAL_SMOOTHING", defaultValue: production.normalSmoothingEnabled)
      )
    }
  }

  private static let eyeCenterU = 0.0
  private static let eyeCenterV = 0.0
  private static let cloudHorizontalScale = 3.82
  private static let cloudVerticalScale = 1.12
  private static var renderedVariantTokens: Set<String> = []
  private static let renderVariantQueue = DispatchQueue(label: "com.extremeweather.relief.render-variant")
  private static var typhoon3DGeometryCache: [String: SCNGeometry] = [:]
  private static let typhoon3DGeometryCacheQueue = DispatchQueue(label: "com.extremeweather.relief.typhoon3d-geometry-cache")

  private static func eyeCenter(for satelliteSample: CloudTopReliefSatelliteSample?) -> (u: Double, v: Double) {
    guard let satelliteSample else {
      return (eyeCenterU, eyeCenterV)
    }
    return (satelliteSample.eyeCenterU, satelliteSample.eyeCenterV)
  }

  private static func sceneSpiralBand(radius: Double, angle: Double, turn: Double, offset: Double, width: Double) -> Double {
    let phase = angle + radius * turn + offset
    let folded = abs(atan2(sin(phase), cos(phase)))
    return exp(-pow(folded / max(width, 0.001), 2.0))
  }

  static func scene(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?,
    cameraMode: CloudTopReliefCameraMode
  ) -> SCNScene {
    scene(
      for: adt,
      satelliteSample: satelliteSample,
      cameraMode: cameraMode,
      renderParameters: .active
    )
  }

  static func scene(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?,
    cameraMode: CloudTopReliefCameraMode,
    renderParameters: RenderParameters
  ) -> SCNScene {
    let scene = SCNScene()
    scene.background.contents = UIColor(white: 0.22, alpha: 1)
    scene.rootNode.addChildNode(baseNode())
    scene.rootNode.addChildNode(
      cloudNode(
        for: adt,
        satelliteSample: satelliteSample,
        renderParameters: renderParameters,
        wireframe: false,
        opacity: 1,
        matte: cameraMode != .card
      )
    )
    if satelliteSample != nil,
       !environmentBool("EXTREMEWEATHER_RELIEF_LEGACY", defaultValue: false) {
      scene.rootNode.addChildNode(
        typhoon3DOuterBandFiberNode(for: adt, satelliteSample: satelliteSample)
      )
      scene.rootNode.addChildNode(
        typhoon3DEyewallAccentNode(for: adt, satelliteSample: satelliteSample)
      )
      scene.rootNode.addChildNode(
        typhoon3DEyeCoreNode(for: adt, satelliteSample: satelliteSample)
      )
    }
    if satelliteSample != nil,
       environmentBool("EXTREMEWEATHER_RELIEF_LEGACY", defaultValue: false) {
      scene.rootNode.addChildNode(
        cloudSurfaceRidgeNode(for: adt, satelliteSample: satelliteSample, style: .shadow)
      )
      scene.rootNode.addChildNode(
        cloudSurfaceRidgeNode(for: adt, satelliteSample: satelliteSample, style: .highlight)
      )
      scene.rootNode.addChildNode(
        cloudSurfaceGrainNode(for: adt, satelliteSample: satelliteSample, style: .highlight)
      )
      scene.rootNode.addChildNode(
        eyeShadowNode(for: adt, satelliteSample: satelliteSample)
      )
      scene.rootNode.addChildNode(
        eyeWallInnerShadowNode(for: adt, satelliteSample: satelliteSample)
      )
      scene.rootNode.addChildNode(
        eyeWallRimNode(for: adt, satelliteSample: satelliteSample)
      )
      scene.rootNode.addChildNode(
        eyeCoreNode(for: adt, satelliteSample: satelliteSample)
      )
    }
    if cameraMode != .card, satelliteSample == nil {
      scene.rootNode.addChildNode(
        eyeShadowNode(for: adt, satelliteSample: satelliteSample)
      )
      scene.rootNode.addChildNode(
        spiralStreakNode(for: adt, satelliteSample: satelliteSample, style: .shadow)
      )
      scene.rootNode.addChildNode(
        spiralStreakNode(for: adt, satelliteSample: satelliteSample, style: .highlight)
      )
      scene.rootNode.addChildNode(
        outflowFeatherNode(for: adt, satelliteSample: satelliteSample)
      )
      scene.rootNode.addChildNode(
        cloudSurfaceRidgeNode(for: adt, satelliteSample: satelliteSample, style: .shadow)
      )
      scene.rootNode.addChildNode(
        cloudSurfaceRidgeNode(for: adt, satelliteSample: satelliteSample, style: .highlight)
      )
      scene.rootNode.addChildNode(
        cloudSurfaceGrainNode(for: adt, satelliteSample: satelliteSample, style: .highlight)
      )
      scene.rootNode.addChildNode(
        cloudSurfaceGrainNode(for: adt, satelliteSample: satelliteSample, style: .shadow)
      )
    }
    if cameraMode == .card {
      scene.rootNode.addChildNode(
        cloudNode(
          for: adt,
          satelliteSample: satelliteSample,
          renderParameters: renderParameters,
          wireframe: true,
          opacity: satelliteSample == nil ? 0.16 : 0.06,
          matte: false
        )
      )
    }
    scene.rootNode.addChildNode(cameraNode(mode: cameraMode))
    scene.rootNode.addChildNode(cameraFillLightNode(mode: cameraMode))
    scene.rootNode.addChildNode(keyLightNode())
    scene.rootNode.addChildNode(fillLightNode())
    scene.rootNode.addChildNode(ambientLightNode())
    return scene
  }

  static func captureRenderVariantsIfNeeded(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?,
    cameraMode: CloudTopReliefCameraMode
  ) {
    let activeParameters = RenderParameters.active
    let baseSuffix = sanitize(
      "\(adt.stormCode ?? adt.stormName)_\(satelliteSample == nil ? "noSat" : "sat")_\(cameraMode)_\(Int(activeParameters.zScale * 100))"
    )
    let token = "render_\(baseSuffix)_mesh_\(activeParameters.meshSubdivisionEnabled ? 1 : 0)_norm_\(activeParameters.normalSmoothingEnabled ? 1 : 0)"
    var shouldCapture = false
    renderVariantQueue.sync {
      if !renderedVariantTokens.contains(token) {
        renderedVariantTokens.insert(token)
        shouldCapture = true
      }
    }
    guard shouldCapture else {
      return
    }

    let variants: [(String, RenderParameters)] = [
      ("baseline", activeParameters),
      ("plus_mesh_subdivision", activeParameters.with(meshSubdivisionEnabled: true)),
      ("minus_mesh_subdivision", activeParameters.with(meshSubdivisionEnabled: false)),
      ("plus_normal_smoothing", activeParameters.with(normalSmoothingEnabled: true)),
      ("minus_normal_smoothing", activeParameters.with(normalSmoothingEnabled: false))
    ]

    let captureFrame = CGRect(origin: .zero, size: CGSize(width: 800, height: 800))
    var emitted = Set<String>()
    for (suffix, renderParameters) in variants {
      let variantKey = "\(suffix)_\(renderParameters.meshSubdivisionEnabled ? 1 : 0)_\(renderParameters.normalSmoothingEnabled ? 1 : 0)"
      guard !emitted.contains(variantKey) else { continue }
      emitted.insert(variantKey)

      let scene = scene(
        for: adt,
        satelliteSample: satelliteSample,
        cameraMode: cameraMode,
        renderParameters: renderParameters
      )
      let view = SCNView(frame: captureFrame)
      view.backgroundColor = UIColor(white: 0.22, alpha: 1)
      view.allowsCameraControl = false
      view.autoenablesDefaultLighting = false
      view.preferredFramesPerSecond = 30
      view.scene = scene
      let image = view.snapshot()
      if !image.size.equalTo(.zero) {
        debugWriteRenderImage(image, debugBase: baseSuffix, suffix: suffix)
      }
    }
  }

  private static func baseNode() -> SCNNode {
    let box = SCNBox(width: 7.70, height: 0.26, length: 7.70, chamferRadius: 0)
    let material = SCNMaterial()
    material.diffuse.contents = UIColor(red: 0.02, green: 0.31, blue: 0.69, alpha: 1)
    material.emission.contents = UIColor(red: 0.0, green: 0.045, blue: 0.12, alpha: 1)
    material.specular.contents = UIColor(red: 0.14, green: 0.46, blue: 0.82, alpha: 1)
    box.materials = [material]
    let node = SCNNode(geometry: box)
    node.position = SCNVector3(0, -0.17, 0)
    return node
  }

  private static func cloudNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?,
    renderParameters: RenderParameters,
    wireframe: Bool,
    opacity: CGFloat,
    matte: Bool
  ) -> SCNNode {
    let geometry = cloudGeometry(
      for: adt,
      satelliteSample: satelliteSample,
      renderParameters: renderParameters
    )
    let material = SCNMaterial()
    material.isDoubleSided = true
    let usesSatelliteTexture = satelliteSample != nil
    if wireframe {
      material.diffuse.contents = UIColor(white: 0.96, alpha: usesSatelliteTexture ? 0.10 : 0.22)
    } else {
      material.diffuse.contents = UIColor(red: 0.985, green: 0.988, blue: 0.982, alpha: 1)
    }
    material.ambient.contents = wireframe
      ? UIColor(white: 0.2, alpha: 1)
      : UIColor(white: usesSatelliteTexture ? 0.80 : (matte ? 0.58 : 0.70), alpha: 1)
    material.emission.contents = wireframe
      ? UIColor.clear
      : UIColor(white: usesSatelliteTexture ? 0.12 : (matte ? 0.045 : 0.105), alpha: 1)
    material.specular.contents = UIColor(white: wireframe ? 0.0 : (usesSatelliteTexture ? 0.13 : (matte ? 0.030 : 0.075)), alpha: 1)
    material.shininess = wireframe ? 0.0 : (usesSatelliteTexture ? 0.055 : (matte ? 0.020 : 0.035))
    material.lightingModel = usesSatelliteTexture ? .blinn : (matte ? .lambert : .blinn)
    if !wireframe {
      material.blendMode = .alpha
      material.transparencyMode = .aOne
      material.writesToDepthBuffer = true
      material.readsFromDepthBuffer = true
    }
    if wireframe {
      material.fillMode = .lines
      material.writesToDepthBuffer = false
      material.readsFromDepthBuffer = true
    }
    geometry.materials = [material]
    let node = SCNNode(geometry: geometry)
    node.opacity = opacity
    return node
  }

  private static func cloudGeometry(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?,
    renderParameters: RenderParameters
  ) -> SCNGeometry {
    if let satelliteSample,
       !environmentBool("EXTREMEWEATHER_RELIEF_LEGACY", defaultValue: false) {
      return typhoon3DAnalysisGeometry(
        for: adt,
        satelliteSample: satelliteSample,
        renderParameters: renderParameters
      )
    }

    let gridCount = renderParameters.meshSubdivisionEnabled ? 448 : 384
    let maxIndex = gridCount - 1
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    var vertices: [SCNVector3] = []
    var colorComponents: [Float] = []
    vertices.reserveCapacity(gridCount * gridCount)
    colorComponents.reserveCapacity(gridCount * gridCount * 4)

    for j in 0..<gridCount {
      for i in 0..<gridCount {
        let u = Float(Double(i) / Double(maxIndex) * 2.0 - 1.0)
        let v = Float(Double(j) / Double(maxIndex) * 2.0 - 1.0)
        let heightValue = relief.heightAt(Double(u), Double(v))
        let height = Float(heightValue)
        let tone = Float(relief.surfaceToneAt(Double(u), Double(v), height: heightValue))
        let alpha = Float(relief.surfaceOpacityAt(Double(u), Double(v), height: heightValue))
        let satelliteSignal = Float(satelliteSample?.heightAt(Double(u), Double(v)) ?? 0)
        let cloudAlphaBoost = min(
          max(
            max(
              (height - 0.045) / 0.18,
              (satelliteSignal - 0.10) / 0.28
            ),
            0
          ),
          1
        )
        let visualTone = satelliteSample == nil
          ? tone
          : min(max(tone, 0.80 + cloudAlphaBoost * 0.18) * 1.06 + 0.045, 1.0)
        let visualAlpha = satelliteSample == nil
          ? alpha
          : min(alpha * 1.12 + cloudAlphaBoost * 0.13 + min(height * 0.14, 0.06), 1.0)
        vertices.append(
          SCNVector3(
            u * Float(cloudHorizontalScale),
            height * Float(renderParameters.zScale),
            v * Float(cloudHorizontalScale)
          )
        )
        colorComponents.append(contentsOf: [visualTone, min(visualTone * 1.025, 1.0), min(visualTone * 1.01, 1.0), visualAlpha])
      }
    }

    var indices: [Int32] = []
    for j in 0..<maxIndex {
      for i in 0..<maxIndex {
        let a = j * gridCount + i
        let b = j * gridCount + i + 1
        let c = (j + 1) * gridCount + i + 1
        let d = (j + 1) * gridCount + i
        indices.append(contentsOf: [Int32(a), Int32(b), Int32(c), Int32(a), Int32(c), Int32(d)])
      }
    }

    let vertexSource = SCNGeometrySource(vertices: vertices)
    let slopeScale = Float(satelliteSample == nil ? 1.0 : 1.42) * (renderParameters.normalSmoothingEnabled ? 1.0 : 1.28)
    let normalSource = SCNGeometrySource(
      normals: normals(
        for: vertices,
        gridCount: gridCount,
        slopeScale: slopeScale
      )
    )
    let colorData = colorComponents.withUnsafeBufferPointer { Data(buffer: $0) }
    let colorSource = SCNGeometrySource(
      data: colorData,
      semantic: .color,
      vectorCount: vertices.count,
      usesFloatComponents: true,
      componentsPerVector: 4,
      bytesPerComponent: MemoryLayout<Float>.size,
      dataOffset: 0,
      dataStride: MemoryLayout<Float>.size * 4
    )
    let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
    return SCNGeometry(sources: [vertexSource, normalSource, colorSource], elements: [element])
  }

  private static func typhoon3DAnalysisGeometry(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample,
    renderParameters: RenderParameters
  ) -> SCNGeometry {
    let gridCount = renderParameters.meshSubdivisionEnabled ? 384 : 280
    let cacheKey = typhoon3DGeometryCacheKey(
      adt: adt,
      satelliteSample: satelliteSample,
      renderParameters: renderParameters,
      gridCount: gridCount
    )
    if let cachedGeometry = typhoon3DGeometryCacheQueue.sync(execute: { typhoon3DGeometryCache[cacheKey] }),
       let copiedGeometry = cachedGeometry.copy() as? SCNGeometry {
      return copiedGeometry
    }

    let startTime = CFAbsoluteTimeGetCurrent()
    let maxIndex = gridCount - 1
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let surface = CloudTopReliefTyphoon3DAnalysisGenerator.generate(
      gridCount: gridCount,
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    var vertices = Array(repeating: SCNVector3Zero, count: gridCount * gridCount)
    var colorComponents = Array(repeating: Float(0), count: gridCount * gridCount * 4)

    DispatchQueue.concurrentPerform(iterations: gridCount) { j in
      for i in 0..<gridCount {
        let vertexIndex = j * gridCount + i
        let colorIndex = vertexIndex * 4
        let u = Double(i) / Double(maxIndex) * 2.0 - 1.0
        let v = Double(j) / Double(maxIndex) * 2.0 - 1.0
        let heightValue = Double(surface.heights[vertexIndex])
        let visualTone = Double(surface.tones[vertexIndex])
        let visualOpacity = Double(surface.opacities[vertexIndex])
        vertices[vertexIndex] = SCNVector3(
          Float(u) * Float(cloudHorizontalScale),
          Float(heightValue) * renderParameters.zScale,
          Float(v) * Float(cloudHorizontalScale)
        )
        colorComponents[colorIndex] = Float(visualTone)
        colorComponents[colorIndex + 1] = Float(min(visualTone * 1.018, 1.0))
        colorComponents[colorIndex + 2] = Float(min(visualTone * 1.010, 1.0))
        colorComponents[colorIndex + 3] = Float(visualOpacity)
      }
    }

    var indices: [Int32] = []
    indices.reserveCapacity((gridCount - 1) * (gridCount - 1) * 6)
    for j in 0..<maxIndex {
      for i in 0..<maxIndex {
        let a = j * gridCount + i
        let b = j * gridCount + i + 1
        let c = (j + 1) * gridCount + i + 1
        let d = (j + 1) * gridCount + i
        indices.append(contentsOf: [Int32(a), Int32(b), Int32(c), Int32(a), Int32(c), Int32(d)])
      }
    }

    let vertexSource = SCNGeometrySource(vertices: vertices)
    let normalSource = SCNGeometrySource(
      normals: normals(
        for: vertices,
        gridCount: gridCount,
        slopeScale: renderParameters.normalSmoothingEnabled ? 1.10 : 1.34
      )
    )
    let colorData = colorComponents.withUnsafeBufferPointer { Data(buffer: $0) }
    let colorSource = SCNGeometrySource(
      data: colorData,
      semantic: .color,
      vectorCount: vertices.count,
      usesFloatComponents: true,
      componentsPerVector: 4,
      bytesPerComponent: MemoryLayout<Float>.size,
      dataOffset: 0,
      dataStride: MemoryLayout<Float>.size * 4
    )
    let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
    let geometry = SCNGeometry(sources: [vertexSource, normalSource, colorSource], elements: [element])
    typhoon3DGeometryCacheQueue.sync {
      if typhoon3DGeometryCache.count > 5 {
        typhoon3DGeometryCache.removeAll(keepingCapacity: true)
      }
      typhoon3DGeometryCache[cacheKey] = geometry
    }
    #if DEBUG
    let elapsed = CFAbsoluteTimeGetCurrent() - startTime
    print("[ExtremeWeather][Relief] typhoon3D geometry generated: grid=\(gridCount), elapsed=\(String(format: "%.3f", elapsed))s")
    #endif
    return geometry
  }

  private static func typhoon3DGeometryCacheKey(
    adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample,
    renderParameters: RenderParameters,
    gridCount: Int
  ) -> String {
    let count = satelliteSample.heights.count
    let first = count > 0 ? satelliteSample.heights[0] : 0
    let middle = count > 0 ? satelliteSample.heights[count / 2] : 0
    let last = count > 0 ? satelliteSample.heights[count - 1] : 0
    let cloudTemperature = adt.cloudTemperatureC ?? -999
    let centerTemperature = adt.centerTemperatureC ?? -999
    return [
      satelliteSample.sourceDescription,
      "\(satelliteSample.dimension)",
      String(format: "%.4f", satelliteSample.eyeCenterU),
      String(format: "%.4f", satelliteSample.eyeCenterV),
      String(format: "%.4f", first),
      String(format: "%.4f", middle),
      String(format: "%.4f", last),
      String(format: "%.2f", cloudTemperature),
      String(format: "%.2f", centerTemperature),
      String(format: "%.3f", renderParameters.zScale),
      "\(renderParameters.meshSubdivisionEnabled ? 1 : 0)",
      "\(renderParameters.normalSmoothingEnabled ? 1 : 0)",
      "\(gridCount)"
    ].joined(separator: "|")
  }

  private enum CloudSurfaceGrainStyle {
    case highlight
    case shadow
  }

  private static func eyeShadowNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?
  ) -> SCNNode {
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let center = eyeCenter(for: satelliteSample)
    let centerU = center.u
    let centerV = center.v
    let radialSteps = 8
    let angularSteps = 72
    let usesSatelliteTexture = satelliteSample != nil
    let eyeRadius = usesSatelliteTexture ? (0.084 + 0.006 * eyeWarmth) : (0.138 + 0.010 * eyeWarmth)
    let lift = usesSatelliteTexture ? 0.044 : 0.054
    var vertices: [SCNVector3] = []
    vertices.reserveCapacity((radialSteps + 1) * angularSteps)

    for radialIndex in 0...radialSteps {
      let radius = Double(radialIndex) / Double(radialSteps) * eyeRadius
      for angleIndex in 0..<angularSteps {
        let angle = Double(angleIndex) / Double(angularSteps) * .pi * 2.0
        let u = centerU + cos(angle) * radius
        let v = centerV + sin(angle) * radius * 0.82
        let height = relief.heightAt(u, v)
        vertices.append(SCNVector3(Float(u * cloudHorizontalScale), Float(height * cloudVerticalScale + lift), Float(v * cloudHorizontalScale)))
      }
    }

    var indices: [Int32] = []
    for radialIndex in 0..<radialSteps {
      for angleIndex in 0..<angularSteps {
        let nextAngle = (angleIndex + 1) % angularSteps
        let a = radialIndex * angularSteps + angleIndex
        let b = radialIndex * angularSteps + nextAngle
        let c = (radialIndex + 1) * angularSteps + nextAngle
        let d = (radialIndex + 1) * angularSteps + angleIndex
        indices.append(contentsOf: [Int32(a), Int32(b), Int32(c), Int32(a), Int32(c), Int32(d)])
      }
    }

    let geometry = SCNGeometry(
      sources: [SCNGeometrySource(vertices: vertices)],
      elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
    )
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = usesSatelliteTexture
      ? UIColor(white: 0.030, alpha: 0.24)
      : UIColor(white: 0.035, alpha: 0.34)
    material.emission.contents = UIColor.clear
    material.isDoubleSided = true
    material.readsFromDepthBuffer = !usesSatelliteTexture
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    let node = SCNNode(geometry: geometry)
    node.renderingOrder = usesSatelliteTexture ? 70 : 0
    return node
  }

  private static func eyeWallInnerShadowNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?
  ) -> SCNNode {
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let center = eyeCenter(for: satelliteSample)
    let innerRadius = 0.056 + 0.003 * eyeWarmth
    let outerRadius = 0.104 + 0.006 * eyeWarmth
    let angularSteps = 96
    var vertices: [SCNVector3] = []
    vertices.reserveCapacity(angularSteps * 2)

    for angleIndex in 0..<angularSteps {
      let angle = Double(angleIndex) / Double(angularSteps) * .pi * 2.0
      for radius in [innerRadius, outerRadius] {
        let u = center.u + cos(angle) * radius
        let v = center.v + sin(angle) * radius * 0.82
        let height = relief.heightAt(u, v)
        vertices.append(SCNVector3(Float(u * cloudHorizontalScale), Float(height * cloudVerticalScale + 0.078), Float(v * cloudHorizontalScale)))
      }
    }

    var indices: [Int32] = []
    for angleIndex in 0..<angularSteps {
      let nextAngle = (angleIndex + 1) % angularSteps
      let a = angleIndex * 2
      let b = angleIndex * 2 + 1
      let c = nextAngle * 2 + 1
      let d = nextAngle * 2
      indices.append(contentsOf: [Int32(a), Int32(b), Int32(c), Int32(a), Int32(c), Int32(d)])
    }

    let geometry = SCNGeometry(
      sources: [SCNGeometrySource(vertices: vertices)],
      elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
    )
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = UIColor(white: 0.020, alpha: 0.24)
    material.emission.contents = UIColor.clear
    material.isDoubleSided = true
    material.blendMode = .alpha
    material.transparencyMode = .aOne
    material.readsFromDepthBuffer = false
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    let node = SCNNode(geometry: geometry)
    node.renderingOrder = 72
    return node
  }

  private static func eyeWallRimNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?
  ) -> SCNNode {
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let usesSatelliteTexture = satelliteSample != nil
    let innerRadius = usesSatelliteTexture ? (0.118 + 0.004 * eyeWarmth) : (0.105 + 0.008 * eyeWarmth)
    let outerRadius = usesSatelliteTexture ? (0.190 + 0.010 * eyeWarmth) : (0.260 + 0.016 * eyeWarmth)
    let lift = usesSatelliteTexture ? 0.116 : 0.120
    let angularSteps = 96
    var vertices: [SCNVector3] = []
    vertices.reserveCapacity(angularSteps * 2)

    for angleIndex in 0..<angularSteps {
      let angle = Double(angleIndex) / Double(angularSteps) * .pi * 2.0
      for radius in [innerRadius, outerRadius] {
        let center = eyeCenter(for: satelliteSample)
        let u = center.u + cos(angle) * radius
        let v = center.v + sin(angle) * radius * 0.82
        let height = relief.heightAt(u, v)
        vertices.append(SCNVector3(Float(u * cloudHorizontalScale), Float(height * cloudVerticalScale + lift), Float(v * cloudHorizontalScale)))
      }
    }

    var indices: [Int32] = []
    for angleIndex in 0..<angularSteps {
      let nextAngle = (angleIndex + 1) % angularSteps
      let a = angleIndex * 2
      let b = angleIndex * 2 + 1
      let c = nextAngle * 2 + 1
      let d = nextAngle * 2
      indices.append(contentsOf: [Int32(a), Int32(b), Int32(c), Int32(a), Int32(c), Int32(d)])
    }

    let geometry = SCNGeometry(
      sources: [SCNGeometrySource(vertices: vertices)],
      elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
    )
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = usesSatelliteTexture
      ? UIColor(white: 0.985, alpha: 0.38)
      : UIColor(white: 0.96, alpha: 0.24)
    material.emission.contents = usesSatelliteTexture
      ? UIColor(white: 0.92, alpha: 0.10)
      : UIColor(white: 0.86, alpha: 0.08)
    material.isDoubleSided = true
    material.blendMode = .alpha
    material.transparencyMode = .aOne
    material.readsFromDepthBuffer = !usesSatelliteTexture
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    let node = SCNNode(geometry: geometry)
    node.renderingOrder = usesSatelliteTexture ? 74 : 0
    return node
  }

  private static func eyeCoreNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?
  ) -> SCNNode {
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let usesSatelliteTexture = satelliteSample != nil
    let center = eyeCenter(for: satelliteSample)
    let height = relief.heightAt(center.u, center.v)
    let geometry: SCNGeometry
    if usesSatelliteTexture {
      let core = SCNSphere(radius: 0.060 + 0.004 * eyeWarmth)
      geometry = core
    } else {
      geometry = SCNCylinder(radius: 0.072 + 0.006 * eyeWarmth, height: 0.010)
    }
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = usesSatelliteTexture
      ? UIColor(white: 0.002, alpha: 0.94)
      : UIColor(white: 0.006, alpha: 0.82)
    material.emission.contents = UIColor.clear
    material.isDoubleSided = true
    material.blendMode = .alpha
    material.transparencyMode = .aOne
    material.readsFromDepthBuffer = false
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    let node = SCNNode(geometry: geometry)
    node.renderingOrder = 80
    if usesSatelliteTexture {
      node.scale = SCNVector3(1.0, 0.18, 0.74)
    }
    node.position = SCNVector3(
      Float(center.u * cloudHorizontalScale),
      Float(height * cloudVerticalScale + (usesSatelliteTexture ? 0.112 : 0.115)),
      Float(center.v * cloudHorizontalScale)
    )
    return node
  }

  private static func typhoon3DEyewallAccentNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?
  ) -> SCNNode {
    guard let satelliteSample else {
      return SCNNode()
    }
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefTyphoon3DAnalysisField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let center = eyeCenter(for: satelliteSample)
    let innerRadius = 0.068 + 0.003 * eyeWarmth
    let outerRadius = 0.106 + 0.004 * eyeWarmth
    let angularSteps = 112
    var vertices: [SCNVector3] = []
    vertices.reserveCapacity(angularSteps * 2)

    for angleIndex in 0..<angularSteps {
      let angle = Double(angleIndex) / Double(angularSteps) * .pi * 2.0
      for radius in [innerRadius, outerRadius] {
        let u = center.u + cos(angle) * radius
        let v = center.v + sin(angle) * radius * 0.82
        let height = relief.heightAt(u, v)
        vertices.append(
          SCNVector3(
            Float(u * cloudHorizontalScale),
            Float(height * cloudVerticalScale + 0.026),
            Float(v * cloudHorizontalScale)
          )
        )
      }
    }

    var indices: [Int32] = []
    indices.reserveCapacity(angularSteps * 6)
    for angleIndex in 0..<angularSteps {
      let nextAngle = (angleIndex + 1) % angularSteps
      let a = angleIndex * 2
      let b = angleIndex * 2 + 1
      let c = nextAngle * 2 + 1
      let d = nextAngle * 2
      indices.append(contentsOf: [Int32(a), Int32(b), Int32(c), Int32(a), Int32(c), Int32(d)])
    }

    let geometry = SCNGeometry(
      sources: [SCNGeometrySource(vertices: vertices)],
      elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
    )
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = UIColor(white: 0.98, alpha: 0.20)
    material.emission.contents = UIColor(white: 0.88, alpha: 0.045)
    material.isDoubleSided = true
    material.blendMode = .alpha
    material.transparencyMode = .aOne
    material.readsFromDepthBuffer = false
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    let node = SCNNode(geometry: geometry)
    node.renderingOrder = 62
    return node
  }

  private static func typhoon3DOuterBandFiberNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?
  ) -> SCNNode {
    guard let satelliteSample else {
      return SCNNode()
    }
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefTyphoon3DAnalysisField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let center = eyeCenter(for: satelliteSample)
    let bands: [(phase: Double, start: Double, end: Double, width: Double, alpha: CGFloat)] = [
      (-2.10, 0.20, 1.06, 0.025, 0.18),
      (-0.54, 0.28, 1.12, 0.022, 0.14),
      (1.22, 0.36, 1.04, 0.020, 0.12),
      (2.75, 0.48, 1.18, 0.018, 0.10)
    ]
    let segmentCount = 96
    var vertices: [SCNVector3] = []
    var indices: [Int32] = []
    vertices.reserveCapacity(bands.count * segmentCount * 2)
    indices.reserveCapacity(bands.count * (segmentCount - 1) * 6)

    for band in bands {
      let baseIndex = vertices.count
      for segment in 0..<segmentCount {
        let t = Double(segment) / Double(segmentCount - 1)
        let radius = band.start + (band.end - band.start) * t
        let angle = band.phase - radius * 5.6 + sin(radius * 7.0 + band.phase) * 0.08
        let taper = sin(t * .pi)
        let halfWidth = band.width * (0.42 + taper * 0.58)
        for side in [-1.0, 1.0] {
          let r = radius + halfWidth * side
          let u = center.u + cos(angle) * r
          let v = center.v + sin(angle) * r * 0.82
          let sample = satelliteSample.heightAt(u, v)
          let gate = max(0.25, min(1.0, sample * 1.8 + taper * 0.34))
          let height = relief.heightAt(u, v) + 0.030 * gate
          vertices.append(
            SCNVector3(
              Float(u * cloudHorizontalScale),
              Float(height * cloudVerticalScale + 0.026),
              Float(v * cloudHorizontalScale)
            )
          )
        }
      }
      for segment in 0..<(segmentCount - 1) {
        let a = baseIndex + segment * 2
        let b = baseIndex + segment * 2 + 1
        let c = baseIndex + (segment + 1) * 2 + 1
        let d = baseIndex + (segment + 1) * 2
        indices.append(contentsOf: [Int32(a), Int32(b), Int32(c), Int32(a), Int32(c), Int32(d)])
      }
    }

    let geometry = SCNGeometry(
      sources: [SCNGeometrySource(vertices: vertices)],
      elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
    )
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = UIColor(white: 0.985, alpha: 0.105)
    material.emission.contents = UIColor(white: 0.88, alpha: 0.025)
    material.isDoubleSided = true
    material.blendMode = .alpha
    material.transparencyMode = .aOne
    material.readsFromDepthBuffer = false
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    let node = SCNNode(geometry: geometry)
    node.renderingOrder = 58
    node.opacity = 0.72
    return node
  }

  private static func typhoon3DEyeCoreNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?
  ) -> SCNNode {
    guard let satelliteSample else {
      return SCNNode()
    }
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefTyphoon3DAnalysisField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let center = eyeCenter(for: satelliteSample)
    let height = relief.heightAt(center.u, center.v)
    let geometry = SCNCylinder(radius: 0.025 + 0.002 * eyeWarmth, height: 0.004)
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = UIColor(white: 0.008, alpha: 0.90)
    material.emission.contents = UIColor.clear
    material.isDoubleSided = true
    material.blendMode = .alpha
    material.transparencyMode = .aOne
    material.readsFromDepthBuffer = false
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    let node = SCNNode(geometry: geometry)
    node.renderingOrder = 70
    node.position = SCNVector3(
      Float(center.u * cloudHorizontalScale),
      Float(height * cloudVerticalScale + 0.082),
      Float(center.v * cloudHorizontalScale)
    )
    return node
  }

  private static func spiralStreakNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?,
    style: CloudSurfaceGrainStyle
  ) -> SCNNode {
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let center = eyeCenter(for: satelliteSample)
    let offsets = style == .highlight ? [0.15, 1.75, 3.55, 5.25] : [0.95, 2.55, 4.35]
    let segmentCount = 88
    var vertices: [SCNVector3] = []
    var indices: [Int32] = []
    vertices.reserveCapacity(offsets.count * segmentCount * 2)
    indices.reserveCapacity(offsets.count * segmentCount * 6)

    for offset in offsets {
      let startIndex = Int32(vertices.count)
      for segment in 0..<segmentCount {
        let t = Double(segment) / Double(segmentCount - 1)
        let radius = 0.23 + t * 0.78
        let angle = offset - radius * 7.95 + sin(t * .pi * 2.0 + offset) * 0.14
        let u = center.u + cos(angle) * radius
        let v = center.v + sin(angle) * radius * 0.82
        if sqrt(u * u + v * v) > 1.1 {
          vertices.append(SCNVector3(Float(u * cloudHorizontalScale), 0, Float(v * cloudHorizontalScale)))
          vertices.append(SCNVector3(Float(u * cloudHorizontalScale), 0, Float(v * cloudHorizontalScale)))
          continue
        }

        let tangentAngle = angle - .pi * 0.5
        let width = (style == .highlight ? 0.015 : 0.019) * (1.0 - t * 0.38)
        let normalX = cos(tangentAngle) * width
        let normalZ = sin(tangentAngle) * width * 0.82
        let height = relief.heightAt(u, v)
        let lift = style == .highlight ? 0.074 : 0.064
        let y = height * cloudVerticalScale + lift
        vertices.append(SCNVector3(Float((u + normalX) * cloudHorizontalScale), Float(y), Float((v + normalZ) * cloudHorizontalScale)))
        vertices.append(SCNVector3(Float((u - normalX) * cloudHorizontalScale), Float(y), Float((v - normalZ) * cloudHorizontalScale)))
      }

      for segment in 0..<(segmentCount - 1) {
        let a = startIndex + Int32(segment * 2)
        let b = a + 1
        let c = a + 3
        let d = a + 2
        indices.append(contentsOf: [a, b, c, a, c, d])
      }
    }

    let geometry = SCNGeometry(
      sources: [SCNGeometrySource(vertices: vertices)],
      elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
    )
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = style == .highlight
      ? UIColor(white: 0.92, alpha: 0.24)
      : UIColor(white: 0.30, alpha: 0.18)
    material.emission.contents = style == .highlight
      ? UIColor(white: 0.82, alpha: 0.13)
      : UIColor.clear
    material.isDoubleSided = true
    material.readsFromDepthBuffer = true
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    return SCNNode(geometry: geometry)
  }

  private static func cloudSurfaceGrainNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?,
    style: CloudSurfaceGrainStyle
  ) -> SCNNode {
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let center = eyeCenter(for: satelliteSample)
    let usesSatelliteTexture = satelliteSample != nil
    let sampleCount = 208
    let maxIndex = sampleCount - 1
    var vertices: [SCNVector3] = []
    var indices: [Int32] = []
    vertices.reserveCapacity(sampleCount * sampleCount / 2)
    indices.reserveCapacity(sampleCount * sampleCount / 2)

    for j in 0..<sampleCount {
      for i in 0..<sampleCount {
        let u = Double(i) / Double(maxIndex) * 2.0 - 1.0
        let v = Double(j) / Double(maxIndex) * 2.0 - 1.0
        let footprintRadius = sqrt(u * u + v * v)
        guard footprintRadius <= 1.08 else {
          continue
        }
        let localU = u - center.u
        let localV = (v - center.v) / 0.82
        let eyeRadius = sqrt(localU * localU + localV * localV)
        let eyeAngle = atan2(localV, localU)
        guard eyeRadius > 0.36 else {
          continue
        }

        let height = relief.heightAt(u, v)
        guard height > 0.055 else {
          continue
        }

        let cellNoise = deterministicNoise(i: i, j: j)
        let streakNoise = sin(u * 58.0 + v * 19.0) * 0.5 + 0.5
        let spiralNoise = sin(eyeAngle * 10.0 + eyeRadius * 30.0) * 0.5 + 0.5
        let satelliteTexture = satelliteSample?.heightAt(u, v) ?? 0.45
        let satelliteNeighbor = (
          (satelliteSample?.heightAt(u - 0.030, v) ?? satelliteTexture)
            + (satelliteSample?.heightAt(u + 0.030, v) ?? satelliteTexture)
            + (satelliteSample?.heightAt(u, v - 0.030) ?? satelliteTexture)
            + (satelliteSample?.heightAt(u, v + 0.030) ?? satelliteTexture)
        ) * 0.25
        let localRidge = min(max((satelliteTexture - satelliteNeighbor) * 3.6, 0), 1)
        let textureBias = min(max((satelliteTexture - 0.25) * 1.15, 0), 0.75)
        let rearWallBias = exp(-pow((u + 0.82) / 0.34, 2.0) - pow((v + 0.34) / 0.88, 2.0))
        let outerArcPhase = sin(eyeAngle + eyeRadius * 4.9 + 2.72)
        let outerArcBias = exp(-pow(outerArcPhase, 2.0) / 0.052)
          * exp(-pow((eyeRadius - 0.92) / 0.34, 2.0))
        let wallBias = min(max(rearWallBias + outerArcBias, 0), 1)
        let spiralFlowBias = max(
          sceneSpiralBand(radius: eyeRadius, angle: eyeAngle, turn: 7.4, offset: 0.45, width: 0.17),
          sceneSpiralBand(radius: eyeRadius, angle: eyeAngle, turn: 6.2, offset: 2.15, width: 0.22)
        )
        let flowBias = min(max(spiralFlowBias * 0.50 + localRidge * 0.38 + wallBias * 0.18, 0), 1)
        if usesSatelliteTexture, flowBias < 0.16, localRidge < 0.12 {
          continue
        }
        let roughness = usesSatelliteTexture
          ? cellNoise * 0.22
            + streakNoise * 0.05
            + spiralNoise * 0.18
            + textureBias * 0.18
            + localRidge * 0.32
            + wallBias * 0.16
          : cellNoise * 0.50
            + streakNoise * 0.10
            + spiralNoise * 0.14
            + textureBias * 0.24
            + wallBias * 0.20
        let eyePenalty = eyeRadius < 0.52 ? 0.16 : 0.0
        let peakPenalty = height > 0.72 ? (height - 0.72) * 0.38 : 0.0
        let threshold = (style == .highlight ? (usesSatelliteTexture ? 0.46 : 0.40) : 0.50)
          + eyePenalty
          + peakPenalty
          - wallBias * 0.14
          - flowBias * (usesSatelliteTexture ? 0.20 : 0.0)
        guard roughness > threshold else {
          continue
        }

        let lift = (style == .highlight ? 0.020 : 0.017) + wallBias * (style == .highlight ? 0.020 : 0.012)
        let centerX = u * cloudHorizontalScale
        let centerY = height * cloudVerticalScale + lift
        let centerZ = v * cloudHorizontalScale
        let angle = usesSatelliteTexture
          ? eyeAngle - .pi * 0.5 + (cellNoise - 0.5) * 0.42
          : cellNoise * .pi * 2.0
        let size = (style == .highlight ? (usesSatelliteTexture ? 0.016 : 0.020) : 0.017)
          * (0.60 + roughness * 0.28 + wallBias * 0.34 + flowBias * (usesSatelliteTexture ? 0.20 : 0.0))
        let dx = cos(angle) * size
        let dz = sin(angle) * size
        let px = cos(angle + .pi * 0.5) * size * 0.78
        let pz = sin(angle + .pi * 0.5) * size * 0.78
        let baseIndex = Int32(vertices.count)
        vertices.append(SCNVector3(Float(centerX + dx), Float(centerY), Float(centerZ + dz)))
        vertices.append(SCNVector3(Float(centerX - dx * 0.76 + px), Float(centerY + size * 0.12), Float(centerZ - dz * 0.76 + pz)))
        vertices.append(SCNVector3(Float(centerX - dx * 0.76 - px), Float(centerY - size * 0.06), Float(centerZ - dz * 0.76 - pz)))
        indices.append(contentsOf: [baseIndex, baseIndex + 1, baseIndex + 2])
      }
    }

    guard !vertices.isEmpty else {
      return SCNNode()
    }

    let vertexSource = SCNGeometrySource(vertices: vertices)
    let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
    let geometry = SCNGeometry(sources: [vertexSource], elements: [element])
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = style == .highlight
      ? UIColor(white: 0.96, alpha: usesSatelliteTexture ? 0.26 : 0.38)
      : UIColor(white: 0.24, alpha: 0.20)
    material.emission.contents = style == .highlight
      ? UIColor(white: 0.88, alpha: usesSatelliteTexture ? 0.09 : 0.16)
      : UIColor.clear
    material.isDoubleSided = true
    material.readsFromDepthBuffer = true
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    return SCNNode(geometry: geometry)
  }

  private static func cloudSurfaceRidgeNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?,
    style: CloudSurfaceGrainStyle
  ) -> SCNNode {
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let center = eyeCenter(for: satelliteSample)
    let strandCount = style == .highlight ? 180 : 140
    let segmentCount = 18
    var vertices: [SCNVector3] = []
    var indices: [Int32] = []
    vertices.reserveCapacity(strandCount * segmentCount * 2)
    indices.reserveCapacity(strandCount * segmentCount * 6)

    for strand in 0..<strandCount {
      let seed = deterministicNoise(i: strand &* 19 + 7, j: strand &* 23 + 11)
      let shell = Double(strand % 23) / 22.0
      let azimuthSeed = Double(strand / 23) * 1.28 + seed * .pi * 2.0
      let baseRadius = 0.24 + shell * 0.78
      let arcLength = 0.13 + seed * 0.16
      let width = (style == .highlight ? 0.009 : 0.011) * (1.12 - min(shell, 0.92) * 0.34)
      var previousPairIndex: Int32?

      for segment in 0..<segmentCount {
        let t = Double(segment) / Double(segmentCount - 1)
        let local = (t - 0.5) * arcLength
        let radius = baseRadius + sin(t * .pi + seed * .pi) * 0.035
        let spiralAngle = azimuthSeed - radius * 7.2 + local * 5.4
        let u = center.u + cos(spiralAngle) * radius + local * cos(spiralAngle + .pi * 0.5) * 0.34
        let v = center.v + sin(spiralAngle) * radius * 0.82 + local * sin(spiralAngle + .pi * 0.5) * 0.28
        let footprint = pow(pow(abs(u) / 1.1, 4.0) + pow(abs(v) / 1.02, 4.0), 0.25)
        let eyeRadius = sqrt(pow(u - center.u, 2.0) + pow(v - center.v, 2.0))
        guard footprint <= 1.04, eyeRadius > 0.34 else {
          previousPairIndex = nil
          continue
        }

        let height = relief.heightAt(u, v)
        guard height > 0.045 else {
          previousPairIndex = nil
          continue
        }

        let tangentAngle = spiralAngle + .pi * 0.5
        let normalX = cos(tangentAngle) * width
        let normalZ = sin(tangentAngle) * width * 0.82
        let lift = style == .highlight ? 0.046 : 0.040
        let y = height * cloudVerticalScale + lift
        let pairIndex = Int32(vertices.count)
        vertices.append(SCNVector3(Float((u + normalX) * cloudHorizontalScale), Float(y), Float((v + normalZ) * cloudHorizontalScale)))
        vertices.append(SCNVector3(Float((u - normalX) * cloudHorizontalScale), Float(y), Float((v - normalZ) * cloudHorizontalScale)))

        if let previousPairIndex {
          let a = previousPairIndex
          let b = a + 1
          let c = pairIndex + 1
          let d = pairIndex
          indices.append(contentsOf: [a, b, c, a, c, d])
        }
        previousPairIndex = pairIndex
      }
    }

    guard !vertices.isEmpty else {
      return SCNNode()
    }

    let geometry = SCNGeometry(
      sources: [SCNGeometrySource(vertices: vertices)],
      elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
    )
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = style == .highlight
      ? UIColor(white: 0.94, alpha: 0.34)
      : UIColor(white: 0.22, alpha: 0.18)
    material.emission.contents = style == .highlight
      ? UIColor(white: 0.82, alpha: 0.12)
      : UIColor.clear
    material.isDoubleSided = true
    material.readsFromDepthBuffer = true
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    return SCNNode(geometry: geometry)
  }

  private static func outflowFeatherNode(
    for adt: ADTAnalysis,
    satelliteSample: CloudTopReliefSatelliteSample?
  ) -> SCNNode {
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let relief = CloudTopReliefField(
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let featherCount = 96
    let segmentCount = 16
    var vertices: [SCNVector3] = []
    var indices: [Int32] = []
    vertices.reserveCapacity(featherCount * segmentCount * 2)
    indices.reserveCapacity(featherCount * segmentCount * 6)

    for feather in 0..<featherCount {
      let seed = deterministicNoise(i: feather &* 31 + 13, j: feather &* 17 + 5)
      let secondarySeed = deterministicNoise(i: feather &* 11 + 29, j: feather &* 43 + 3)
      let baseAngle = Double(feather) / Double(featherCount) * .pi * 2.0 + (seed - 0.5) * 0.25
      let startRadius = 0.44 + secondarySeed * 0.18
      let length = 0.36 + seed * 0.34
      let curvature = (secondarySeed - 0.5) * 0.28 + 0.18
      let startIndex = Int32(vertices.count)

      for segment in 0..<segmentCount {
        let t = Double(segment) / Double(segmentCount - 1)
        let radius = startRadius + length * t
        let angle = baseAngle + curvature * t + sin(t * .pi + seed * .pi) * 0.045
        let u = cos(angle) * radius
        let v = sin(angle) * radius * 0.82
        let footprint = pow(pow(abs(u) / 1.12, 4.0) + pow(abs(v) / 1.04, 4.0), 0.25)
        if footprint > 1.08 {
          vertices.append(SCNVector3(Float(u * cloudHorizontalScale), 0, Float(v * cloudHorizontalScale)))
          vertices.append(SCNVector3(Float(u * cloudHorizontalScale), 0, Float(v * cloudHorizontalScale)))
          continue
        }

        let tangentAngle = angle + .pi * 0.5 + curvature * 0.45
        let width = (0.010 + secondarySeed * 0.006) * (1.0 - t * 0.56)
        let normalX = cos(tangentAngle) * width
        let normalZ = sin(tangentAngle) * width * 0.82
        let height = relief.heightAt(u, v)
        let lift = 0.105 + t * 0.070 + cloudColdness * 0.018
        let y = height * cloudVerticalScale + lift
        vertices.append(SCNVector3(Float((u + normalX) * cloudHorizontalScale), Float(y), Float((v + normalZ) * cloudHorizontalScale)))
        vertices.append(SCNVector3(Float((u - normalX) * cloudHorizontalScale), Float(y), Float((v - normalZ) * cloudHorizontalScale)))
      }

      for segment in 0..<(segmentCount - 1) {
        let a = startIndex + Int32(segment * 2)
        let b = a + 1
        let c = a + 3
        let d = a + 2
        indices.append(contentsOf: [a, b, c, a, c, d])
      }
    }

    guard !vertices.isEmpty else {
      return SCNNode()
    }

    let geometry = SCNGeometry(
      sources: [SCNGeometrySource(vertices: vertices)],
      elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
    )
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = UIColor(white: 0.98, alpha: 0.20)
    material.emission.contents = UIColor(white: 0.92, alpha: 0.11)
    material.isDoubleSided = true
    material.readsFromDepthBuffer = true
    material.writesToDepthBuffer = false
    geometry.materials = [material]
    return SCNNode(geometry: geometry)
  }

  private static func deterministicNoise(i: Int, j: Int) -> Double {
    let seed = (i &* 73_856_093) ^ (j &* 19_349_663) ^ 0x9E37
    let mixed = seed ^ (seed >> 13) ^ (seed << 7)
    return Double(abs(mixed % 10_000)) / 10_000.0
  }

  private static func normals(for vertices: [SCNVector3], gridCount: Int, slopeScale: Float) -> [SCNVector3] {
    guard vertices.count == gridCount * gridCount else {
      return Array(repeating: SCNVector3(0, 1, 0), count: vertices.count)
    }

    var normals = Array(repeating: SCNVector3(0, 1, 0), count: vertices.count)
    DispatchQueue.concurrentPerform(iterations: gridCount) { j in
      for i in 0..<gridCount {
        let left = vertices[j * gridCount + max(i - 1, 0)]
        let right = vertices[j * gridCount + min(i + 1, gridCount - 1)]
        let up = vertices[max(j - 1, 0) * gridCount + i]
        let down = vertices[min(j + 1, gridCount - 1) * gridCount + i]
        let xVector = SCNVector3(right.x - left.x, (right.y - left.y) * slopeScale, right.z - left.z)
        let zVector = SCNVector3(down.x - up.x, (down.y - up.y) * slopeScale, down.z - up.z)
        normals[j * gridCount + i] = normalized(cross(zVector, xVector))
      }
    }
    return normals
  }

  private static func cross(_ a: SCNVector3, _ b: SCNVector3) -> SCNVector3 {
    SCNVector3(
      a.y * b.z - a.z * b.y,
      a.z * b.x - a.x * b.z,
      a.x * b.y - a.y * b.x
    )
  }

  private static func normalized(_ vector: SCNVector3) -> SCNVector3 {
    let length = sqrt(vector.x * vector.x + vector.y * vector.y + vector.z * vector.z)
    guard length > 0.0001 else {
      return SCNVector3(0, 1, 0)
    }
    return SCNVector3(vector.x / length, vector.y / length, vector.z / length)
  }

  private static func cameraNode(mode: CloudTopReliefCameraMode) -> SCNNode {
    let node = SCNNode()
    let camera = SCNCamera()
    camera.usesOrthographicProjection = true
    camera.fieldOfView = 32
    camera.zNear = 0.1
    camera.zFar = 100
    node.camera = camera
    switch mode {
    case .card:
      camera.orthographicScale = 6.72
      node.position = SCNVector3(5.20, 5.10, 6.20)
      node.look(at: SCNVector3(0, 0.20, 0))
    case .reference:
      camera.orthographicScale = 9.8
      node.position = SCNVector3(5.2, 4.2, 6.1)
      node.look(at: SCNVector3(0.0, 0.38, 0.0))
    case .gallery:
      camera.orthographicScale = 9.75
      node.position = SCNVector3(5.45, 4.25, 6.2)
      node.look(at: SCNVector3(0.0, 0.38, 0.0))
    case .wideGallery:
      camera.orthographicScale = 11.7
      node.position = SCNVector3(5.9, 4.8, 6.75)
      node.look(at: SCNVector3(0.0, 0.34, 0.0))
    case .landscapeReference:
      camera.orthographicScale = 5.95
      node.position = SCNVector3(6.05, 6.30, 6.05)
      node.look(at: SCNVector3(0.0, 0.30, 0.0))
    case .landscapeClose:
      camera.orthographicScale = 5.38
      node.position = SCNVector3(6.00, 6.10, 5.95)
      node.look(at: SCNVector3(0.0, 0.28, 0.0))
    }
    return node
  }

  private static func environmentBool(_ key: String, defaultValue: Bool) -> Bool {
    guard let raw = ProcessInfo.processInfo.environment[key]?.lowercased() else {
      return defaultValue
    }
    switch raw {
    case "1", "true", "yes", "on":
      return true
    case "0", "false", "no", "off":
      return false
    default:
      return defaultValue
    }
  }

  private static func environmentDouble(_ key: String, defaultValue: Double) -> Double {
    guard let raw = ProcessInfo.processInfo.environment[key],
          let value = Double(raw),
          value.isFinite else {
      return defaultValue
    }
    return value
  }

  private static func keyLightNode() -> SCNNode {
    let node = SCNNode()
    let light = SCNLight()
    light.type = .directional
    light.intensity = 2850
    light.castsShadow = true
    light.shadowMode = .deferred
    light.shadowRadius = 5
    light.shadowSampleCount = 24
    light.shadowColor = UIColor(white: 0.0, alpha: 0.44)
    node.light = light
    node.eulerAngles = SCNVector3(-0.92, 0.36, -0.78)
    return node
  }

  private static func cameraFillLightNode(mode: CloudTopReliefCameraMode) -> SCNNode {
    let node = SCNNode()
    let light = SCNLight()
    light.type = .omni
    switch mode {
    case .reference, .landscapeReference, .landscapeClose:
      light.intensity = 610
    default:
      light.intensity = 320
    }
    node.light = light
    switch mode {
    case .card:
      node.position = SCNVector3(3.8, 2.8, 4.6)
    case .reference, .gallery, .wideGallery, .landscapeReference, .landscapeClose:
      node.position = SCNVector3(4.2, 3.0, 5.2)
    }
    return node
  }

  private static func fillLightNode() -> SCNNode {
    let node = SCNNode()
    let light = SCNLight()
    light.type = .omni
    light.intensity = 135
    node.light = light
    node.position = SCNVector3(-3.6, 2.4, 3.8)
    return node
  }

  private static func ambientLightNode() -> SCNNode {
    let node = SCNNode()
    let light = SCNLight()
    light.type = .ambient
    light.intensity = 310
    light.color = UIColor(white: 0.72, alpha: 1)
    node.light = light
    return node
  }

  private static func debugWriteRenderImage(
    _ image: UIImage,
    debugBase: String,
    suffix: String
  ) {
    guard ProcessInfo.processInfo.environment["EXTREMEWEATHER_WRITE_HEIGHTMAP_DEBUG"] == "1" else {
      return
    }
    guard let data = image.pngData() else {
      return
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ExtremeWeatherReliefRenderVariants", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(debugBase)_\(suffix).png")
    try? data.write(to: url, options: .atomic)
  }

  private static func sanitize(_ raw: String) -> String {
    raw.replacingOccurrences(
      of: #"[^A-Za-z0-9._-]"#,
      with: "_",
      options: .regularExpression
    )
  }
}

private struct CloudTopReliefTyphoon3DAnalysisSurface {
  var heights: [Float]
  var tones: [Float]
  var opacities: [Float]
}

private enum CloudTopReliefTyphoon3DAnalysisGenerator {
  static func generate(
    gridCount: Int,
    cloudColdness: Double,
    eyeWarmth: Double,
    satelliteSample: CloudTopReliefSatelliteSample
  ) -> CloudTopReliefTyphoon3DAnalysisSurface {
    let count = gridCount * gridCount
    let maxIndex = gridCount - 1
    let eyeCenter = (u: satelliteSample.eyeCenterU, v: satelliteSample.eyeCenterV)
    let usesInfrared = satelliteSample.sourceDescription.contains("IR")
      || satelliteSample.sourceDescription.contains("赤外")

    var raw = Array(repeating: Float(0), count: count)
    DispatchQueue.concurrentPerform(iterations: gridCount) { j in
      for i in 0..<gridCount {
        let index = j * gridCount + i
        let u = Double(i) / Double(maxIndex) * 2.0 - 1.0
        let v = Double(j) / Double(maxIndex) * 2.0 - 1.0
        raw[index] = Float(satelliteSample.heightAt(u, v))
      }
    }

    let smooth = boxBlur(raw, gridCount: gridCount, radius: 2)
    let broad = boxBlur(raw, gridCount: gridCount, radius: 6)
    var heights = Array(repeating: Float(0), count: count)
    var tones = Array(repeating: Float(0), count: count)
    var opacities = Array(repeating: Float(0), count: count)

    DispatchQueue.concurrentPerform(iterations: gridCount) { j in
      for i in 0..<gridCount {
        let index = j * gridCount + i
        let u = Double(i) / Double(maxIndex) * 2.0 - 1.0
        let v = Double(j) / Double(maxIndex) * 2.0 - 1.0
        let components = pixelComponents(
          u: u,
          v: v,
          source: Double(raw[index]),
          smoothSource: Double(smooth[index]),
          broadSource: Double(broad[index]),
          eyeCenter: eyeCenter,
          usesInfrared: usesInfrared,
          cloudColdness: cloudColdness,
          eyeWarmth: eyeWarmth
        )
        heights[index] = Float(components.height)
        tones[index] = Float(components.tone)
        opacities[index] = Float(components.opacity)
      }
    }

    return CloudTopReliefTyphoon3DAnalysisSurface(
      heights: heights,
      tones: tones,
      opacities: opacities
    )
  }

  private static func pixelComponents(
    u: Double,
    v: Double,
    source: Double,
    smoothSource: Double,
    broadSource: Double,
    eyeCenter: (u: Double, v: Double),
    usesInfrared: Bool,
    cloudColdness: Double,
    eyeWarmth: Double
  ) -> (height: Double, tone: Double, opacity: Double) {
    let du = u - eyeCenter.u
    let dv = v - eyeCenter.v
    let radius = sqrt(du * du + dv * dv)
    let angle = atan2(dv, du)
    let squareRadius = max(abs(u), abs(v))
    let footprintRadius = pow(pow(abs(u) / 1.18, 4.0) + pow(abs(v) / 1.08, 4.0), 0.25)
    let edgeFadeA = smoothstep(edge0: 1.22, edge1: 0.72, value: footprintRadius)
    let edgeFadeB = smoothstep(edge0: 1.00, edge1: 0.78, value: squareRadius)
    let edgeFade = edgeFadeA * edgeFadeB
    let strictProjectedMask = ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "zbufferBoard"

    let ridge = max(0, source - smoothSource * 0.86)
    let darkGroove = max(0, broadSource - source)
    let eyeCore = gaussian(radius, width: 0.010 + 0.002 * eyeWarmth)
    let eyeBasin = gaussian(radius, width: 0.028 + 0.003 * eyeWarmth)
    let imageMask = strictProjectedMask
      ? smoothstep(edge0: usesInfrared ? 0.080 : 0.074, edge1: 0.30, value: smoothSource)
      : smoothstep(edge0: usesInfrared ? 0.020 : 0.018, edge1: 0.12, value: smoothSource)
    let analyticMask = gaussian(radius - 0.56, width: 0.72) * (strictProjectedMask ? 0.20 : 0.88)
    let cloudMask = (strictProjectedMask ? max(imageMask, analyticMask * imageMask) : max(imageMask, analyticMask)) * edgeFade
    let projectedStormMask = strictProjectedMask
      ? imageMask * smoothstep(edge0: 1.42, edge1: 0.88, value: radius) * edgeFade
      : cloudMask
    let eyeGuard = 1.0 - eyeBasin * (strictProjectedMask ? 0.86 : 0.70)
    let cloudBody = pow(max(smoothSource, source * 0.72), usesInfrared ? 1.10 : 1.02)
      * projectedStormMask
      * eyeGuard
    let broadSkirt = smoothstep(edge0: 0.060, edge1: 0.20, value: broadSource + smoothSource * 0.32)
      * smoothstep(edge0: 0.42, edge1: 1.30, value: radius)
      * smoothstep(edge0: 1.46, edge1: 1.02, value: radius)
      * edgeFade
      * imageMask
      * eyeGuard
    let broadBody = smoothstep(edge0: 0.050, edge1: 0.20, value: broadSource + smoothSource * 0.28)
      * smoothstep(edge0: 1.46, edge1: 0.96, value: radius)
      * (0.72 + smoothSource * 0.28)
      * edgeFade
      * imageMask
      * eyeGuard

    let innerA = spiralBand(radius: radius, angle: angle, turn: 8.8, offset: -2.05, width: 0.105) * 0.90
    let innerB = spiralBand(radius: radius, angle: angle, turn: 8.0, offset: -0.55, width: 0.128) * 0.62
    let innerC = spiralBand(radius: radius, angle: angle, turn: 7.4, offset: 1.10, width: 0.155) * 0.38
    let innerSpiral = (innerA + innerB + innerC) * gaussian(radius - 0.30, width: 0.25)

    let outerA = spiralBand(radius: radius, angle: angle, turn: 6.0, offset: -1.80, width: 0.18) * 0.75
    let outerB = spiralBand(radius: radius, angle: angle, turn: 5.2, offset: 0.55, width: 0.22) * 0.56
    let outerC = spiralBand(radius: radius, angle: angle, turn: 4.8, offset: 2.60, width: 0.24) * 0.42
    let outerSpiral = (outerA + outerB + outerC) * gaussian(radius - 0.78, width: 0.48)

    let eyewallBase = gaussian(radius - 0.096, width: 0.032) * (0.42 + cloudColdness * 0.08)
    let eyewallTexture = 0.76 + innerSpiral * 0.24 + ridge * 0.42
    let eyewall = eyewallBase * eyewallTexture * (1.0 - eyeCore * 0.96)

    let centralShield = gaussian(radius - 0.31, width: 0.39)
      * (usesInfrared ? 0.31 : 0.36)
      * (1.0 - eyeBasin * 0.90)
      * (strictProjectedMask ? 0.28 : 1.0)
    let broadShield = gaussian(radius - 0.66, width: 0.66)
      * smoothstep(edge0: 0.16, edge1: 0.44, value: radius)
      * (usesInfrared ? 0.22 : 0.26)
      * (strictProjectedMask ? 0.18 : 1.0)
    let imageRelief = pow(max(smoothSource, source * 0.82), usesInfrared ? 0.98 : 0.92)
      * cloudMask
      * (usesInfrared ? (strictProjectedMask ? 0.58 : 0.48) : (strictProjectedMask ? 0.62 : 0.54))
    let bandGate = smoothstep(edge0: 0.08, edge1: 0.36, value: radius)
    let bandRelief = (innerSpiral * 0.20 + outerSpiral * 0.18)
      * (0.50 + ridge * 1.22 + source * 0.28)
      * bandGate
    let spiralGroove = max(0, broadSource - source)
      * smoothstep(edge0: 0.14, edge1: 1.18, value: radius)
      * smoothstep(edge0: 1.50, edge1: 0.40, value: radius)
      * projectedStormMask
    let textureRelief = (ridge * 0.12 - darkGroove * 0.055)
      * gaussian(radius - 0.62, width: 0.68)
      * edgeFade
    let outflowWave = pow(max(0, sin(angle * 13.0 + radius * 34.0)), 2.2)
    let outflow = outflowWave
      * gaussian(radius - 0.96, width: 0.44)
      * smoothstep(edge0: 0.50, edge1: 0.86, value: radius)
      * 0.050
    let eyeCut = eyeBasin * (usesInfrared ? 0.43 : 0.48)
      + eyeCore * (usesInfrared ? 0.62 : 0.68)

    let rawHeight: Double
    if strictProjectedMask {
      rawHeight =
        cloudBody * (usesInfrared ? 0.34 : 0.40)
        + centralShield * 0.18
        + broadBody * 0.035
        + broadSkirt * 0.045
        + imageRelief * 0.24
        + bandRelief * 1.10
        + textureRelief * 0.92
        + outflow
        + eyewall * 1.08
        - spiralGroove * 0.135
        - eyeCut * 1.04
    } else {
      rawHeight = imageRelief + centralShield + broadShield + bandRelief + textureRelief + outflow + eyewall - eyeCut
    }
    let height = softLimit(max(0, rawHeight * edgeFade), limit: usesInfrared ? 1.32 : 1.42)

    let eyewallTone = gaussian(radius - 0.118, width: 0.046) * 0.10
    let spiralToneGate = smoothstep(edge0: 0.10, edge1: 0.44, value: radius)
    let spiralTone = (innerSpiral * 0.055 + outerSpiral * 0.060) * spiralToneGate
    let eyeShade = eyeBasin * 0.20 + eyeCore * 0.42
    let rawTone: Double
    if strictProjectedMask {
      let sourceTexture = max(source, smoothSource * 0.82)
      let cloudShadow = darkGroove * 0.16 + spiralGroove * 0.095
      rawTone =
        0.49
        + sourceTexture * 0.31
        + smoothSource * 0.055
        + height * 0.105
        + ridge * 0.155
        + eyewallTone * 1.18
        + spiralTone * 1.45
        - cloudShadow
        - eyeShade * 1.05
    } else {
      rawTone =
        0.83
        + height * 0.18
        + smoothSource * 0.085
        + ridge * 0.070
        + eyewallTone
        + spiralTone
        - darkGroove * 0.080
        - eyeShade
    }
    let tone = min(max(rawTone, strictProjectedMask ? 0.18 : 0.24), strictProjectedMask ? 0.94 : 0.985)

    let rawOpacity = strictProjectedMask
      ? (
        0.045
          + projectedStormMask * 0.44
          + cloudBody * 0.28
          + centralShield * 0.24
          + broadSkirt * 0.13
          + eyewall * 0.88
          + (innerSpiral + outerSpiral) * 0.26
          + ridge * 0.20
          - spiralGroove * 0.36
          - eyeCore * 0.42
      )
      : (
        0.34
          + cloudMask * 0.92
          + centralShield * 1.40
          + broadShield * 1.20
          + eyewall * 0.80
          + (innerSpiral + outerSpiral) * 0.20
          - eyeCore * 0.42
      )
    let opacity = min(max(rawOpacity * edgeFade, 0), 1.0)
    return (height, tone, opacity)
  }

  private static func boxBlur(_ values: [Float], gridCount: Int, radius: Int) -> [Float] {
    guard radius > 0 else {
      return values
    }
    var output = Array(repeating: Float(0), count: values.count)
    DispatchQueue.concurrentPerform(iterations: gridCount) { y in
      for x in 0..<gridCount {
        var total = 0.0
        var samples = 0.0
        let minY = max(y - radius, 0)
        let maxY = min(y + radius, gridCount - 1)
        let minX = max(x - radius, 0)
        let maxX = min(x + radius, gridCount - 1)
        for yy in minY...maxY {
          for xx in minX...maxX {
            total += Double(values[yy * gridCount + xx])
            samples += 1.0
          }
        }
        output[y * gridCount + x] = Float(total / max(samples, 1.0))
      }
    }
    return output
  }

  private static func gaussian(_ value: Double, width: Double) -> Double {
    exp(-pow(value / max(width, 0.001), 2.0))
  }

  private static func spiralBand(radius: Double, angle: Double, turn: Double, offset: Double, width: Double) -> Double {
    exp(-pow(sin(angle + radius * turn + offset), 2.0) / max(width, 0.001))
  }

  private static func smoothstep(edge0: Double, edge1: Double, value: Double) -> Double {
    let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
  }

  private static func softLimit(_ value: Double, limit: Double) -> Double {
    let knee = limit * 0.74
    guard value > knee else {
      return value
    }
    let headroom = max(limit - knee, 0.001)
    return knee + headroom * (1 - exp(-(value - knee) / headroom))
  }
}

private enum CloudTopReliefMacStyleRenderer {
  private static let cacheQueue = DispatchQueue(label: "com.extremeweather.relief.mac-style-render-cache")
  private static var productCache: [String: CloudTopReliefMacStyleRenderProduct] = [:]
  private static var productCacheOrder: [String] = []
  private static let productCacheLimit = 4

  static func render(adt: ADTAnalysis, satelliteSample: CloudTopReliefSatelliteSample) -> UIImage? {
    renderProduct(adt: adt, satelliteSample: satelliteSample)?.image
  }

  static func renderProduct(adt: ADTAnalysis, satelliteSample: CloudTopReliefSatelliteSample) -> CloudTopReliefMacStyleRenderProduct? {
    let cacheKey = renderCacheKey(adt: adt, satelliteSample: satelliteSample)
    if let cached = cachedProduct(for: cacheKey) {
      #if DEBUG
      print("[ExtremeWeather][Relief] mac-style render cache hit key=\(cacheKey)")
      #endif
      return cached
    }
    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "macReferenceImage",
       let referenceProduct = bundledMacReferenceProduct() {
      storeProduct(referenceProduct, for: cacheKey)
      return referenceProduct
    }
    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "macAssetZBuffer",
       let assetProduct = renderMacAssetZBufferProduct() {
      storeProduct(assetProduct, for: cacheKey)
      return assetProduct
    }
    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "relief2D",
       let relief2DProduct = renderRelief2DProduct() {
      storeProduct(relief2DProduct, for: cacheKey)
      return relief2DProduct
    }
    let startedAt = Date()
    let width = 1280
    let heightPixels = 900
    let gridCount = 180
    let cloudColdness = adt.cloudTemperatureC.map { min(max(abs($0) / 85.0, 0.35), 1.0) } ?? 0.72
    let eyeWarmth = adt.centerTemperatureC.map { min(max(($0 + 5.0) / 32.0, 0.35), 1.0) } ?? 0.72
    let surface = CloudTopReliefTyphoon3DAnalysisGenerator.generate(
      gridCount: gridCount,
      cloudColdness: cloudColdness,
      eyeWarmth: eyeWarmth,
      satelliteSample: satelliteSample
    )
    let count = width * heightPixels
    var pixels = Array(repeating: UInt8(0), count: count * 4)
    var zBuffer = Array(repeating: -Double.greatestFiniteMagnitude, count: count)
    fillBackgroundAndBase(pixels: &pixels, width: width, height: heightPixels)
    fillBaseDepth(zBuffer: &zBuffer, width: width, height: heightPixels)

    let maxIndex = gridCount - 1
    let originX = Double(width) * 0.50
    let originY = Double(heightPixels) * 0.65
    let projectionScaleX = Double(width) * 0.255
    let projectionScaleY = Double(heightPixels) * 0.180
    let renderZScale = Double(heightPixels) * 0.170

    func heightAt(_ x: Int, _ y: Int) -> Double {
      let xx = min(max(x, 0), maxIndex)
      let yy = min(max(y, 0), maxIndex)
      return Double(surface.heights[yy * gridCount + xx])
    }

    func vertex(_ x: Int, _ y: Int) -> (x: Double, y: Double, z: Double, u: Double, v: Double) {
      let u = Double(x) / Double(maxIndex) * 2.0 - 1.0
      let v = Double(y) / Double(maxIndex) * 2.0 - 1.0
      let h = heightAt(x, y)
      let sx = originX + (u - v) * projectionScaleX
      let sy = originY + (u + v) * projectionScaleY - h * renderZScale
      let depth = h * 6.0 - (u + v) * 0.10
      return (sx, sy, depth, u, v)
    }

    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "zbufferBoard" {
      renderProjectedSurfaceBoard(
        pixels: &pixels,
        zBuffer: &zBuffer,
        width: width,
        height: heightPixels,
        gridCount: gridCount,
        surface: surface,
        heightAt: heightAt,
        vertex: vertex
      )
    } else {
      for y in 0..<gridCount {
        for x in 0..<gridCount {
          let index = y * gridCount + x
          let opacity = Double(surface.opacities[index])
          let h = Double(surface.heights[index])
          guard opacity > 0.035, h > 0.010 else { continue }

          let point = vertex(x, y)
          let left = heightAt(x - 1, y)
          let right = heightAt(x + 1, y)
          let down = heightAt(x, y - 1)
          let up = heightAt(x, y + 1)
          let nx = (left - right) * 3.0
          let ny = 1.0
          let nz = (down - up) * 3.0
          let normalLength = max(sqrt(nx * nx + ny * ny + nz * nz), 0.001)
          let light = max(0, (nx * -0.42 + ny * 0.78 + nz * 0.46) / normalLength)
          let tone = min(max(Double(surface.tones[index]) * (0.76 + light * 0.31) + h * 0.05, 0.42), 0.99)
          let alpha = min(max(0.66 + opacity * 1.60 + h * 0.36, 0.0), 1.0)
          let radius = max(3, min(9, Int(round(2.8 + h * 5.8 + opacity * 3.0))))
          let veilAlpha = min(max(0.28 + opacity * 0.72 + h * 0.14, 0.0), 0.72)
          let veilRadius = max(14, min(24, radius + Int(round(11.0 + opacity * 5.0))))
          let bodyAlpha = min(max(0.84 + opacity * 0.84 + h * 0.22, 0.0), 1.0)
          let bodyRadius = max(12, min(25, radius + 11))
          if x.isMultiple(of: 3), y.isMultiple(of: 3) {
            splat(
              pixels: &pixels,
              zBuffer: &zBuffer,
              width: width,
              height: heightPixels,
              centerX: point.x,
              centerY: point.y,
              depth: point.z + 0.025,
              radius: veilRadius,
              tone: max(tone * 0.965, 0.78),
              alpha: veilAlpha
            )
          }
          splat(
            pixels: &pixels,
            zBuffer: &zBuffer,
            width: width,
            height: heightPixels,
            centerX: point.x,
            centerY: point.y,
            depth: point.z + 0.04,
            radius: bodyRadius,
            tone: max(tone * 0.985, 0.88),
            alpha: bodyAlpha
          )
          splat(
            pixels: &pixels,
            zBuffer: &zBuffer,
            width: width,
            height: heightPixels,
            centerX: point.x,
            centerY: point.y,
            depth: point.z,
            radius: radius,
            tone: tone,
            alpha: alpha
          )
        }
      }
    }

    drawEyeDecal(
      pixels: &pixels,
      zBuffer: &zBuffer,
      width: width,
      height: heightPixels,
      center: vertex(
        min(max(Int(round((satelliteSample.eyeCenterU + 1.0) * 0.5 * Double(maxIndex))), 0), maxIndex),
        min(max(Int(round((satelliteSample.eyeCenterV + 1.0) * 0.5 * Double(maxIndex))), 0), maxIndex)
      ),
      eyeWarmth: eyeWarmth
    )
    softenInteriorBlueBase(pixels: &pixels, width: width, height: heightPixels)
    restoreProjectedSpiralTone(pixels: &pixels, width: width, height: heightPixels)
    restoreOuterCloudBelt(
      pixels: &pixels,
      zBuffer: &zBuffer,
      width: width,
      height: heightPixels,
      gridCount: gridCount,
      surface: surface,
      vertex: vertex
    )
    restoreCloudFiberDetail(
      pixels: &pixels,
      zBuffer: &zBuffer,
      width: width,
      height: heightPixels,
      gridCount: gridCount,
      surface: surface,
      heightAt: heightAt,
      vertex: vertex
    )
    reinforceInnerEyeRelief(
      pixels: &pixels,
      width: width,
      height: heightPixels,
      center: vertex(
        min(max(Int(round((satelliteSample.eyeCenterU + 1.0) * 0.5 * Double(maxIndex))), 0), maxIndex),
        min(max(Int(round((satelliteSample.eyeCenterV + 1.0) * 0.5 * Double(maxIndex))), 0), maxIndex)
      ),
      eyeWarmth: eyeWarmth
    )
    drawEyeDecal(
      pixels: &pixels,
      zBuffer: &zBuffer,
      width: width,
      height: heightPixels,
      center: vertex(
        min(max(Int(round((satelliteSample.eyeCenterU + 1.0) * 0.5 * Double(maxIndex))), 0), maxIndex),
        min(max(Int(round((satelliteSample.eyeCenterV + 1.0) * 0.5 * Double(maxIndex))), 0), maxIndex)
      ),
      eyeWarmth: eyeWarmth
    )

    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let cgImage = CGImage(
            width: width,
            height: heightPixels,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
          ) else {
      return nil
    }
    let image = UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    let eyePoint = vertex(
      min(max(Int(round((satelliteSample.eyeCenterU + 1.0) * 0.5 * Double(maxIndex))), 0), maxIndex),
      min(max(Int(round((satelliteSample.eyeCenterV + 1.0) * 0.5 * Double(maxIndex))), 0), maxIndex)
    )
    let reliefTargetWidth = Int(environmentDouble("EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_WIDTH", defaultValue: 260).rounded())
    let imageRelief = makeImageReliefMap(
      pixels: pixels,
      width: width,
      height: heightPixels,
      targetWidth: max(64, reliefTargetWidth),
      eyePoint: CGPoint(x: eyePoint.x, y: eyePoint.y)
    )
    var relief = makeProjectedSurfaceReliefMap(
      surface: surface,
      gridCount: gridCount,
      imageWidth: width,
      imageHeight: heightPixels,
      targetWidth: max(64, reliefTargetWidth),
      fallback: imageRelief.values,
      eyeCenterU: satelliteSample.eyeCenterU,
      eyeCenterV: satelliteSample.eyeCenterV,
      vertex: vertex
    )
    writeReliefHeightmapPNG(
      relief.values,
      width: relief.width,
      height: relief.height,
      name: "projectedFinalHeightmap"
    )
    let surfaceRelief = makeSurfaceGridReliefMap(
      surface: surface,
      gridCount: gridCount,
      targetSize: max(64, reliefTargetWidth),
      eyeCenterU: satelliteSample.eyeCenterU,
      eyeCenterV: satelliteSample.eyeCenterV
    )
    writeReliefHeightmapPNG(
      surfaceRelief.values,
      width: surfaceRelief.width,
      height: surfaceRelief.height,
      name: "finalHeightmap"
    )
    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_MODE"] == "surface" {
      relief = surfaceRelief
    }
    if let override = loadReliefHeightmapOverride(defaultWidth: relief.width, defaultHeight: relief.height) {
      relief = override
      #if DEBUG
      print("[ExtremeWeather][Relief] using debug heightmap override \(override.width)x\(override.height)")
      #endif
    }
    let product = CloudTopReliefMacStyleRenderProduct(
      image: image,
      reliefWidth: relief.width,
      reliefHeight: relief.height,
      relief: relief.values,
      eyeU: ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_MODE"] == "surface"
        ? CGFloat((satelliteSample.eyeCenterU + 1.0) * 0.5)
        : CGFloat(eyePoint.x / Double(width)),
      eyeV: ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_MODE"] == "surface"
        ? CGFloat((satelliteSample.eyeCenterV + 1.0) * 0.5)
        : CGFloat(eyePoint.y / Double(heightPixels))
    )
    storeProduct(product, for: cacheKey)
    #if DEBUG
    let elapsed = Date().timeIntervalSince(startedAt)
    print(String(format: "[ExtremeWeather][Relief] mac-style render finished %.2fs grid=%d image=%dx%d relief=%dx%d key=%@",
                 elapsed,
                 gridCount,
                 width,
                 heightPixels,
                 relief.width,
                 relief.height,
                 cacheKey))
    #endif
    return product
  }

  private static func renderCacheKey(adt: ADTAnalysis, satelliteSample: CloudTopReliefSatelliteSample) -> String {
    [
      adt.stormCode ?? adt.stormName,
      String(format: "%.2f", adt.cloudTemperatureC ?? -999),
      String(format: "%.2f", adt.centerTemperatureC ?? -999),
      satelliteSample.sourceDescription,
      "\(satelliteSample.dimension)",
      "\(satelliteSample.heights.count)",
      String(format: "%.4f", satelliteSample.eyeCenterU),
      String(format: "%.4f", satelliteSample.eyeCenterV),
      ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_INPUT"] ?? "",
      ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_WIDTH"] ?? "",
      ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_MODE"] ?? "",
      ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] ?? ""
    ].joined(separator: "|")
  }

  private static func bundledMacReferenceProduct() -> CloudTopReliefMacStyleRenderProduct? {
    guard let image = UIImage(named: "Typhoon3DReferenceZBufferHighview"),
          let cgImage = image.cgImage else {
      #if DEBUG
      print("[ExtremeWeather][Relief] bundled Mac reference image not found")
      #endif
      return nil
    }
    let width = cgImage.width
    let height = cgImage.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(
      data: &pixels,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      return nil
    }
    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

    let reliefTargetWidth = Int(environmentDouble("EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_WIDTH", defaultValue: 320).rounded())
    let relief = makeImageReliefMap(
      pixels: pixels,
      width: width,
      height: height,
      targetWidth: max(64, reliefTargetWidth),
      eyePoint: nil
    )
    writeReliefHeightmapPNG(
      relief.values,
      width: relief.width,
      height: relief.height,
      name: "macReferenceImageRelief"
    )
    #if DEBUG
    print("[ExtremeWeather][Relief] using bundled Mac reference image \(width)x\(height)")
    #endif
    return CloudTopReliefMacStyleRenderProduct(
      image: image,
      reliefWidth: relief.width,
      reliefHeight: relief.height,
      relief: relief.values,
      eyeU: nil,
      eyeV: nil,
      prefersImagePlane: true
    )
  }

  private static func renderMacAssetZBufferProduct() -> CloudTopReliefMacStyleRenderProduct? {
    guard let heightImage = UIImage(named: "Typhoon3DReferenceHeight"),
          let shadedImage = UIImage(named: "Typhoon3DReferenceShaded"),
          let spiralImage = UIImage(named: "Typhoon3DReferenceSpiralBands"),
          let eyewallImage = UIImage(named: "Typhoon3DReferenceEyewall"),
          let cloudImage = UIImage(named: "Typhoon3DReferenceCloud"),
          let shieldImage = UIImage(named: "Typhoon3DReferenceShield"),
          let heightCG = heightImage.cgImage,
          let shadedCG = shadedImage.cgImage,
          let spiralCG = spiralImage.cgImage,
          let eyewallCG = eyewallImage.cgImage,
          let cloudCG = cloudImage.cgImage,
          let shieldCG = shieldImage.cgImage,
          let heightRaster = grayscaleRaster(from: heightCG, side: min(320, min(heightCG.width, heightCG.height))),
          let shadedRaster = rgbRaster(from: shadedCG, width: heightRaster.width, height: heightRaster.height),
          let spiralRaster = grayscaleRaster(from: spiralCG, side: heightRaster.width),
          let eyewallRaster = grayscaleRaster(from: eyewallCG, side: heightRaster.width),
          let cloudRaster = grayscaleRaster(from: cloudCG, side: heightRaster.width),
          let shieldRaster = grayscaleRaster(from: shieldCG, side: heightRaster.width) else {
      #if DEBUG
      print("[ExtremeWeather][Relief] cannot load Mac asset zbuffer inputs")
      #endif
      return nil
    }
    guard let image = renderMacAssetZBufferImage(
      height: heightRaster,
      shaded: shadedRaster,
      spiralBands: spiralRaster,
      eyewall: eyewallRaster,
      cloud: cloudRaster,
      shield: shieldRaster
    ) else {
      return nil
    }
    writeDebugImagePNG(image, name: "macAssetZBufferImage")
    guard let cgImage = image.cgImage else {
      return nil
    }
    var pixels = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
    guard let context = CGContext(
      data: &pixels,
      width: cgImage.width,
      height: cgImage.height,
      bitsPerComponent: 8,
      bytesPerRow: cgImage.width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      return nil
    }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
    let reliefTargetWidth = Int(environmentDouble("EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_WIDTH", defaultValue: 320).rounded())
    let relief = makeImageReliefMap(
      pixels: pixels,
      width: cgImage.width,
      height: cgImage.height,
      targetWidth: max(64, reliefTargetWidth),
      eyePoint: nil
    )
    writeReliefHeightmapPNG(
      relief.values,
      width: relief.width,
      height: relief.height,
      name: "macAssetZBufferRelief"
    )
    #if DEBUG
    print("[ExtremeWeather][Relief] rendered Mac asset zbuffer \(cgImage.width)x\(cgImage.height)")
    #endif
    return CloudTopReliefMacStyleRenderProduct(
      image: image,
      reliefWidth: relief.width,
      reliefHeight: relief.height,
      relief: relief.values,
      eyeU: nil,
      eyeV: nil,
      prefersImagePlane: true
    )
  }

  private static func renderRelief2DProduct() -> CloudTopReliefMacStyleRenderProduct? {
    guard let heightImage = UIImage(named: "Typhoon3DReferenceHeight"),
          let heightMap = TyphoonHeightMapGenerator.makeHeightMap(from: heightImage, side: 512, gamma: 0.82) else {
      #if DEBUG
      print("[ExtremeWeather][Relief2D] cannot load bundled height map")
      #endif
      return nil
    }
    let adjustedHeightMap = TyphoonHeightMapGenerator.applyTyphoonEyeRelief(to: heightMap)
    let normalMap = TyphoonNormalMapGenerator.makeNormalMap(from: adjustedHeightMap, strength: 7.2)
    guard let image = TyphoonRelief2DRenderer.render(
      heightMap: adjustedHeightMap,
      normalMap: normalMap,
      parameters: TyphoonRelief2DParameters()
    ) else {
      return nil
    }
    TyphoonReliefDebugOutput.write(image: image, name: "relief2DShaded")
    if let normalImage = TyphoonReliefDebugOutput.normalMapImage(normalMap) {
      TyphoonReliefDebugOutput.write(image: normalImage, name: "relief2DNormalMap")
    }
    writeReliefHeightmapPNG(
      adjustedHeightMap.values,
      width: adjustedHeightMap.width,
      height: adjustedHeightMap.height,
      name: "relief2DHeightmap"
    )
    return CloudTopReliefMacStyleRenderProduct(
      image: image,
      reliefWidth: adjustedHeightMap.width,
      reliefHeight: adjustedHeightMap.height,
      relief: adjustedHeightMap.values,
      eyeU: 0.48071,
      eyeV: 0.48905,
      prefersImagePlane: true,
      prefersSwiftUIImage: true
    )
  }

  private static func cachedProduct(for key: String) -> CloudTopReliefMacStyleRenderProduct? {
    cacheQueue.sync {
      productCache[key]
    }
  }

  private static func storeProduct(_ product: CloudTopReliefMacStyleRenderProduct, for key: String) {
    cacheQueue.sync {
      if productCache[key] == nil {
        productCacheOrder.append(key)
      }
      productCache[key] = product
      while productCacheOrder.count > productCacheLimit {
        let removed = productCacheOrder.removeFirst()
        productCache.removeValue(forKey: removed)
      }
    }
  }

  private static func writeReliefHeightmapPNG(_ values: [Float], width: Int, height: Int, name: String) {
    let processInfo = ProcessInfo.processInfo
    guard processInfo.environment["EXTREMEWEATHER_MAC_STYLE_WRITE_HEIGHTMAP"] == "1"
            || processInfo.environment["EXTREMEWEATHER_WRITE_HEIGHTMAP_DEBUG"] == "1"
            || processInfo.arguments.contains("--write-heightmap-debug") else {
      return
    }
    guard values.count == width * height, width > 1, height > 1 else {
      return
    }
    let directory = debugHeightmapDirectory()
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(name).png")
    guard let image = grayscaleImage(values: values, width: width, height: height),
          let data = image.pngData() else {
      return
    }
    do {
      try data.write(to: url, options: .atomic)
      #if DEBUG
      print("[ExtremeWeather][Relief] wrote \(name) \(width)x\(height): \(url.path)")
      #endif
    } catch {
      #if DEBUG
      print("[ExtremeWeather][Relief] failed to write \(name): \(error.localizedDescription)")
      #endif
    }
  }

  private static func writeDebugImagePNG(_ image: UIImage, name: String) {
    let processInfo = ProcessInfo.processInfo
    guard processInfo.environment["EXTREMEWEATHER_MAC_STYLE_WRITE_HEIGHTMAP"] == "1"
            || processInfo.environment["EXTREMEWEATHER_WRITE_HEIGHTMAP_DEBUG"] == "1"
            || processInfo.arguments.contains("--write-heightmap-debug") else {
      return
    }
    let directory = debugHeightmapDirectory()
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(name).png")
    do {
      try image.pngData()?.write(to: url, options: .atomic)
      #if DEBUG
      print("[ExtremeWeather][Relief] wrote \(name): \(url.path)")
      #endif
    } catch {
      #if DEBUG
      print("[ExtremeWeather][Relief] failed to write \(name): \(error.localizedDescription)")
      #endif
    }
  }

  private static func loadReliefHeightmapOverride(
    defaultWidth: Int,
    defaultHeight: Int
  ) -> (width: Int, height: Int, values: [Float])? {
    guard let path = ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_INPUT"],
          !path.isEmpty else {
      return nil
    }
    guard let image = UIImage(contentsOfFile: NSString(string: path).expandingTildeInPath),
          let cgImage = image.cgImage else {
      #if DEBUG
      print("[ExtremeWeather][Relief] cannot open debug heightmap: \(path)")
      #endif
      return nil
    }
    let requestedWidth = Int(environmentDouble("EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_WIDTH", defaultValue: Double(defaultWidth)).rounded())
    let targetPixelWidth = max(16, requestedWidth)
    let targetPixelHeight = max(16, Int(round(Double(targetPixelWidth) * Double(defaultHeight) / Double(max(defaultWidth, 1)))))
    var pixels = [UInt8](repeating: 0, count: targetPixelWidth * targetPixelHeight * 4)
    guard let context = CGContext(
      data: &pixels,
      width: targetPixelWidth,
      height: targetPixelHeight,
      bitsPerComponent: 8,
      bytesPerRow: targetPixelWidth * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      return nil
    }
    context.interpolationQuality = CGInterpolationQuality.high
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetPixelWidth, height: targetPixelHeight))
    var values = [Float](repeating: 0, count: targetPixelWidth * targetPixelHeight)
    for index in 0..<(targetPixelWidth * targetPixelHeight) {
      let pixelIndex = index * 4
      let r = Double(pixels[pixelIndex]) / 255.0
      let g = Double(pixels[pixelIndex + 1]) / 255.0
      let b = Double(pixels[pixelIndex + 2]) / 255.0
      values[index] = Float(min(max(r * 0.299 + g * 0.587 + b * 0.114, 0), 1))
    }
    return (targetPixelWidth, targetPixelHeight, values)
  }

  private struct ReliefGrayRaster {
    var width: Int
    var height: Int
    var values: [Double]

    subscript(_ x: Int, _ y: Int) -> Double {
      let xx = min(max(x, 0), width - 1)
      let yy = min(max(y, 0), height - 1)
      return values[yy * width + xx]
    }
  }

  private struct ReliefRGBRaster {
    var width: Int
    var height: Int
    var r: [Double]
    var g: [Double]
    var b: [Double]
  }

  private struct ReliefProjectedVertex {
    var x: Double
    var y: Double
    var depth: Double
    var r: Double
    var g: Double
    var b: Double
    var alpha: Double
  }

  private static func grayscaleRaster(from cgImage: CGImage, side: Int) -> ReliefGrayRaster? {
    let targetSide = max(16, side)
    var pixels = [UInt8](repeating: 0, count: targetSide * targetSide * 4)
    guard let context = CGContext(
      data: &pixels,
      width: targetSide,
      height: targetSide,
      bitsPerComponent: 8,
      bytesPerRow: targetSide * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      return nil
    }
    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetSide, height: targetSide))
    var values = [Double](repeating: 0, count: targetSide * targetSide)
    for index in 0..<(targetSide * targetSide) {
      let pixelIndex = index * 4
      let red = Double(pixels[pixelIndex]) / 255.0
      let green = Double(pixels[pixelIndex + 1]) / 255.0
      let blue = Double(pixels[pixelIndex + 2]) / 255.0
      values[index] = min(max(red * 0.2126 + green * 0.7152 + blue * 0.0722, 0), 1)
    }
    return ReliefGrayRaster(width: targetSide, height: targetSide, values: values)
  }

  private static func rgbRaster(from cgImage: CGImage, width: Int, height: Int) -> ReliefRGBRaster? {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(
      data: &pixels,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      return nil
    }
    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    var raster = ReliefRGBRaster(
      width: width,
      height: height,
      r: [Double](repeating: 0, count: width * height),
      g: [Double](repeating: 0, count: width * height),
      b: [Double](repeating: 0, count: width * height)
    )
    for index in 0..<(width * height) {
      let pixelIndex = index * 4
      raster.r[index] = Double(pixels[pixelIndex]) / 255.0
      raster.g[index] = Double(pixels[pixelIndex + 1]) / 255.0
      raster.b[index] = Double(pixels[pixelIndex + 2]) / 255.0
    }
    return raster
  }

  private static func renderMacAssetZBufferImage(
    height: ReliefGrayRaster,
    shaded: ReliefRGBRaster,
    spiralBands: ReliefGrayRaster,
    eyewall: ReliefGrayRaster,
    cloud: ReliefGrayRaster,
    shield: ReliefGrayRaster
  ) -> UIImage? {
    let imageWidth = 1280
    let imageHeight = 900
    let n = height.width
    let step = 1
    let viewYSign = 1.0
    let resolutionScale = 640.0 / Double(n)
    let scaleX = 0.72 * resolutionScale
    let scaleY = 0.50 * resolutionScale
    let zScale = 47.5
    let originX = Double(imageWidth) * 0.50
    let originY = Double(imageHeight) * 0.64
    let broadHeight = blurRaster(height, radius: 5)
    let wideHeight = blurRaster(height, radius: 13)
    let cloud7 = blurRaster(cloud, radius: 3)
    let cloud12 = blurRaster(cloud, radius: 6)
    let shieldWide = blurRaster(shield, radius: 8)
    var pixels = [UInt8](repeating: 0, count: imageWidth * imageHeight * 4)
    var zBuffer = [Double](repeating: -Double.greatestFiniteMagnitude, count: imageWidth * imageHeight)

    for y in 0..<imageHeight {
      for x in 0..<imageWidth {
        let index = (y * imageWidth + x) * 4
        pixels[index] = UInt8(0.19 * 255)
        pixels[index + 1] = UInt8(0.19 * 255)
        pixels[index + 2] = UInt8(0.19 * 255)
        pixels[index + 3] = 255
      }
    }

    func projectBase(_ x: Int, _ y: Int) -> CGPoint {
      let centeredX = Double(x) - Double(n) * 0.5
      let centeredY = (Double(y) - Double(n) * 0.5) * viewYSign
      return CGPoint(
        x: originX + (centeredX - centeredY) * scaleX,
        y: originY + (centeredX + centeredY) * scaleY
      )
    }

    let baseCorners = [projectBase(0, 0), projectBase(n - 1, 0), projectBase(n - 1, n - 1), projectBase(0, n - 1)]
    let baseMinX = max(0, Int(floor(Double(baseCorners.map(\.x).min() ?? 0))))
    let baseMaxX = min(imageWidth - 1, Int(ceil(Double(baseCorners.map(\.x).max() ?? CGFloat(imageWidth - 1)))))
    let baseMinY = max(0, Int(floor(Double(baseCorners.map(\.y).min() ?? 0))))
    let baseMaxY = min(imageHeight - 1, Int(ceil(Double(baseCorners.map(\.y).max() ?? CGFloat(imageHeight - 1)))))
    if baseMinX <= baseMaxX, baseMinY <= baseMaxY {
      for py in baseMinY...baseMaxY {
        for px in baseMinX...baseMaxX {
          let p = CGPoint(x: px, y: py)
          if pointInTriangle(p, baseCorners[0], baseCorners[1], baseCorners[2])
            || pointInTriangle(p, baseCorners[0], baseCorners[2], baseCorners[3]) {
            let index = py * imageWidth + px
            pixels[index * 4] = UInt8(0.01 * 255)
            pixels[index * 4 + 1] = UInt8(0.34 * 255)
            pixels[index * 4 + 2] = UInt8(0.72 * 255)
            zBuffer[index] = -1e9
          }
        }
      }
    }

    func vertex(_ x: Int, _ y: Int) -> ReliefProjectedVertex {
      let centeredX = Double(x) - Double(n) * 0.5
      let centeredY = (Double(y) - Double(n) * 0.5) * viewYSign
      let xn = Double(x) / Double(max(n - 1, 1))
      let yn = Double(y) / Double(max(n - 1, 1))
      let rr = hypot((xn - 0.48071) / 0.48, (yn - 0.48905) / 0.48)
      let theta = atan2((yn - 0.48905) / 0.48, (xn - 0.48071) / 0.48)
      let pinholePit = gaussian(rr, 0.082) * 0.90
      let compactEyewallLift = gaussian(rr - 0.118, 0.042) * eyewall[x, y] * 0.014
      let z = min(max(height[x, y] - pinholePit + compactEyewallLift, 0), 1) * zScale
      let sx = originX + (centeredX - centeredY) * scaleX
      let sy = originY + (centeredX + centeredY) * scaleY - z
      func visualSurface(_ xx: Int, _ yy: Int) -> Double {
        height[xx, yy] * 0.72
          + cloud[xx, yy] * 0.10
          + spiralBands[xx, yy] * 0.070
          + eyewall[xx, yy] * 0.034
          - max(0, cloud12[xx, yy] - cloud[xx, yy]) * 0.060
      }
      let gx = (visualSurface(x + step, y) - visualSurface(x - step, y)) * 0.5
      let gy = (visualSurface(x, y + step) - visualSurface(x, y - step)) * 0.5
      let normalGain = 5.5 + shield[x, y] * 2.2 + spiralBands[x, y] * 2.0
      var nx = -gx * normalGain
      var ny = -gy * normalGain
      var nz = 0.58
      let length = max(sqrt(nx * nx + ny * ny + nz * nz), 0.0001)
      nx /= length
      ny /= length
      nz /= length
      let light = min(max(nx * -0.66 + ny * -0.84 + nz * 0.76, 0), 1)
      let shade = 0.50 + light * 0.43 + height[x, y] * 0.010
      let index = y * n + x
      let sourceLuma = shaded.r[index] * 0.30 + shaded.g[index] * 0.59 + shaded.b[index] * 0.11
      let localMean = (cloud[x - 2, y] + cloud[x + 2, y] + cloud[x, y - 2] + cloud[x, y + 2]) * 0.25
      let localRidge = max(0, cloud[x, y] - localMean)
      let localGroove = max(0, localMean - cloud[x, y])
      let broad = broadHeight[x, y]
      let wide = wideHeight[x, y]
      let componentSpiral = spiralBands[x, y]
      let componentEyewall = eyewall[x, y]
      let localBright = max(0, cloud[x, y] - cloud7[x, y])
      let localDark = max(0, cloud12[x, y] - cloud[x, y])
      let broadBody = smoothstep(edge0: 0.060, edge1: 0.32, value: shieldWide[x, y] + cloud12[x, y] * 0.18)
      let outerGroove = max(0, wide - broad)
      let frontSide = smoothstep(edge0: 0.50, edge1: 0.96, value: yn)
        * smoothstep(edge0: 0.18, edge1: 0.76, value: rr)
        * smoothstep(edge0: 1.28, edge1: 0.62, value: rr)
      let outerBandGate = smoothstep(edge0: 0.18, edge1: 0.54, value: rr) * smoothstep(edge0: 1.34, edge1: 0.62, value: rr)
      let spiralFiber = (
        spiralRidge(radius: rr, theta: theta, phase: 0.96, turns: 5.5, width: 0.34) * gaussian(rr - 0.26, 0.23)
          + spiralRidge(radius: rr, theta: theta, phase: 2.48, turns: 5.0, width: 0.38) * gaussian(rr - 0.48, 0.32)
          + spiralRidge(radius: rr, theta: theta, phase: -0.72, turns: 4.2, width: 0.42) * gaussian(rr - 0.84, 0.42)
      ) * outerBandGate * broadBody
      let spiralDark = (
        spiralRidge(radius: rr, theta: theta, phase: 1.72, turns: 5.6, width: 0.34) * gaussian(rr - 0.36, 0.27)
          + spiralRidge(radius: rr, theta: theta, phase: -1.12, turns: 4.6, width: 0.42) * gaussian(rr - 0.76, 0.40)
      ) * outerBandGate * broadBody
      let cloudBandMass = min(max(broadBody * 0.30 + localBright * 0.36 + spiralFiber * 0.06 + componentSpiral * 0.30, 0), 1)
      let layerWave = pow(max(0, sin(theta * 9.0 + rr * 28.0)), 2.0)
        * frontSide
        * broadBody
      let layerGroove = pow(max(0, sin(theta * 8.0 + rr * 24.0 + 1.25)), 2.4)
        * frontSide
        * broadBody
      let cloudTone = min(max(
        0.31
          + sourceLuma * 0.20
          + cloud[x, y] * 0.085
          + broadBody * 0.032
          + cloudBandMass * 0.038
          + localBright * 0.100
          + localRidge * 0.070
          + componentSpiral * 0.070
          + componentEyewall * 0.046
          + spiralFiber * 0.014
          + layerWave * 0.022
          - localDark * 0.170
          - outerGroove * 0.085
          - localGroove * 0.145
          - spiralDark * 0.046
          - frontSide * 0.038
          - layerGroove * 0.070,
        0.20
      ), 0.62)
      let litTone = min(max(
        cloudTone * shade
          + localBright * 0.070
          + localRidge * 0.040
          + componentSpiral * 0.060
          + componentEyewall * 0.036
          + spiralFiber * 0.012
          + layerWave * 0.022
          - localDark * 0.110
          - localGroove * 0.090
          - spiralDark * 0.044
          - frontSide * 0.040
          - layerGroove * 0.092,
        0.18
      ), 0.66)
      let coreFlatten = gaussian(rr - 0.32, 0.28)
      let textureBlend = min(max(
        height[x, y] * 0.18
          + cloud[x, y] * 0.18
          + broadBody * 0.10
          + localBright * 0.24
          + componentSpiral * 0.30
          + componentEyewall * 0.12
          + spiralFiber * 0.04
          + layerWave * 0.06,
        0
      ), 0.78)
      let alphaBase = min(max(
        smoothstep(edge0: 0.010, edge1: 0.075, value: height[x, y]) * (0.42 - coreFlatten * 0.08)
          + smoothstep(edge0: 0.050, edge1: 0.24, value: shieldWide[x, y]) * 0.36
          + cloudBandMass * 0.16
          + localBright * 0.18
          + componentSpiral * 0.075
          + componentEyewall * 0.080
          + spiralFiber * 0.030,
        0
      ), 0.98)
      let opacityBoost = min(max(
        smoothstep(edge0: 0.035, edge1: 0.18, value: height[x, y]) * 0.26
          + smoothstep(edge0: 0.065, edge1: 0.30, value: shieldWide[x, y]) * 0.12
          + componentEyewall * 0.085
          + localBright * 0.060
          + componentSpiral * 0.035,
        0
      ), 0.34)
      let alpha = min(max(alphaBase + opacityBoost, 0), 0.99) * (1.0 - frontSide * 0.06)
      let depth = -(centeredX + centeredY) * 0.60 + z * 0.72
      let sourceTextureTone = min(max(
        0.26
          + sourceLuma * 0.48
          + localBright * 0.075
          + localRidge * 0.050
          + componentEyewall * 0.032
          + spiralFiber * 0.012
          - localDark * 0.120
          - localGroove * 0.085
          - spiralDark * 0.036
          - layerGroove * 0.070,
        0.16
      ), 0.68)
      let materialTone = min(max(litTone - coreFlatten * 0.040, 0.16), 0.66)
      let finalTone = min(max(materialTone * (1 - textureBlend) + sourceTextureTone * textureBlend, 0.14), 0.74)
      let warmHighlight = min(max(localBright * 0.035 + componentEyewall * 0.018 + layerWave * 0.010, 0), 0.045)
      let coolShadow = min(max(localDark * 0.055 + localGroove * 0.035 + layerGroove * 0.026, 0), 0.075)
      return ReliefProjectedVertex(
        x: sx,
        y: sy,
        depth: depth,
        r: min(max(finalTone * 0.98 + warmHighlight - coolShadow * 0.35, 0), 0.82),
        g: min(max(finalTone * 1.00 + warmHighlight * 0.55 - coolShadow * 0.45, 0), 0.84),
        b: min(max(finalTone * 0.97 - coolShadow * 0.62, 0), 0.82),
        alpha: alpha
      )
    }

    func rasterize(_ a: ReliefProjectedVertex, _ b: ReliefProjectedVertex, _ c: ReliefProjectedVertex) {
      let area = edgeFunction(a.x, a.y, b.x, b.y, c.x, c.y)
      guard abs(area) > 0.000001 else { return }
      let minX = max(0, Int(floor(min(a.x, b.x, c.x))))
      let maxX = min(imageWidth - 1, Int(ceil(max(a.x, b.x, c.x))))
      let minY = max(0, Int(floor(min(a.y, b.y, c.y))))
      let maxY = min(imageHeight - 1, Int(ceil(max(a.y, b.y, c.y))))
      guard minX <= maxX, minY <= maxY else { return }
      for py in minY...maxY {
        for px in minX...maxX {
          let sampleX = Double(px) + 0.5
          let sampleY = Double(py) + 0.5
          let w0 = edgeFunction(b.x, b.y, c.x, c.y, sampleX, sampleY) / area
          let w1 = edgeFunction(c.x, c.y, a.x, a.y, sampleX, sampleY) / area
          let w2 = edgeFunction(a.x, a.y, b.x, b.y, sampleX, sampleY) / area
          guard w0 >= -0.001, w1 >= -0.001, w2 >= -0.001 else { continue }
          let alpha = a.alpha * w0 + b.alpha * w1 + c.alpha * w2
          guard alpha >= 0.03 else { continue }
          let depth = a.depth * w0 + b.depth * w1 + c.depth * w2
          let pixelIndex = py * imageWidth + px
          guard depth > zBuffer[pixelIndex] else { continue }
          zBuffer[pixelIndex] = depth
          let invAlpha = 1.0 - alpha
          let byteIndex = pixelIndex * 4
          let oldR = Double(pixels[byteIndex]) / 255.0
          let oldG = Double(pixels[byteIndex + 1]) / 255.0
          let oldB = Double(pixels[byteIndex + 2]) / 255.0
          let red = (a.r * w0 + b.r * w1 + c.r * w2) * alpha + oldR * invAlpha
          let green = (a.g * w0 + b.g * w1 + c.g * w2) * alpha + oldG * invAlpha
          let blue = (a.b * w0 + b.b * w1 + c.b * w2) * alpha + oldB * invAlpha
          pixels[byteIndex] = UInt8(min(max(red, 0), 1) * 255)
          pixels[byteIndex + 1] = UInt8(min(max(green, 0), 1) * 255)
          pixels[byteIndex + 2] = UInt8(min(max(blue, 0), 1) * 255)
          pixels[byteIndex + 3] = 255
        }
      }
    }

    for y in stride(from: 0, to: n - step - 1, by: step) {
      for x in stride(from: 0, to: n - step - 1, by: step) {
        let a = vertex(x, y)
        let b = vertex(x + step, y)
        let c = vertex(x + step, y + step)
        let d = vertex(x, y + step)
        rasterize(a, b, c)
        rasterize(a, c, d)
      }
    }

    let eyeX = min(max(Int(round(0.48071 * Double(n - 1))), 0), n - 1)
    let eyeY = min(max(Int(round(0.48905 * Double(n - 1))), 0), n - 1)
    let eyeVertex = vertex(eyeX, eyeY)
    let naturalRimRadiusX = 38.0
    let naturalRimRadiusY = 21.0
    let eyeOverlayCenterY = eyeVertex.y + 1.0
    let minEyeX = max(0, Int(floor(eyeVertex.x - naturalRimRadiusX - 3)))
    let maxEyeX = min(imageWidth - 1, Int(ceil(eyeVertex.x + naturalRimRadiusX + 3)))
    let minEyeY = max(0, Int(floor(eyeOverlayCenterY - naturalRimRadiusY - 3)))
    let maxEyeY = min(imageHeight - 1, Int(ceil(eyeOverlayCenterY + naturalRimRadiusY + 3)))
    if minEyeX <= maxEyeX, minEyeY <= maxEyeY {
      for py in minEyeY...maxEyeY {
        for px in minEyeX...maxEyeX {
          let dx = Double(px) + 0.5 - eyeVertex.x
          let dy = Double(py) + 0.5 - eyeOverlayCenterY
          let rr = hypot(dx / naturalRimRadiusX, dy / naturalRimRadiusY)
          guard rr <= 1.18 else { continue }
          let theta = atan2(dy / naturalRimRadiusY, dx / naturalRimRadiusX)
          let index = py * imageWidth + px
          let byteIndex = index * 4
          let currentR = Double(pixels[byteIndex]) / 255.0
          let currentG = Double(pixels[byteIndex + 1]) / 255.0
          let currentB = Double(pixels[byteIndex + 2]) / 255.0
          let vertical = min(max((dy / naturalRimRadiusY + 1.0) * 0.5, 0), 1)
          let ring = exp(-pow((rr - 0.72) / 0.24, 2))
          let innerShadow = exp(-pow((rr - 0.42) / 0.26, 2))
          let softCoreFill = exp(-pow(rr / 0.28, 2))
          let rrWarp = rr + sin(theta * 3.0 + rr * 7.5) * 0.018
          let innerSwirl = (
            spiralArm(radius: rrWarp, theta: theta, phase: -1.70, twist: 5.7, width: 0.17)
              + spiralArm(radius: rrWarp, theta: theta, phase: 0.20, twist: 5.2, width: 0.21) * 0.55
          ) * smoothstep(edge0: 0.18, edge1: 0.36, value: rr) * smoothstep(edge0: 1.05, edge1: 0.58, value: rr)
          let innerGroove = spiralArm(radius: rrWarp, theta: theta, phase: -0.52, twist: 5.5, width: 0.16)
            * smoothstep(edge0: 0.22, edge1: 0.42, value: rr) * smoothstep(edge0: 0.98, edge1: 0.56, value: rr)
          let crescent = min(max(0.58 + cos(theta + 2.00) * 0.24 + sin(theta * 2.0 - 0.45) * 0.10, 0.24), 0.94)
          let apertureWarp = sin(theta * 2.0 + vertical * 2.4) * 0.030 + cos(theta * 3.6 - vertical * 1.6) * 0.018
          let apertureRadius = max(0, rr + apertureWarp)
          let eyeInterior = smoothstep(edge0: 0.86, edge1: 0.18, value: rr)
          let eyeAperture = smoothstep(edge0: 0.48, edge1: 0.16, value: apertureRadius)
          let hardPinhole = exp(-pow(apertureRadius / 0.315, 2))
          let upperVeil = eyeInterior * smoothstep(edge0: 0.78, edge1: 0.10, value: vertical) * 0.052
          let lowerDepth = eyeInterior * pow(vertical, 1.18) * smoothstep(edge0: 0.055, edge1: 0.48, value: apertureRadius) * 0.62
          let lowerCoreShadow = exp(-pow(apertureRadius / 0.285, 2)) * pow(vertical, 1.34) * 0.48
          let apertureLip = exp(-pow((apertureRadius - 0.305) / 0.064, 2))
          let upperLip = apertureLip * smoothstep(edge0: 0.66, edge1: 0.12, value: vertical) * 0.23
          let lowerLip = apertureLip * smoothstep(edge0: 0.34, edge1: 0.92, value: vertical) * 0.19
          let whiteEyewall = exp(-pow((rr - 0.72) / 0.090, 2))
            * min(max(0.70 + crescent * 0.22 + innerSwirl * 0.20 - innerGroove * 0.12, 0.50), 1.0)
          let lightSide = min(max(0.68 - dx / naturalRimRadiusX * 0.18 - dy / naturalRimRadiusY * 0.30, 0.34), 0.92)
          let sideWallLight = apertureLip
            * min(max(0.62 - dx / naturalRimRadiusX * 0.28 - dy / naturalRimRadiusY * 0.18, 0.0), 1.0)
            * smoothstep(edge0: 0.86, edge1: 0.18, value: rr)
            * 0.055
          let innerContactShadow = exp(-pow((apertureRadius - 0.22) / 0.12, 2))
            * smoothstep(edge0: 0.34, edge1: 0.98, value: vertical)
            * 0.12
          let rimLift = ring * crescent * 0.105 * lightSide
          let swirlLift = innerSwirl * 0.030 * lightSide
          let basinShade = innerShadow * 0.014 * min(max(1.0 - softCoreFill * 0.60, 0.25), 1.0)
          let swirlShade = innerGroove * 0.026
          let centerLift = softCoreFill * max(0, 0.58 - (currentR + currentG + currentB) / 3.0) * 0.18 * smoothstep(edge0: 0.80, edge1: 0.18, value: vertical)
          let swirlToneBreakup = min(max(innerSwirl * 0.36 - innerGroove * 0.24, -0.08), 0.10)
          let reliefLift = rimLift + swirlLift + centerLift + upperVeil + upperLip + sideWallLight + whiteEyewall * 0.112
          let reliefShade = lowerDepth + lowerCoreShadow + innerContactShadow + lowerLip + basinShade + swirlShade
          let mixedR = min(max(currentR + reliefLift - reliefShade, 0), 1)
          let mixedG = min(max(currentG + reliefLift - reliefShade, 0), 1)
          let mixedB = min(max(currentB + reliefLift * 0.96 - reliefShade * 0.92, 0), 1)
          let apertureTone = min(
            min(max(0.34 - vertical * 0.46 - smoothstep(edge0: 0.045, edge1: 0.52, value: apertureRadius) * 0.088 + swirlToneBreakup * 0.020, 0.030), 0.34),
            0.032 + vertical * 0.072 + apertureRadius * 0.052
          )
          let apertureBlend = min(max(eyeAperture * (0.72 + vertical * 0.34), hardPinhole), 1)
          let blend = min(max(ring * 0.40 + innerShadow * 0.08 + softCoreFill * 0.08 + (innerSwirl + innerGroove) * 0.18 + eyeInterior * 0.48 + whiteEyewall * 0.24, 0), 0.92)
          let red = currentR * (1 - blend) + mixedR * blend
          let green = currentG * (1 - blend) + mixedG * blend
          let blue = currentB * (1 - blend) + mixedB * blend
          pixels[byteIndex] = UInt8(min(max(red * (1 - apertureBlend) + apertureTone * apertureBlend, 0), 1) * 255)
          pixels[byteIndex + 1] = UInt8(min(max(green * (1 - apertureBlend) + (apertureTone + 0.006) * apertureBlend, 0), 1) * 255)
          pixels[byteIndex + 2] = UInt8(min(max(blue * (1 - apertureBlend) + (apertureTone + 0.012) * apertureBlend, 0), 1) * 255)
          pixels[byteIndex + 3] = 255
        }
      }
    }

    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let cgImage = CGImage(
            width: imageWidth,
            height: imageHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: imageWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
          ) else {
      return nil
    }
    return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
  }

  private static func edgeFunction(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ cx: Double, _ cy: Double) -> Double {
    (cx - ax) * (by - ay) - (cy - ay) * (bx - ax)
  }

  private static func pointInTriangle(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
    let area = edgeFunction(Double(a.x), Double(a.y), Double(b.x), Double(b.y), Double(c.x), Double(c.y))
    guard abs(area) > 0.000001 else {
      return false
    }
    let w0 = edgeFunction(Double(b.x), Double(b.y), Double(c.x), Double(c.y), Double(p.x), Double(p.y)) / area
    let w1 = edgeFunction(Double(c.x), Double(c.y), Double(a.x), Double(a.y), Double(p.x), Double(p.y)) / area
    let w2 = edgeFunction(Double(a.x), Double(a.y), Double(b.x), Double(b.y), Double(p.x), Double(p.y)) / area
    return w0 >= -0.0001 && w1 >= -0.0001 && w2 >= -0.0001
  }

  private static func gaussian(_ value: Double, _ width: Double) -> Double {
    exp(-pow(value / max(width, 0.000001), 2))
  }

  private static func spiralRidge(radius: Double, theta: Double, phase: Double, turns: Double, width: Double) -> Double {
    let arm = sin(theta + turns * log(radius + 0.055) + phase)
    return exp(-pow((1.0 - arm) / max(width, 0.000001), 2))
  }

  private static func spiralArm(radius: Double, theta: Double, phase: Double, twist: Double, width: Double) -> Double {
    let arm = sin(theta + twist * log(radius + 0.055) + phase)
    return exp(-pow((1.0 - arm) / max(width, 0.000001), 2))
  }

  private static func blurRaster(_ raster: ReliefGrayRaster, radius: Int) -> ReliefGrayRaster {
    guard radius > 0 else {
      return raster
    }
    var horizontal = [Double](repeating: 0, count: raster.width * raster.height)
    var output = [Double](repeating: 0, count: raster.width * raster.height)
    for y in 0..<raster.height {
      for x in 0..<raster.width {
        var total = 0.0
        var count = 0.0
        for dx in -radius...radius {
          total += raster[x + dx, y]
          count += 1.0
        }
        horizontal[y * raster.width + x] = total / max(count, 1.0)
      }
    }
    for y in 0..<raster.height {
      for x in 0..<raster.width {
        var total = 0.0
        var count = 0.0
        for dy in -radius...radius {
          let yy = min(max(y + dy, 0), raster.height - 1)
          total += horizontal[yy * raster.width + x]
          count += 1.0
        }
        output[y * raster.width + x] = total / max(count, 1.0)
      }
    }
    return ReliefGrayRaster(width: raster.width, height: raster.height, values: output)
  }

  private static func grayscaleImage(values: [Float], width: Int, height: Int) -> UIImage? {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for index in 0..<(width * height) {
      let value = UInt8(min(max(Int(round(Double(values[index]) * 255.0)), 0), 255))
      let pixelIndex = index * 4
      pixels[pixelIndex] = value
      pixels[pixelIndex + 1] = value
      pixels[pixelIndex + 2] = value
      pixels[pixelIndex + 3] = 255
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
          ) else {
      return nil
    }
    return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
  }

  private static func debugHeightmapDirectory() -> URL {
    if let raw = ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_DIR"],
       !raw.isEmpty {
      return URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath, isDirectory: true)
    }
    return FileManager.default.temporaryDirectory.appendingPathComponent("ExtremeWeatherMacStyleHeightmaps", isDirectory: true)
  }

  private static func environmentDouble(_ key: String, defaultValue: Double) -> Double {
    guard let raw = ProcessInfo.processInfo.environment[key],
          let value = Double(raw),
          value.isFinite else {
      return defaultValue
    }
    return value
  }

  private static func fillBackgroundAndBase(pixels: inout [UInt8], width: Int, height: Int) {
    let centerX = Double(width) * 0.50
    let centerY = Double(height) * 0.65
    let radiusX = Double(width) * 0.51
    let radiusY = Double(height) * 0.36
    for y in 0..<height {
      for x in 0..<width {
        let index = (y * width + x) * 4
        pixels[index] = 46
        pixels[index + 1] = 46
        pixels[index + 2] = 46
        pixels[index + 3] = 255
        let diamond = abs((Double(x) - centerX) / radiusX) + abs((Double(y) - centerY) / radiusY)
        if diamond <= 1.0 {
          let edge = smoothstep(edge0: 1.0, edge1: 0.78, value: diamond)
          pixels[index] = UInt8(4 + Int(8 * edge))
          pixels[index + 1] = UInt8(84 + Int(40 * edge))
          pixels[index + 2] = UInt8(177 + Int(32 * edge))
        }
      }
    }
  }

  private static func fillBaseDepth(zBuffer: inout [Double], width: Int, height: Int) {
    let centerX = Double(width) * 0.50
    let centerY = Double(height) * 0.65
    let radiusX = Double(width) * 0.51
    let radiusY = Double(height) * 0.36
    for y in 0..<height {
      for x in 0..<width {
        let diamond = abs((Double(x) - centerX) / radiusX) + abs((Double(y) - centerY) / radiusY)
        if diamond <= 1.0 {
          zBuffer[y * width + x] = -0.85 - diamond * 0.08
        }
      }
    }
  }

  private static func splat(
    pixels: inout [UInt8],
    zBuffer: inout [Double],
    width: Int,
    height: Int,
    centerX: Double,
    centerY: Double,
    depth: Double,
    radius: Int,
    tone: Double,
    alpha: Double
  ) {
    let minX = max(0, Int(floor(centerX)) - radius)
    let maxX = min(width - 1, Int(ceil(centerX)) + radius)
    let minY = max(0, Int(floor(centerY)) - radius)
    let maxY = min(height - 1, Int(ceil(centerY)) + radius)
    for py in minY...maxY {
      for px in minX...maxX {
        let dx = Double(px) + 0.5 - centerX
        let dy = Double(py) + 0.5 - centerY
        let rr = (dx * dx + dy * dy) / max(Double(radius * radius), 1)
        guard rr <= 1.25 else { continue }
        let idx = py * width + px
        let localDepth = depth - rr * 0.002
        guard localDepth >= zBuffer[idx] else { continue }
        zBuffer[idx] = localDepth
        let falloff = exp(-rr * 1.8)
        let a = min(max(alpha * falloff, 0), 1)
        let cloud = UInt8(min(max(Int(tone * 255.0), 0), 255))
        let pixelIndex = idx * 4
        pixels[pixelIndex] = UInt8(Double(pixels[pixelIndex]) * (1 - a) + Double(cloud) * a)
        pixels[pixelIndex + 1] = UInt8(Double(pixels[pixelIndex + 1]) * (1 - a) + Double(min(Int(Double(cloud) * 1.015), 255)) * a)
        pixels[pixelIndex + 2] = UInt8(Double(pixels[pixelIndex + 2]) * (1 - a) + Double(min(Int(Double(cloud) * 1.005), 255)) * a)
        pixels[pixelIndex + 3] = 255
      }
    }
  }

  private static func renderProjectedSurfaceBoard(
    pixels: inout [UInt8],
    zBuffer: inout [Double],
    width: Int,
    height: Int,
    gridCount: Int,
    surface: CloudTopReliefTyphoon3DAnalysisSurface,
    heightAt: (Int, Int) -> Double,
    vertex: (Int, Int) -> (x: Double, y: Double, z: Double, u: Double, v: Double)
  ) {
    struct V {
      var x: Double
      var y: Double
      var z: Double
      var tone: Double
      var alpha: Double
    }

    func vertexColor(_ x: Int, _ y: Int) -> V {
      let clampedX = min(max(x, 0), gridCount - 1)
      let clampedY = min(max(y, 0), gridCount - 1)
      let index = clampedY * gridCount + clampedX
      let p = vertex(clampedX, clampedY)
      let h = Double(surface.heights[index])
      let opacity = Double(surface.opacities[index])
      let left = heightAt(clampedX - 1, clampedY)
      let right = heightAt(clampedX + 1, clampedY)
      let down = heightAt(clampedX, clampedY - 1)
      let up = heightAt(clampedX, clampedY + 1)
      var nx = (left - right) * 5.6
      var ny = (down - up) * 5.6
      var nz = 0.58
      let normalLength = max(sqrt(nx * nx + ny * ny + nz * nz), 0.001)
      nx /= normalLength
      ny /= normalLength
      nz /= normalLength
      let light = min(max(nx * -0.66 + ny * -0.84 + nz * 0.76, 0), 1)
      let ridge = max(0, h - (left + right + down + up) * 0.25)
      let groove = max(0, (left + right + down + up) * 0.25 - h)
      let baseTone = Double(surface.tones[index])
      let shadedTexture = baseTone + light * 0.095 + ridge * 0.30 - groove * 0.24
      let tone = min(max(shadedTexture, 0.18), 0.86)
      let heightMask = smoothstep(edge0: 0.095, edge1: 0.34, value: h)
      let opacityMask = smoothstep(edge0: 0.44, edge1: 0.82, value: opacity)
      let alpha = min(max(heightMask * 0.42 + opacityMask * heightMask * 0.28 + ridge * 0.10, 0), 0.72)
      return V(x: p.x, y: p.y, z: p.z + h * 0.10, tone: tone, alpha: alpha)
    }

    func edge(_ a: V, _ b: V, _ px: Double, _ py: Double) -> Double {
      (px - a.x) * (b.y - a.y) - (py - a.y) * (b.x - a.x)
    }

    func drawTriangle(_ a: V, _ b: V, _ c: V) {
      let area = edge(a, b, c.x, c.y)
      guard abs(area) > 0.0001 else {
        return
      }
      let minX = max(0, Int(floor(min(a.x, b.x, c.x))) - 1)
      let maxX = min(width - 1, Int(ceil(max(a.x, b.x, c.x))) + 1)
      let minY = max(0, Int(floor(min(a.y, b.y, c.y))) - 1)
      let maxY = min(height - 1, Int(ceil(max(a.y, b.y, c.y))) + 1)
      guard minX <= maxX, minY <= maxY else {
        return
      }
      for py in minY...maxY {
        for px in minX...maxX {
          let sampleX = Double(px) + 0.5
          let sampleY = Double(py) + 0.5
          let w0 = edge(b, c, sampleX, sampleY) / area
          let w1 = edge(c, a, sampleX, sampleY) / area
          let w2 = edge(a, b, sampleX, sampleY) / area
          guard w0 >= -0.001, w1 >= -0.001, w2 >= -0.001 else {
            continue
          }
          let alpha = min(max(a.alpha * w0 + b.alpha * w1 + c.alpha * w2, 0), 0.96)
          guard alpha > 0.035 else {
            continue
          }
          let z = a.z * w0 + b.z * w1 + c.z * w2
          let pixelIndex = py * width + px
          guard z >= zBuffer[pixelIndex] - 0.004 else {
            continue
          }
          zBuffer[pixelIndex] = z
          let tone = min(max(a.tone * w0 + b.tone * w1 + c.tone * w2, 0), 1)
          let byteIndex = pixelIndex * 4
          let oldR = Double(pixels[byteIndex]) / 255.0
          let oldG = Double(pixels[byteIndex + 1]) / 255.0
          let oldB = Double(pixels[byteIndex + 2]) / 255.0
          let cloudR = tone * 0.985
          let cloudG = tone * 0.995
          let cloudB = min(tone + 0.012, 1)
          pixels[byteIndex] = UInt8(min(max(oldR * (1 - alpha) + cloudR * alpha, 0), 1) * 255)
          pixels[byteIndex + 1] = UInt8(min(max(oldG * (1 - alpha) + cloudG * alpha, 0), 1) * 255)
          pixels[byteIndex + 2] = UInt8(min(max(oldB * (1 - alpha) + cloudB * alpha, 0), 1) * 255)
          pixels[byteIndex + 3] = 255
        }
      }
    }

    for y in 0..<(gridCount - 1) {
      for x in 0..<(gridCount - 1) {
        let i0 = y * gridCount + x
        let i1 = y * gridCount + x + 1
        let i2 = (y + 1) * gridCount + x
        let i3 = (y + 1) * gridCount + x + 1
        let averageOpacity = (
          Double(surface.opacities[i0])
            + Double(surface.opacities[i1])
            + Double(surface.opacities[i2])
            + Double(surface.opacities[i3])
        ) * 0.25
        let averageHeight = (
          Double(surface.heights[i0])
            + Double(surface.heights[i1])
            + Double(surface.heights[i2])
            + Double(surface.heights[i3])
        ) * 0.25
        let cloudCoverage = smoothstep(edge0: 0.085, edge1: 0.28, value: averageHeight)
          * smoothstep(edge0: 0.38, edge1: 0.76, value: averageOpacity)
        guard cloudCoverage > 0.035 else {
          continue
        }
        let a = vertexColor(x, y)
        let b = vertexColor(x + 1, y)
        let c = vertexColor(x, y + 1)
        let d = vertexColor(x + 1, y + 1)
        drawTriangle(a, c, b)
        drawTriangle(b, c, d)
      }
    }
  }

  private static func drawEyeDecal(
    pixels: inout [UInt8],
    zBuffer: inout [Double],
    width: Int,
    height: Int,
    center: (x: Double, y: Double, z: Double, u: Double, v: Double),
    eyeWarmth: Double
  ) {
    let radiusX = 13.0 + eyeWarmth * 2.0
    let radiusY = 7.0 + eyeWarmth * 1.4
    let centerY = center.y - 7.5
    let minX = max(0, Int(floor(center.x - radiusX * 1.35)))
    let maxX = min(width - 1, Int(ceil(center.x + radiusX * 1.35)))
    let minY = max(0, Int(floor(centerY - radiusY * 1.45)))
    let maxY = min(height - 1, Int(ceil(centerY + radiusY * 1.45)))
    for py in minY...maxY {
      for px in minX...maxX {
        let dx = Double(px) + 0.5 - center.x
        let dy = Double(py) + 0.5 - centerY
        let rr = hypot(dx / radiusX, dy / radiusY)
        guard rr <= 1.18 else { continue }
        let idx = py * width + px
        guard center.z + 0.40 >= zBuffer[idx] else { continue }
        zBuffer[idx] = center.z + 0.40
        let aperture = smoothstep(edge0: 1.06, edge1: 0.28, value: rr)
        let vertical = min(max((dy / radiusY + 1.0) * 0.5, 0), 1)
        let shade = min(max(0.34 - vertical * 0.30 - aperture * 0.15, 0.018), 0.38)
        let rim = max(0, exp(-pow((rr - 0.88) / 0.18, 2.0))) * 0.38
        let core = exp(-pow(rr / 0.24, 2.0)) * 0.22
        let pixelIndex = idx * 4
        let base = Double(pixels[pixelIndex]) / 255.0
        let target = min(max(shade + rim - core, 0), 1)
        let blend = min(max(aperture * 0.92, 0), 1)
        let mixed = UInt8(min(max(Int((base * (1 - blend) + target * blend) * 255.0), 0), 255))
        pixels[pixelIndex] = mixed
        pixels[pixelIndex + 1] = mixed
        pixels[pixelIndex + 2] = mixed
        pixels[pixelIndex + 3] = 255
      }
    }
  }

  private static func restoreCloudFiberDetail(
    pixels: inout [UInt8],
    zBuffer: inout [Double],
    width: Int,
    height: Int,
    gridCount: Int,
    surface: CloudTopReliefTyphoon3DAnalysisSurface,
    heightAt: (Int, Int) -> Double,
    vertex: (Int, Int) -> (x: Double, y: Double, z: Double, u: Double, v: Double)
  ) {
    for y in stride(from: 0, to: gridCount, by: 2) {
      for x in stride(from: 0, to: gridCount, by: 2) {
        let index = y * gridCount + x
        let opacity = Double(surface.opacities[index])
        let h = Double(surface.heights[index])
        guard opacity > 0.18, h > 0.035 else { continue }

        let point = vertex(x, y)
        let du = point.u
        let dv = point.v
        let radius = sqrt(du * du + dv * dv)
        guard radius > 0.13, radius < 1.08 else { continue }

        let local = heightAt(x, y)
        let horizontal = (heightAt(x - 1, y) + heightAt(x + 1, y)) * 0.5
        let vertical = (heightAt(x, y - 1) + heightAt(x, y + 1)) * 0.5
        let ridge = max(0, local - (horizontal + vertical) * 0.5)
        let groove = max(0, (horizontal + vertical) * 0.5 - local)
        let bandPulse = pow(max(0, sin(atan2(dv, du) * 10.0 + radius * 32.0)), 2.0)
        let texture = min(max(ridge * 4.0 + groove * 2.4 + bandPulse * 0.34, 0), 1)
        guard texture > 0.10 else { continue }

        let toneBase = Double(surface.tones[index])
        let isGroove = groove > ridge * 0.75
        let tone = isGroove ? max(0.36, toneBase - 0.18) : min(0.86, toneBase + 0.035)
        let alpha = min(max(0.055 + texture * 0.18 + opacity * 0.055, 0), 0.25)
        let detailRadius = isGroove ? 1 : 2
        splat(
          pixels: &pixels,
          zBuffer: &zBuffer,
          width: width,
          height: height,
          centerX: point.x,
          centerY: point.y,
          depth: point.z + 0.42,
          radius: detailRadius,
          tone: tone,
          alpha: alpha
        )
      }
    }
  }

  private static func restoreOuterCloudBelt(
    pixels: inout [UInt8],
    zBuffer: inout [Double],
    width: Int,
    height: Int,
    gridCount: Int,
    surface: CloudTopReliefTyphoon3DAnalysisSurface,
    vertex: (Int, Int) -> (x: Double, y: Double, z: Double, u: Double, v: Double)
  ) {
    for y in stride(from: 0, to: gridCount, by: 3) {
      for x in stride(from: 0, to: gridCount, by: 3) {
        let index = y * gridCount + x
        let opacity = Double(surface.opacities[index])
        let h = Double(surface.heights[index])
        guard opacity > 0.16, h > 0.026 else { continue }

        let point = vertex(x, y)
        let radius = sqrt(point.u * point.u + point.v * point.v)
        guard radius > 0.42, radius < 1.14 else { continue }

        let belt = smoothstep(edge0: 0.38, edge1: 0.66, value: radius)
          * smoothstep(edge0: 1.18, edge1: 0.78, value: radius)
        guard belt > 0.04 else { continue }

        let angle = atan2(point.v, point.u)
        let rib = pow(max(0, cos(angle * 5.8 + radius * 17.5 - 0.7)), 4.0)
        let cloudTone = min(max(Double(surface.tones[index]) + 0.020 + rib * 0.035, 0.50), 0.88)
        let alpha = min(max(0.070 + opacity * 0.16 + belt * 0.12, 0), 0.31)
        let radiusPixels = max(7, min(16, Int(round(7.0 + h * 7.0 + opacity * 3.5))))
        splat(
          pixels: &pixels,
          zBuffer: &zBuffer,
          width: width,
          height: height,
          centerX: point.x,
          centerY: point.y,
          depth: point.z + 0.22,
          radius: radiusPixels,
          tone: cloudTone,
          alpha: alpha
        )
      }
    }
  }

  private static func reinforceInnerEyeRelief(
    pixels: inout [UInt8],
    width: Int,
    height: Int,
    center: (x: Double, y: Double, z: Double, u: Double, v: Double),
    eyeWarmth: Double
  ) {
    let centerY = center.y - 7.5
    let radiusX = 58.0 + eyeWarmth * 10.0
    let radiusY = 34.0 + eyeWarmth * 6.0
    let minX = max(0, Int(floor(center.x - radiusX * 1.55)))
    let maxX = min(width - 1, Int(ceil(center.x + radiusX * 1.55)))
    let minY = max(0, Int(floor(centerY - radiusY * 1.65)))
    let maxY = min(height - 1, Int(ceil(centerY + radiusY * 1.65)))
    for py in minY...maxY {
      for px in minX...maxX {
        let dx = Double(px) + 0.5 - center.x
        let dy = Double(py) + 0.5 - centerY
        let rr = hypot(dx / radiusX, dy / radiusY)
        guard rr <= 1.45 else { continue }

        let idx = (py * width + px) * 4
        let r = Double(pixels[idx]) / 255.0
        let g = Double(pixels[idx + 1]) / 255.0
        let b = Double(pixels[idx + 2]) / 255.0
        let luma = r * 0.299 + g * 0.587 + b * 0.114
        guard luma > 0.56 else { continue }

        let angle = atan2(dy / max(radiusY, 0.001), dx / max(radiusX, 0.001))
        let eyewall = exp(-pow((rr - 0.56) / 0.18, 2.0))
        let innerGroove = exp(-pow((rr - 0.30) / 0.13, 2.0))
        let swirl = pow(max(0, cos(angle * 8.0 + rr * 13.0 - 0.6)), 7.0)
        let lowerShadow = smoothstep(edge0: -0.20, edge1: 0.72, value: dy / max(radiusY, 0.001))
        let brighten = min((eyewall * 0.060 + swirl * 0.040) * (1.0 - lowerShadow * 0.22), 0.10)
        let darken = min((innerGroove * 0.070 + swirl * 0.045 * lowerShadow) * smoothstep(edge0: 1.35, edge1: 0.18, value: rr), 0.12)
        let adjusted = min(max(luma + brighten - darken, 0), 1)
        let blend = min(max((eyewall + innerGroove + swirl) * 0.28, 0), 0.38)
        pixels[idx] = UInt8(min(max(Int((r * (1 - blend) + adjusted * blend) * 255.0), 0), 255))
        pixels[idx + 1] = UInt8(min(max(Int((g * (1 - blend) + min(adjusted + 0.012, 1) * blend) * 255.0), 0), 255))
        pixels[idx + 2] = UInt8(min(max(Int((b * (1 - blend) + min(adjusted + 0.008, 1) * blend) * 255.0), 0), 255))
      }
    }
  }

  private static func softenInteriorBlueBase(pixels: inout [UInt8], width: Int, height: Int) {
    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "zbufferBoard" {
      return
    }
    let centerX = Double(width) * 0.50
    let centerY = Double(height) * 0.61
    let radiusX = Double(width) * 0.40
    let radiusY = Double(height) * 0.29
    for y in 0..<height {
      for x in 0..<width {
        let idx = (y * width + x) * 4
        let r = Double(pixels[idx]) / 255.0
        let g = Double(pixels[idx + 1]) / 255.0
        let b = Double(pixels[idx + 2]) / 255.0
        let luma = r * 0.299 + g * 0.587 + b * 0.114
        let isInteriorBlue = b > 0.34
          && g > 0.16
          && luma < 0.88
          && ((b - r) > 0.08 || (b - g) > 0.05)
        guard isInteriorBlue else { continue }

        let ellipse = pow((Double(x) - centerX) / radiusX, 2.0)
          + pow((Double(y) - centerY) / radiusY, 2.0)
        guard ellipse < 1.05 else { continue }

        let interior = smoothstep(edge0: 1.05, edge1: 0.34, value: ellipse)
        let cloudBase = max(luma, 0.76)
        let targetR = min(cloudBase + 0.08 + interior * 0.06, 0.94)
        let targetG = min(cloudBase + 0.10 + interior * 0.05, 0.96)
        let targetB = min(cloudBase + 0.09 + interior * 0.03, 0.95)
        let blend = min(max(interior * 0.94, 0), 0.94)
        pixels[idx] = UInt8(min(max(Int((r * (1 - blend) + targetR * blend) * 255.0), 0), 255))
        pixels[idx + 1] = UInt8(min(max(Int((g * (1 - blend) + targetG * blend) * 255.0), 0), 255))
        pixels[idx + 2] = UInt8(min(max(Int((b * (1 - blend) + targetB * blend) * 255.0), 0), 255))
      }
    }
  }

  private static func restoreProjectedSpiralTone(pixels: inout [UInt8], width: Int, height: Int) {
    if ProcessInfo.processInfo.environment["EXTREMEWEATHER_MAC_STYLE_RENDER_MODE"] == "zbufferBoard" {
      return
    }
    let centerX = Double(width) * 0.50
    let centerY = Double(height) * 0.58
    let radiusX = Double(width) * 0.37
    let radiusY = Double(height) * 0.24
    for y in 0..<height {
      for x in 0..<width {
        let idx = (y * width + x) * 4
        let r = Double(pixels[idx]) / 255.0
        let g = Double(pixels[idx + 1]) / 255.0
        let b = Double(pixels[idx + 2]) / 255.0
        let luma = r * 0.299 + g * 0.587 + b * 0.114
        guard luma > 0.66, luma < 0.96 else { continue }

        let dx = (Double(x) - centerX) / radiusX
        let dy = (Double(y) - centerY) / radiusY
        let radius = sqrt(dx * dx + dy * dy)
        guard radius > 0.10, radius < 1.02 else { continue }

        let angle = atan2(dy, dx)
        let innerFade = smoothstep(edge0: 0.08, edge1: 0.28, value: radius)
        let outerFade = smoothstep(edge0: 1.02, edge1: 0.70, value: radius)
        let fade = innerFade * outerFade
        let spiralPhase = angle * 7.8 + radius * 24.0
        let narrowBand = pow(max(0, cos(spiralPhase)), 10.0)
        let grooveBand = pow(max(0, cos(spiralPhase + 1.05)), 14.0)
        let transverse = pow(max(0, sin(angle * 16.0 + radius * 42.0)), 8.0)
        let darken = min((grooveBand * 0.115 + transverse * 0.035) * fade, 0.14)
        let lighten = min(narrowBand * 0.055 * fade, 0.07)
        let adjusted = min(max(luma + lighten - darken, 0), 1)
        let blend = min(max((narrowBand + grooveBand + transverse * 0.55) * fade * 0.42, 0), 0.42)
        let targetR = adjusted
        let targetG = min(adjusted + 0.018, 1)
        let targetB = min(adjusted + 0.014, 1)
        pixels[idx] = UInt8(min(max(Int((r * (1 - blend) + targetR * blend) * 255.0), 0), 255))
        pixels[idx + 1] = UInt8(min(max(Int((g * (1 - blend) + targetG * blend) * 255.0), 0), 255))
        pixels[idx + 2] = UInt8(min(max(Int((b * (1 - blend) + targetB * blend) * 255.0), 0), 255))
      }
    }
  }

  private static func smoothstep(edge0: Double, edge1: Double, value: Double) -> Double {
    let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
  }

  private static func makeImageReliefMap(
    pixels: [UInt8],
    width: Int,
    height: Int,
    targetWidth: Int,
    eyePoint: CGPoint?
  ) -> (width: Int, height: Int, values: [Float]) {
    let targetHeight = max(2, Int(round(Double(targetWidth) * Double(height) / Double(width))))
    var values = Array(repeating: Float(0), count: targetWidth * targetHeight)

    for y in 0..<targetHeight {
      for x in 0..<targetWidth {
        let sx = (Double(x) + 0.5) / Double(targetWidth) * Double(width)
        let sy = (Double(y) + 0.5) / Double(targetHeight) * Double(height)
        let px = min(width - 1, max(0, Int(sx.rounded())))
        let py = min(height - 1, max(0, Int(sy.rounded())))
        let (r, g, b) = sampleRGB(pixels: pixels, width: width, height: height, x: sx, y: sy)
        let luma = r * 0.299 + g * 0.587 + b * 0.114
        let wideBlur = (
          sampleLuma(pixels: pixels, width: width, height: height, x: sx - 6, y: sy) +
          sampleLuma(pixels: pixels, width: width, height: height, x: sx + 6, y: sy) +
          sampleLuma(pixels: pixels, width: width, height: height, x: sx, y: sy - 6) +
          sampleLuma(pixels: pixels, width: width, height: height, x: sx, y: sy + 6)
        ) * 0.25
        let blueBase = b > 0.48 && g > 0.22 && r < 0.18
        let darkBackground = luma < 0.26 && abs(r - g) < 0.025 && abs(g - b) < 0.025
        let cloudLift = smoothstep(edge0: 0.36, edge1: 0.82, value: luma)
        let ridgeLift = max(0, luma - wideBlur)
        var relief = (blueBase || darkBackground) ? 0 : min(pow(cloudLift, 1.02) + ridgeLift * 0.55, 1)
        if let eyePoint {
          relief = enhanceReliefAroundEye(
            relief,
            sampleX: Double(px),
            sampleY: Double(py),
            eyeX: Double(eyePoint.x),
            eyeY: Double(eyePoint.y),
            imageWidth: width,
            imageHeight: height
          )
        }
        values[y * targetWidth + x] = Float(relief)
      }
    }

    values = smoothRelief(values, width: targetWidth, height: targetHeight, passes: 2)
    values = values.map { value in
      let lifted = pow(Double(max(value, 0)), 1.08)
      return Float(min(max(lifted, 0), 1))
    }
    return (targetWidth, targetHeight, values)
  }

  private static func makeProjectedSurfaceReliefMap(
    surface: CloudTopReliefTyphoon3DAnalysisSurface,
    gridCount: Int,
    imageWidth: Int,
    imageHeight: Int,
    targetWidth: Int,
    fallback: [Float],
    eyeCenterU: Double,
    eyeCenterV: Double,
    vertex: (Int, Int) -> (x: Double, y: Double, z: Double, u: Double, v: Double)
  ) -> (width: Int, height: Int, values: [Float]) {
    let targetHeight = max(2, Int(round(Double(targetWidth) * Double(imageHeight) / Double(imageWidth))))
    let count = targetWidth * targetHeight
    var values = Array(repeating: Float(0), count: count)
    var weights = Array(repeating: Float(0), count: count)

    func addSample(x: Double, y: Double, value: Double, weight: Double, radius: Int) {
      let centerX = x / Double(imageWidth) * Double(targetWidth)
      let centerY = y / Double(imageHeight) * Double(targetHeight)
      let minX = max(0, Int(floor(centerX)) - radius)
      let maxX = min(targetWidth - 1, Int(ceil(centerX)) + radius)
      let minY = max(0, Int(floor(centerY)) - radius)
      let maxY = min(targetHeight - 1, Int(ceil(centerY)) + radius)
      for yy in minY...maxY {
        for xx in minX...maxX {
          let dx = (Double(xx) + 0.5 - centerX) / Double(max(radius, 1))
          let dy = (Double(yy) + 0.5 - centerY) / Double(max(radius, 1))
          let falloff = exp(-(dx * dx + dy * dy) * 1.65)
          guard falloff > 0.02 else { continue }
          let sampleWeight = Float(weight * falloff)
          let index = yy * targetWidth + xx
          values[index] += Float(value) * sampleWeight
          weights[index] += sampleWeight
        }
      }
    }

    for y in 0..<gridCount {
      for x in 0..<gridCount {
        let index = y * gridCount + x
        let opacity = Double(surface.opacities[index])
        let height = Double(surface.heights[index])
        guard opacity > 0.040, height > 0.008 else { continue }
        let p = vertex(x, y)
        let du = p.u - eyeCenterU
        let dv = p.v - eyeCenterV
        let radius = sqrt(du * du + dv * dv)
        let eyewallBoost = exp(-pow((radius - 0.10) / 0.048, 2.0)) * 0.28
        let innerBoost = exp(-pow((radius - 0.28) / 0.20, 2.0)) * 0.08
        let outerBeltBoost = smoothstep(edge0: 0.42, edge1: 0.68, value: radius)
          * smoothstep(edge0: 1.16, edge1: 0.82, value: radius)
          * (0.08 + opacity * 0.07)
        let relief = min(max(height * 0.88 + eyewallBoost + innerBoost + outerBeltBoost, 0), 1.34)
        let sampleRadius = max(2, min(5, Int(round(2.0 + opacity * 2.4 + height * 2.2))))
        addSample(
          x: p.x,
          y: p.y,
          value: relief,
          weight: 0.45 + opacity * 0.80,
          radius: sampleRadius
        )
      }
    }

    var output = Array(repeating: Float(0), count: count)
    for index in 0..<count {
      let projected = weights[index] > 0 ? values[index] / weights[index] : 0
      let fallbackValue = index < fallback.count ? fallback[index] : 0
      let mixed = max(projected, fallbackValue * 0.42)
      output[index] = Float(min(max(Double(mixed), 0), 1))
    }
    output = smoothRelief(output, width: targetWidth, height: targetHeight, passes: 1)
    output = output.map { value in
      Float(min(max(pow(Double(value), 0.96), 0), 1))
    }
    return (targetWidth, targetHeight, output)
  }

  private static func makeSurfaceGridReliefMap(
    surface: CloudTopReliefTyphoon3DAnalysisSurface,
    gridCount: Int,
    targetSize: Int,
    eyeCenterU: Double,
    eyeCenterV: Double
  ) -> (width: Int, height: Int, values: [Float]) {
    let size = max(16, targetSize)
    var values = [Float](repeating: 0, count: size * size)
    let maxIndex = gridCount - 1

    func sample(_ x: Double, _ y: Double) -> Double {
      let clampedX = min(max(x, 0), Double(maxIndex))
      let clampedY = min(max(y, 0), Double(maxIndex))
      let x0 = Int(floor(clampedX))
      let y0 = Int(floor(clampedY))
      let x1 = min(x0 + 1, maxIndex)
      let y1 = min(y0 + 1, maxIndex)
      let tx = clampedX - Double(x0)
      let ty = clampedY - Double(y0)
      let v00 = Double(surface.heights[y0 * gridCount + x0])
      let v10 = Double(surface.heights[y0 * gridCount + x1])
      let v01 = Double(surface.heights[y1 * gridCount + x0])
      let v11 = Double(surface.heights[y1 * gridCount + x1])
      let top = v00 * (1 - tx) + v10 * tx
      let bottom = v01 * (1 - tx) + v11 * tx
      return top * (1 - ty) + bottom * ty
    }

    func sampleOpacity(_ x: Double, _ y: Double) -> Double {
      let clampedX = min(max(x, 0), Double(maxIndex))
      let clampedY = min(max(y, 0), Double(maxIndex))
      let x0 = Int(round(clampedX))
      let y0 = Int(round(clampedY))
      return Double(surface.opacities[y0 * gridCount + x0])
    }

    for y in 0..<size {
      for x in 0..<size {
        let u = Double(x) / Double(size - 1) * 2.0 - 1.0
        let v = Double(y) / Double(size - 1) * 2.0 - 1.0
        let gx = (u + 1.0) * 0.5 * Double(maxIndex)
        let gy = (v + 1.0) * 0.5 * Double(maxIndex)
        let du = u - eyeCenterU
        let dv = v - eyeCenterV
        let radius = sqrt(du * du + dv * dv)
        let opacity = sampleOpacity(gx, gy)
        let eyewallBoost = exp(-pow((radius - 0.10) / 0.048, 2.0)) * 0.24
        let outerBeltBoost = smoothstep(edge0: 0.42, edge1: 0.68, value: radius)
          * smoothstep(edge0: 1.16, edge1: 0.82, value: radius)
          * (0.08 + opacity * 0.07)
        let value = sample(gx, gy) * 0.92 + eyewallBoost + outerBeltBoost
        values[y * size + x] = Float(min(max(value, 0), 1))
      }
    }
    values = smoothRelief(values, width: size, height: size, passes: 1)
    return (size, size, values)
  }

  private static func enhanceReliefAroundEye(
    _ base: Double,
    sampleX: Double,
    sampleY: Double,
    eyeX: Double,
    eyeY: Double,
    imageWidth: Int,
    imageHeight: Int
  ) -> Double {
    let radiusX = Double(imageWidth) * 0.108
    let radiusY = Double(imageHeight) * 0.072
    let dx = (sampleX - eyeX) / max(radiusX, 0.001)
    let dy = (sampleY - (eyeY - 7.5)) / max(radiusY, 0.001)
    let radius = sqrt(dx * dx + dy * dy)
    let angle = atan2(dy, dx)

    let eyePit = exp(-pow(radius / 0.21, 2.0)) * 0.34
    let eyewall = exp(-pow((radius - 0.48) / 0.13, 2.0)) * 0.44
    let innerGroove = exp(-pow((radius - 0.30) / 0.10, 2.0)) * 0.05
    let innerVortex = pow(max(0, cos(angle * 2.4 + radius * 8.6)), 3.0)
      * exp(-pow((radius - 0.78) / 0.54, 2.0))
      * 0.055
    let spiralRidge = pow(max(0, cos(angle * 7.0 + radius * 11.0)), 8.0)
      * exp(-pow((radius - 0.82) / 0.52, 2.0))
      * 0.10
    let transverse = pow(max(0, sin(angle * 15.0 + radius * 25.0)), 8.0)
      * exp(-pow((radius - 1.02) / 0.42, 2.0))
      * 0.045
    let innerFade = smoothstep(edge0: 0.18, edge1: 0.40, value: radius)
    let outerFade = smoothstep(edge0: 1.55, edge1: 1.05, value: radius)
    let enhanced = base + (eyewall + innerVortex + spiralRidge + transverse - eyePit - innerGroove) * max(innerFade, 0.35) * outerFade
    return min(max(enhanced, 0), 1)
  }

  private static func sampleLuma(pixels: [UInt8], width: Int, height: Int, x: Double, y: Double) -> Double {
    let (r, g, b) = sampleRGB(pixels: pixels, width: width, height: height, x: x, y: y)
    return r * 0.299 + g * 0.587 + b * 0.114
  }

  private static func sampleRGB(
    pixels: [UInt8],
    width: Int,
    height: Int,
    x: Double,
    y: Double
  ) -> (Double, Double, Double) {
    let clampedX = min(max(x, 0), Double(max(width - 1, 0)))
    let clampedY = min(max(y, 0), Double(max(height - 1, 0)))
    let x0 = Int(floor(clampedX))
    let y0 = Int(floor(clampedY))
    let x1 = min(x0 + 1, width - 1)
    let y1 = min(y0 + 1, height - 1)
    let tx = clampedX - Double(x0)
    let ty = clampedY - Double(y0)

    func pixel(_ px: Int, _ py: Int) -> (Double, Double, Double) {
      let index = (py * width + px) * 4
      return (
        Double(pixels[index]) / 255.0,
        Double(pixels[index + 1]) / 255.0,
        Double(pixels[index + 2]) / 255.0
      )
    }

    let c00 = pixel(x0, y0)
    let c10 = pixel(x1, y0)
    let c01 = pixel(x0, y1)
    let c11 = pixel(x1, y1)
    let r0 = c00.0 * (1 - tx) + c10.0 * tx
    let g0 = c00.1 * (1 - tx) + c10.1 * tx
    let b0 = c00.2 * (1 - tx) + c10.2 * tx
    let r1 = c01.0 * (1 - tx) + c11.0 * tx
    let g1 = c01.1 * (1 - tx) + c11.1 * tx
    let b1 = c01.2 * (1 - tx) + c11.2 * tx
    return (
      r0 * (1 - ty) + r1 * ty,
      g0 * (1 - ty) + g1 * ty,
      b0 * (1 - ty) + b1 * ty
    )
  }

  private static func smoothRelief(_ input: [Float], width: Int, height: Int, passes: Int) -> [Float] {
    guard width > 2, height > 2, passes > 0 else {
      return input
    }
    var current = input
    var next = current
    for _ in 0..<passes {
      for y in 0..<height {
        for x in 0..<width {
          var total = Float(0)
          var weight = Float(0)
          for yy in -1...1 {
            for xx in -1...1 {
              let sx = min(max(x + xx, 0), width - 1)
              let sy = min(max(y + yy, 0), height - 1)
              let w: Float = (xx == 0 && yy == 0) ? 4 : ((xx == 0 || yy == 0) ? 2 : 1)
              total += current[sy * width + sx] * w
              weight += w
            }
          }
          next[y * width + x] = total / max(weight, 0.001)
        }
      }
      swap(&current, &next)
    }
    return current
  }
}

private struct CloudTopReliefTyphoon3DAnalysisField {
  var cloudColdness: Double
  var eyeWarmth: Double
  var satelliteSample: CloudTopReliefSatelliteSample

  private var eyeCenter: (u: Double, v: Double) {
    (satelliteSample.eyeCenterU, satelliteSample.eyeCenterV)
  }

  private var usesInfraredSample: Bool {
    satelliteSample.sourceDescription.contains("IR")
      || satelliteSample.sourceDescription.contains("赤外")
  }

  func heightAt(_ u: Double, _ v: Double) -> Double {
    let c = eyeCenter
    let du = u - c.u
    let dv = v - c.v
    let radius = sqrt(du * du + dv * dv)
    let angle = atan2(dv, du)
    let squareRadius = max(abs(u), abs(v))
    let footprintRadius = pow(pow(abs(u) / 1.18, 4.0) + pow(abs(v) / 1.08, 4.0), 0.25)
    let edgeFade = smoothstep(edge0: 1.22, edge1: 0.72, value: footprintRadius)
      * smoothstep(edge0: 1.00, edge1: 0.78, value: squareRadius)

    let raw = satelliteSample.heightAt(u, v)
    let smooth = smoothedSatelliteHeightAt(u, v)
    let ridge = satelliteRidgeAt(u, v)
    let detail = max(0, raw - smooth * 0.88)
    let cloudMask = smoothstep(edge0: usesInfraredSample ? 0.032 : 0.026, edge1: 0.18, value: smooth)

    let primaryBand = spiralBand(radius: radius, angle: angle, turn: 7.0, offset: 0.35, width: 0.18)
      * gaussian(radius - 0.64, width: 0.50)
    let secondaryBand = spiralBand(radius: radius, angle: angle, turn: 6.2, offset: 2.25, width: 0.21)
      * gaussian(radius - 0.86, width: 0.40)
    let outerRainband = spiralBand(radius: radius, angle: angle, turn: 5.5, offset: -1.05, width: 0.25)
      * gaussian(radius - 1.00, width: 0.30)
    let innerWrap = (
      spiralBand(radius: radius, angle: angle, turn: 9.2, offset: -2.10, width: 0.105) * 0.82
        + spiralBand(radius: radius, angle: angle, turn: 8.5, offset: -0.54, width: 0.125) * 0.56
        + spiralBand(radius: radius, angle: angle, turn: 7.8, offset: 1.22, width: 0.145) * 0.34
    )
      * gaussian(radius - 0.25, width: 0.18)
      * smoothstep(edge0: 0.060, edge1: 0.16, value: radius)

    let eyewallTexture = 0.70
      + spiralBand(radius: radius, angle: angle, turn: 8.0, offset: 0.78, width: 0.14) * 0.22
      + ridge.texture * 0.16
    let eyeCore = gaussian(radius, width: 0.016 + 0.003 * eyeWarmth)
    let eyeBasin = gaussian(radius, width: 0.036 + 0.004 * eyeWarmth)
    let eyewall = gaussian(radius - 0.122, width: 0.034)
      * (usesInfraredSample ? 0.245 : 0.285)
      * eyewallTexture
      * (1.0 - eyeCore * 0.94)

    let denseCoreDeck = gaussian(radius - 0.25, width: 0.25)
      * smoothstep(edge0: 0.05, edge1: 0.28, value: smooth)
      * (usesInfraredSample ? 0.092 : 0.128)
      * (1.0 - eyeBasin * 0.72)
    let analyticCoreCanopy = gaussian(radius - 0.30, width: 0.34)
      * (usesInfraredSample ? 0.125 : 0.150)
      * (1.0 - eyeBasin * 0.82)
    let analyticOuterCanopy = gaussian(radius - 0.66, width: 0.52)
      * smoothstep(edge0: 0.18, edge1: 0.48, value: radius)
      * (usesInfraredSample ? 0.070 : 0.088)
    let analyticSpiralSheet = (
      primaryBand * 0.092
        + secondaryBand * 0.076
        + outerRainband * 0.058
        + innerWrap * 0.080
    )
      * smoothstep(edge0: 0.10, edge1: 0.38, value: radius)
    let broadBody = pow(max(smooth, raw * 0.82), usesInfraredSample ? 1.02 : 0.94)
      * cloudMask
      * gaussian(radius - 0.46, width: 0.62)
      * (usesInfraredSample ? 0.255 : 0.335)
    let anvilSheet = smoothstep(edge0: 0.035, edge1: 0.17, value: smooth)
      * gaussian(radius - 0.72, width: 0.58)
      * (usesInfraredSample ? 0.060 : 0.082)
    let bandLift = (
      primaryBand * 0.130
        + secondaryBand * 0.104
        + outerRainband * 0.078
        + innerWrap * 0.092
    )
      * smoothstep(edge0: 0.13, edge1: 0.50, value: radius)
      * (0.45 + ridge.texture * 0.70 + detail * 0.55)
    let outerTexture = (
      ridge.ridge * 0.035
        + ridge.texture * 0.055
        + detail * 0.050
    )
      * gaussian(radius - 0.72, width: 0.60)
      * smoothstep(edge0: 0.24, edge1: 0.54, value: radius)
    let outflow = pow(max(0, sin(angle * 12.0 + radius * 34.0)), 2.2)
      * gaussian(radius - 0.92, width: 0.42)
      * smoothstep(edge0: 0.48, edge1: 0.84, value: radius)
      * 0.030

    let eyeCut = eyeBasin * (usesInfraredSample ? 0.220 : 0.300)
      + eyeCore * (usesInfraredSample ? 0.300 : 0.390)
    let height = broadBody
      + denseCoreDeck
      + analyticCoreCanopy
      + analyticOuterCanopy
      + analyticSpiralSheet
      + anvilSheet
      + bandLift
      + outerTexture
      + outflow
      + eyewall
      - eyeCut

    let liftedHeight = height * (usesInfraredSample ? 2.75 : 2.35)
    return max(0.003 * edgeFade, softLimit(max(0, liftedHeight) * edgeFade, limit: usesInfraredSample ? 1.18 : 1.24))
  }

  func surfaceToneAt(_ u: Double, _ v: Double, height: Double) -> Double {
    let c = eyeCenter
    let du = u - c.u
    let dv = v - c.v
    let radius = sqrt(du * du + dv * dv)
    let angle = atan2(dv, du)
    let raw = satelliteSample.heightAt(u, v)
    let smooth = smoothedSatelliteHeightAt(u, v)
    let ridge = satelliteRidgeAt(u, v)
    let localDark = max(0, smoothedSatelliteHeightAt(u + 0.030, v + 0.030) - raw)
    let innerWrap = (
      spiralBand(radius: radius, angle: angle, turn: 8.8, offset: -2.05, width: 0.12)
        + spiralBand(radius: radius, angle: angle, turn: 8.2, offset: -0.50, width: 0.14) * 0.62
    )
      * gaussian(radius - 0.26, width: 0.20)
      * smoothstep(edge0: 0.075, edge1: 0.20, value: radius)
    let outerBand = (
      spiralBand(radius: radius, angle: angle, turn: 7.0, offset: 0.35, width: 0.18) * gaussian(radius - 0.64, width: 0.50)
        + spiralBand(radius: radius, angle: angle, turn: 5.5, offset: -1.05, width: 0.25) * gaussian(radius - 0.96, width: 0.32)
    )
    let analyticCloudTone = gaussian(radius - 0.34, width: 0.40) * 0.060
      + gaussian(radius - 0.70, width: 0.54) * 0.040
    let eyewall = gaussian(radius - 0.122, width: 0.035)
    let eyeInterior = gaussian(radius, width: 0.034 + 0.004 * eyeWarmth)
    let eyeCore = gaussian(radius, width: 0.014 + 0.003 * eyeWarmth)
    let upperGray = eyeInterior * smoothstep(edge0: 0.16, edge1: -0.08, value: dv) * 0.052
    let lowerDepth = eyeInterior * smoothstep(edge0: -0.08, edge1: 0.13, value: dv) * 0.290
    let pinhole = eyeCore * 0.380

    let baseTone = usesInfraredSample ? 0.84 : 0.85
    let tone = baseTone
      + smooth * (usesInfraredSample ? 0.090 : 0.120)
      + raw * 0.035
      + min(max(height, 0), 1.0) * 0.185
      + ridge.texture * 0.052
      + ridge.ridge * 0.035
      + analyticCloudTone
      + eyewall * 0.135
      + innerWrap * 0.050
      + outerBand * 0.055
      + upperGray
      - localDark * 0.090
      - innerWrap * 0.038
      - eyeInterior * 0.100
      - lowerDepth
      - pinhole
    return min(max(tone, 0.38), 0.965)
  }

  func surfaceOpacityAt(_ u: Double, _ v: Double, height: Double) -> Double {
    let c = eyeCenter
    let du = u - c.u
    let dv = v - c.v
    let radius = sqrt(du * du + dv * dv)
    let angle = atan2(dv, du)
    let smooth = smoothedSatelliteHeightAt(u, v)
    let ridge = satelliteRidgeAt(u, v)
    let footprintRadius = pow(pow(abs(u) / 1.18, 4.0) + pow(abs(v) / 1.08, 4.0), 0.25)
    let footprintFade = smoothstep(edge0: 1.24, edge1: 1.03, value: footprintRadius)
    let cloudSignal = smoothstep(edge0: usesInfraredSample ? 0.030 : 0.022, edge1: 0.16, value: smooth)
    let broadShield = cloudSignal * gaussian(radius - 0.52, width: 0.64)
    let analyticShield = gaussian(radius - 0.36, width: 0.44) * 0.46
      + gaussian(radius - 0.74, width: 0.56) * 0.32
    let eyewall = gaussian(radius - 0.122, width: 0.040)
    let innerDeck = gaussian(radius - 0.27, width: 0.28)
    let band = (
      spiralBand(radius: radius, angle: angle, turn: 7.0, offset: 0.35, width: 0.20) * gaussian(radius - 0.64, width: 0.50)
        + spiralBand(radius: radius, angle: angle, turn: 5.5, offset: -1.05, width: 0.28) * gaussian(radius - 0.98, width: 0.32)
    )
      * smoothstep(edge0: 0.20, edge1: 0.62, value: radius)
    let eyeClear = gaussian(radius, width: 0.022 + 0.003 * eyeWarmth)

    let opacity = 0.160
      + cloudSignal * (usesInfraredSample ? 0.86 : 0.90)
      + broadShield * (usesInfraredSample ? 0.60 : 0.64)
      + analyticShield
      + innerDeck * 0.30
      + eyewall * 0.52
      + band * 0.50
      + ridge.texture * (usesInfraredSample ? 0.30 : 0.18)
      + min(max(height, 0), 0.6) * 0.36
      - eyeClear * 0.42
    return min(max(opacity * footprintFade, 0), 1.0)
  }

  private func smoothedSatelliteHeightAt(_ u: Double, _ v: Double) -> Double {
    let offsets: [(Double, Double, Double)] = [
      (0.0, 0.0, 5.0),
      (-0.026, 0.0, 2.0),
      (0.026, 0.0, 2.0),
      (0.0, -0.026, 2.0),
      (0.0, 0.026, 2.0),
      (-0.020, -0.020, 1.1),
      (0.020, -0.020, 1.1),
      (-0.020, 0.020, 1.1),
      (0.020, 0.020, 1.1)
    ]
    var weighted = 0.0
    var totalWeight = 0.0
    for offset in offsets {
      weighted += satelliteSample.heightAt(u + offset.0, v + offset.1) * offset.2
      totalWeight += offset.2
    }
    return weighted / max(totalWeight, 0.001)
  }

  private func satelliteRidgeAt(_ u: Double, _ v: Double) -> (ridge: Double, texture: Double, edge: Double) {
    let center = satelliteSample.heightAt(u, v)
    let horizontal = (satelliteSample.heightAt(u - 0.016, v) + satelliteSample.heightAt(u + 0.016, v)) * 0.5
    let vertical = (satelliteSample.heightAt(u, v - 0.016) + satelliteSample.heightAt(u, v + 0.016)) * 0.5
    let diagonal = (
      satelliteSample.heightAt(u - 0.013, v - 0.013)
        + satelliteSample.heightAt(u + 0.013, v - 0.013)
        + satelliteSample.heightAt(u - 0.013, v + 0.013)
        + satelliteSample.heightAt(u + 0.013, v + 0.013)
    ) * 0.25
    let localMean = (horizontal + vertical + diagonal) / 3.0
    let ridge = min(max((center - localMean) * 3.0, 0), 1)
    let crossEdge = abs(horizontal - vertical) * 2.2
    let diagonalEdge = abs(center - diagonal) * 1.2
    let edge = min(max(crossEdge + diagonalEdge, 0), 1)
    return (ridge, min(max(ridge * 0.58 + edge * 0.26, 0), 1), edge)
  }

  private func gaussian(_ value: Double, width: Double) -> Double {
    exp(-pow(value / max(width, 0.001), 2.0))
  }

  private func spiralBand(radius: Double, angle: Double, turn: Double, offset: Double, width: Double) -> Double {
    exp(-pow(sin(angle + radius * turn + offset), 2.0) / max(width, 0.001))
  }

  private func smoothstep(edge0: Double, edge1: Double, value: Double) -> Double {
    let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
  }

  private func softLimit(_ value: Double, limit: Double) -> Double {
    let knee = limit * 0.72
    guard value > knee else {
      return value
    }
    let headroom = max(limit - knee, 0.001)
    return knee + headroom * (1 - exp(-(value - knee) / headroom))
  }
}

private struct CloudTopReliefField {
  var cloudColdness: Double
  var eyeWarmth: Double
  var satelliteSample: CloudTopReliefSatelliteSample?

  private var effectiveEyeCenter: (u: Double, v: Double) {
    guard let satelliteSample else {
      return (0, 0)
    }
    return (satelliteSample.eyeCenterU, satelliteSample.eyeCenterV)
  }

  func surfaceToneAt(_ u: Double, _ v: Double, height: Double) -> Double {
    let eyeCenter = effectiveEyeCenter
    let eyeU = u - eyeCenter.u
    let eyeV = v - eyeCenter.v
    let radius = sqrt(eyeU * eyeU + eyeV * eyeV)
    let angle = atan2(eyeV, eyeU)
    let edgeRadius = sqrt(u * u + v * v)
    let radialProfile = typhoonRadialLayerProfile(radius: radius, angle: angle)
    let outerRidges = typhoonOuterSpiralRidges(radius: radius, angle: angle)
    let fine = max(0, terrainNoise(u * 5.6 + 0.21, v * 5.6 - 0.34))
    let cellular = abs(terrainNoise(u * 3.4 - 0.18, v * 3.4 + 0.27))
    let streak = (sin(angle * 14.0 + radius * 36.0) * 0.5 + 0.5)
      * gaussian(radius - 0.52, width: 0.48)
    let eyeDarkening = gaussian(radius, width: 0.086 + 0.010 * eyeWarmth) * 0.11
    if satelliteSample != nil {
      let usesInfraredSample = satelliteSample?.sourceDescription.contains("IR") == true
        || satelliteSample?.sourceDescription.contains("赤外") == true
      let satellite = smoothedSatelliteHeightAt(u, v)
      let satelliteRidge = satelliteRidgeAt(u, v)
      let eyewallZone = gaussian(radius - 0.16, width: 0.060)
      let rainbandZone = max(gaussian(radius - 0.52, width: 0.21), gaussian(radius - 0.84, width: 0.27))
      let innerWrapZone = gaussian(radius - 0.27, width: 0.18)
        * smoothstep(edge0: 0.080, edge1: 0.22, value: radius)
      let innerWrapShade = max(
        spiralBand(radius: radius, angle: angle, turn: 8.2, offset: 0.65, width: 0.13),
        spiralBand(radius: radius, angle: angle, turn: 7.5, offset: 2.05, width: 0.16)
      ) * innerWrapZone
      let primarySpiralShade = spiralBand(radius: radius, angle: angle, turn: 7.0, offset: 0.35, width: 0.18)
        * gaussian(radius - 0.64, width: 0.50)
      let secondarySpiralShade = spiralBand(radius: radius, angle: angle, turn: 6.2, offset: 2.25, width: 0.20)
        * gaussian(radius - 0.86, width: 0.40)
      let spiralGrooveShade = (
        spiralBand(radius: radius, angle: angle, turn: 8.6, offset: 1.4, width: 0.11)
          * gaussian(radius - 0.55, width: 0.4)
          + spiralBand(radius: radius, angle: angle, turn: 10.8, offset: 3.2, width: 0.075)
          * gaussian(radius - 0.48, width: 0.46)
      )
        * smoothstep(edge0: 0.24, edge1: 0.82, value: radius)
      let matureCoreHighlight = gaussian(radius - 0.30, width: 0.34)
        * (usesInfraredSample ? 0.038 : 0.150)
      let eyeCoreShade = gaussian(radius, width: 0.038 + 0.004 * eyeWarmth) * 0.220
      let imageShaded = 0.90
        + satellite * 0.08
        + min(max(height, 0), 1.2) * 0.12
        + satelliteRidge.texture * 0.028
        + satelliteRidge.ridge * 0.018
        + matureCoreHighlight
        + eyewallZone * (usesInfraredSample ? 0.135 : 0.165)
        + innerWrapShade * (usesInfraredSample ? 0.075 : 0.090)
        + rainbandZone * satelliteRidge.texture * 0.018
        + primarySpiralShade * 0.052
        + secondarySpiralShade * 0.040
        + fine * 0.016
        + cellular * 0.006
        - spiralGrooveShade * 0.050
        - eyeCoreShade * 1.24
      let eyeToneFloor = 0.86 - gaussian(radius, width: 0.034 + 0.004 * eyeWarmth) * 0.34
      return min(max(imageShaded, eyeToneFloor), 1.0)
    }
    let rimBrightening = gaussian(radius - 0.22, width: 0.10) * 0.095
    let centralBrightening = gaussian(radius - 0.36, width: 0.34) * 0.060
    let rearWallBrightening = exp(-pow((u + 0.82) / 0.30, 2.0) - pow((v + 0.34) / 0.90, 2.0)) * 0.14
    let outerArcBrightening = spiralBand(radius: radius, angle: angle, turn: 4.9, offset: 2.72, width: 0.045)
      * gaussian(radius - 0.90, width: 0.32)
      * 0.095
    let outflowBrightening = pow(max(0, sin(u * 18.0 - v * 10.5 + angle * 1.6)), 3.0)
      * gaussian(radius - 0.78, width: 0.46)
      * smoothstep(edge0: 0.38, edge1: 0.98, value: radius)
      * 0.050
    let cloudBodyBrightening = radialProfile.height * 0.074
      + radialProfile.rainband * 0.046
      + radialProfile.outerBand * 0.040
      + outerRidges * 0.070
    let snowcapSparkle = pow(max(0, terrainNoise(u * 14.6 - 0.21, v * 14.6 + 0.39)), 2.1)
      * (rearWallBrightening * 2.2 + outerArcBrightening * 1.7)
    let edgeDarkening = smoothstep(edge0: 0.78, edge1: 1.18, value: edgeRadius) * 0.040
    let satellite = satelliteSample == nil ? 0.50 : smoothedSatelliteHeightAt(u, v)
    let shaded = 0.735
      + min(max(height, 0), 1.2) * 0.20
      + fine * 0.040
      + cellular * 0.018
      + satellite * 0.145
      + rimBrightening
      + centralBrightening
      + rearWallBrightening
      + outerArcBrightening
      + outflowBrightening
      + cloudBodyBrightening
      + snowcapSparkle
      - streak * 0.008
      - eyeDarkening
      - edgeDarkening
    return min(max(shaded, 0.66), 1.0)
  }

  func surfaceOpacityAt(_ u: Double, _ v: Double, height: Double) -> Double {
    let eyeCenter = effectiveEyeCenter
    let eyeU = u - eyeCenter.u
    let eyeV = v - eyeCenter.v
    let radius = sqrt(eyeU * eyeU + eyeV * eyeV)
    let angle = atan2(eyeV, eyeU)
    let radialProfile = typhoonRadialLayerProfile(radius: radius, angle: angle)
    let outerRidges = typhoonOuterSpiralRidges(radius: radius, angle: angle)
    let satellite = satelliteSample == nil ? 0.60 : smoothedSatelliteHeightAt(u, v)
    if satelliteSample != nil {
      let usesInfraredSample = satelliteSample?.sourceDescription.contains("IR") == true
        || satelliteSample?.sourceDescription.contains("赤外") == true
      let satelliteRidge = satelliteRidgeAt(u, v)
      let cloudSignal = max(
        min(max((satellite - 0.060) / 0.28, 0), 1),
        min(max((height - 0.035) / 0.14, 0), 1) * 0.76
      )
      let innerCoreOpacity = gaussian(radius - 0.32, width: 0.42) * 0.30
      let eyewallOpacity = gaussian(radius - 0.15, width: 0.064) * 0.16
      let tinyEyeClearSignal = gaussian(radius, width: 0.022 + 0.003 * eyeWarmth) * 0.28
      let footprintFade = smoothstep(edge0: 1.24, edge1: 1.04, value: radius)
      let thinCanopy = smoothstep(edge0: 0.038, edge1: 0.145, value: height)
      let broadCloudShield = smoothstep(edge0: 0.055, edge1: 0.155, value: satellite)
        * gaussian(radius - 0.50, width: 0.58)
        * (0.13 + 0.030 * cloudColdness)
      let opacityPrimaryBand = spiralBand(radius: radius, angle: angle, turn: 7.0, offset: 0.35, width: 0.20)
        * gaussian(radius - 0.64, width: 0.50)
      let opacitySecondaryBand = spiralBand(radius: radius, angle: angle, turn: 6.2, offset: 2.25, width: 0.22)
        * gaussian(radius - 0.86, width: 0.40)
      let opacityOuterRainband = spiralBand(radius: radius, angle: angle, turn: 5.5, offset: -1.05, width: 0.26)
        * gaussian(radius - 1.00, width: 0.28)
      let spiralVeil = (
        opacityPrimaryBand * 0.30
          + opacitySecondaryBand * 0.22
          + opacityOuterRainband * 0.15
          + outerRidges * 0.22
      ) * smoothstep(edge0: 0.20, edge1: 0.84, value: radius)
      let opacity = (usesInfraredSample ? 0.035 : 0.070)
        + cloudSignal * (usesInfraredSample ? 0.52 : 0.68)
        + thinCanopy * (usesInfraredSample ? 0.10 : 0.14)
        + broadCloudShield * (usesInfraredSample ? 0.30 : 0.42)
        + spiralVeil * (usesInfraredSample ? 1.26 : 1.10)
        + innerCoreOpacity * 1.18
        + eyewallOpacity * (usesInfraredSample ? 1.30 : 1.26)
        + satelliteRidge.texture * (usesInfraredSample ? 0.30 : 0.0)
        - tinyEyeClearSignal * 0.46
      let denseCloudFloor = cloudSignal * (usesInfraredSample ? 0.48 : 0.66)
        + broadCloudShield * (usesInfraredSample ? 0.26 : 0.40)
        + innerCoreOpacity * 0.78
        + eyewallOpacity * (usesInfraredSample ? 0.82 : 0.72)
        + satelliteRidge.texture * (usesInfraredSample ? 0.23 : 0.0)
        - tinyEyeClearSignal * 0.30
      return min(max(max(opacity, denseCloudFloor) * footprintFade, 0.0), 1.0)
    }
    let cloudSignal = max(
      min(max((height - 0.018) / 0.105, 0), 1),
      min(max((satellite - 0.11) / 0.30, 0), 1) * 0.72
    )
    let structuralSignal = min(max(radialProfile.height * 0.72 + outerRidges * 0.58, 0), 1)
    let footprintFade = smoothstep(edge0: 1.24, edge1: 1.04, value: radius)
    let innerCanopySignal = gaussian(radius - 0.22, width: 0.24) * (0.56 + 0.16 * cloudColdness)
    let tinyEyeClearSignal = gaussian(radius, width: 0.026 + 0.003 * eyeWarmth) * (0.20 + 0.05 * eyeWarmth)
    let opacity = 0.10
      + cloudSignal * 0.68
      + structuralSignal * 0.20
      + innerCanopySignal
      - tinyEyeClearSignal
    return min(max(opacity * footprintFade, 0.0), 1.0)
  }

  func heightAt(_ u: Double, _ v: Double) -> Double {
    let edgeRadius = sqrt(u * u + v * v)
    let footprintRadius = pow(pow(abs(u) / 1.16, 4.0) + pow(abs(v) / 1.08, 4.0), 0.25)
    let eyeCenter = effectiveEyeCenter
    let eyeU = u - eyeCenter.u
    let eyeV = v - eyeCenter.v
    let radius = sqrt(eyeU * eyeU + eyeV * eyeV)
    let angle = atan2(eyeV, eyeU)
    let squareRadius = max(abs(u), abs(v))
    let footprintFade = smoothstep(edge0: 1.22, edge1: 0.70, value: footprintRadius)
    let borderFade = smoothstep(edge0: 1.00, edge1: 0.74, value: squareRadius)
    let edgeFade = footprintFade * borderFade
    let coldBoost = 0.76 + 0.24 * cloudColdness

    let outerShield = exp(-pow(radius / 1.10, 4.0)) * 0.030
    let broadAnvil = exp(-pow(edgeRadius / 1.08, 6.0)) * 0.018 * edgeFade
    let centralDenseOvercast = exp(-pow(radius / 0.88, 2.0)) * 0.010 * coldBoost
    let eyewallTexture = 0.68
      + spiralBand(radius: radius, angle: angle, turn: 7.4, offset: 0.55, width: 0.18) * 0.22
      + max(0, terrainNoise(u * 3.2 + 0.19, v * 3.2 - 0.31)) * 0.12
    let eyewall = gaussian(radius - 0.170, width: 0.046) * (0.42 + 0.12 * cloudColdness) * eyewallTexture
    let eyeClearSlot = gaussian(radius, width: 0.036 + 0.005 * eyeWarmth) * (0.58 + 0.10 * eyeWarmth)
    let innerMoat = gaussian(radius - 0.40, width: 0.13) * 0.018

    let primaryBand = spiralBand(radius: radius, angle: angle, turn: 7.0, offset: 0.35, width: 0.18)
      * gaussian(radius - 0.64, width: 0.50)
      * 0.36
    let secondaryBand = spiralBand(radius: radius, angle: angle, turn: 6.2, offset: 2.25, width: 0.20)
      * gaussian(radius - 0.86, width: 0.40)
      * 0.31
    let outerRainband = spiralBand(radius: radius, angle: angle, turn: 5.5, offset: -1.05, width: 0.24)
      * gaussian(radius - 1.00, width: 0.27)
      * 0.27
    let transverseRidges = pow(max(0, sin(u * 18.0 - v * 10.5 + angle * 1.6)), 3.0)
      * gaussian(radius - 0.74, width: 0.44)
      * smoothstep(edge0: 0.38, edge1: 0.96, value: radius)
      * edgeFade
      * 0.050

    let deepConvectiveMass = exp(-pow((u + 0.78) / 0.34, 2.0) - pow((v + 0.50) / 0.34, 2.0))
      * (1.00 + 0.18 * cloudColdness)
    let rearConvectiveRidge = exp(-pow((u + 0.58) / 0.48, 2.0) - pow((v + 0.82) / 0.24, 2.0))
      * (0.78 + 0.16 * cloudColdness)
    let backWallRidge = exp(-pow((u + 0.62) / 0.30, 2.0) - pow((v + 0.12) / 0.92, 2.0))
      * (0.25 + 0.06 * cloudColdness)
    let diagonalOuterWall = spiralBand(radius: radius, angle: angle, turn: 5.4, offset: 3.25, width: 0.060)
      * gaussian(radius - 0.78, width: 0.28)
      * (0.24 + 0.05 * cloudColdness)
    let rearLeftCloudWall = exp(-pow((u + 0.82) / 0.34, 2.0) - pow((v + 0.34) / 0.96, 2.0))
      * (0.34 + 0.10 * cloudColdness)
    let rearArcCrest = spiralBand(radius: radius, angle: angle, turn: 4.9, offset: 2.72, width: 0.070)
      * gaussian(radius - 0.93, width: 0.25)
      * (0.34 + 0.08 * cloudColdness)
    let outerFeederRidge = spiralBand(radius: radius, angle: angle, turn: 5.9, offset: -2.10, width: 0.105)
      * gaussian(radius - 0.94, width: 0.36)
      * (0.40 + 0.09 * cloudColdness)
    let rightAnvilDeck = exp(-pow((u - 0.46) / 0.76, 2.0) - pow((v - 0.12) / 0.58, 2.0))
      * 0.11
    let upshearCanopy = exp(-pow((u + 0.9) / 0.46, 2.0) - pow((v + 0.02) / 0.62, 2.0))
      * 0.27
    let burst = exp(-pow((u + 0.48) / 0.44, 2.0) - pow((v - 0.36) / 0.5, 2.0)) * 0.34
    let spiralGroove = spiralBand(radius: radius, angle: angle, turn: 8.6, offset: 1.4, width: 0.11)
      * gaussian(radius - 0.55, width: 0.4)
      * 0.075
    let secondaryGroove = spiralBand(radius: radius, angle: angle, turn: 10.8, offset: 3.2, width: 0.075)
      * gaussian(radius - 0.48, width: 0.46)
      * 0.052
    let fineSpiralTexture = (sin(angle * 7.0 + radius * 28.0) * 0.5 + 0.5)
      * gaussian(radius - 0.55, width: 0.5)
      * edgeFade
      * 0.020
    let cellularTexture = max(0, terrainNoise(u, v))
      * gaussian(edgeRadius - 0.72, width: 0.58)
      * edgeFade
      * 0.086
    let brightGranules = abs(terrainNoise(u + 0.37, v - 0.21))
      * gaussian(edgeRadius - 0.62, width: 0.64)
      * edgeFade
      * 0.038
    let cloudTopPebble = max(0, terrainNoise(u * 2.25 + 0.31, v * 2.25 - 0.27))
      * max(0, terrainNoise(u * 3.65 - 0.18, v * 3.65 + 0.42))
      * gaussian(edgeRadius - 0.66, width: 0.62)
      * edgeFade
      * 0.082
    let microCloudlets = pow(max(0, terrainNoise(u * 5.4 + 0.17, v * 5.4 - 0.29)), 1.35)
      * gaussian(edgeRadius - 0.66, width: 0.72)
      * edgeFade
      * 0.038
    let microPits = pow(abs(terrainNoise(u * 7.2 - 0.33, v * 7.2 + 0.18)), 1.4)
      * gaussian(edgeRadius - 0.62, width: 0.7)
      * edgeFade
      * 0.020
    let radialFibers = (sin(angle * 15.0 + radius * 38.0) * 0.5 + 0.5)
      * gaussian(radius - 0.5, width: 0.44)
      * edgeFade
      * 0.002
    let hairlineGrooves = (sin(angle * 23.0 + radius * 52.0) * 0.5 + 0.5)
      * gaussian(radius - 0.56, width: 0.5)
      * edgeFade
      * 0.006
    let leewardRoughness = max(0, terrainNoise(u * 1.35 - 0.22, v * 1.35 + 0.14))
      * gaussian(u + 0.52, width: 0.56)
      * edgeFade
      * 0.058
    let annularRoughnessMask = gaussian(radius - 0.58, width: 0.46) * edgeFade
    let spiralRibPhase = angle * 14.0 + radius * 42.0
    let spiralRibs = pow(max(0, sin(spiralRibPhase)), 2.2)
      * annularRoughnessMask
      * 0.018
    let spiralRibCuts = pow(max(0, -sin(spiralRibPhase + 0.42)), 2.0)
      * annularRoughnessMask
      * 0.052
    let convectiveNeedles = pow(max(0, terrainNoise(u * 8.0 - 0.19, v * 8.0 + 0.11)), 2.7)
      * (gaussian(u + 0.64, width: 0.54) + gaussian(radius - 0.72, width: 0.30))
      * edgeFade
      * 0.105
    let eyewallNeedles = pow(max(0, terrainNoise(u * 10.4 + 0.13, v * 10.4 - 0.37)), 2.4)
      * gaussian(radius - 0.34, width: 0.13)
      * edgeFade
      * 0.090
    let fineNeedleField = pow(max(0, terrainNoise(u * 13.5 + 0.41, v * 13.5 - 0.24)), 3.2)
      * (0.45 + annularRoughnessMask + gaussian(u + 0.68, width: 0.58))
      * edgeFade
      * 0.150
    let backWallNeedles = pow(max(0, terrainNoise(u * 11.6 - 0.53, v * 11.6 + 0.32)), 2.8)
      * exp(-pow((u + 0.66) / 0.43, 2.0) - pow((v + 0.12) / 0.78, 2.0))
      * edgeFade
      * 0.220
    let outerWallNeedles = pow(max(0, terrainNoise(u * 12.8 + 0.22, v * 12.8 - 0.48)), 2.5)
      * (rearLeftCloudWall + rearArcCrest + outerFeederRidge)
      * edgeFade
      * 0.28
    let sharpOuterSpikes = pow(max(0, terrainNoise(u * 18.2 - 0.37, v * 18.2 + 0.26)), 3.1)
      * (rearLeftCloudWall * 1.15 + rearArcCrest * 0.95 + outerFeederRidge * 0.72 + diagonalOuterWall * 0.65)
      * edgeFade
      * 0.14
    let rainbandNeedleRows = pow(max(0, sin(angle * 22.0 + radius * 72.0)), 2.6)
      * pow(max(0, terrainNoise(u * 9.2 + 0.51, v * 9.2 - 0.17)), 1.8)
      * gaussian(radius - 0.76, width: 0.42)
      * edgeFade
      * 0.014

    let centerDomeSuppression = exp(-pow(u / 0.68, 2.0) - pow(v / 0.58, 2.0)) * 0.42

    let rawHeight = outerShield
      + centralDenseOvercast
      + broadAnvil
      + eyewall
      + primaryBand
      + secondaryBand
      + outerRainband
      + deepConvectiveMass
      + rearConvectiveRidge
      + backWallRidge
      + diagonalOuterWall
      + rearLeftCloudWall
      + rearArcCrest
      + outerFeederRidge
      + rightAnvilDeck
      + upshearCanopy
      + burst
      + fineSpiralTexture
      + cellularTexture
      + brightGranules
      + cloudTopPebble
      + microCloudlets
      + radialFibers
      + transverseRidges
      + leewardRoughness
      + spiralRibs
      + convectiveNeedles
      + eyewallNeedles
      + fineNeedleField
      + backWallNeedles
      + outerWallNeedles
      + sharpOuterSpikes
      + rainbandNeedleRows
      - eyeClearSlot
      - innerMoat
      - spiralGroove
      - secondaryGroove
      - microPits
      - hairlineGrooves
      - spiralRibCuts
      - centerDomeSuppression

    let cloudSkirt = 0.004 * edgeFade
    let syntheticHeight = softLimit(max(0, rawHeight * edgeFade + cloudSkirt), limit: 1.44)
    guard satelliteSample != nil else {
      return syntheticHeight
    }

    let usesInfraredSample = satelliteSample?.sourceDescription.contains("IR") == true
      || satelliteSample?.sourceDescription.contains("赤外") == true
    let radialProfile = typhoonRadialLayerProfile(radius: radius, angle: angle)
    let outerRidges = typhoonOuterSpiralRidges(radius: radius, angle: angle)
    let satelliteRaw = satelliteSample?.heightAt(u, v) ?? 0
    let satelliteSmooth = smoothedSatelliteHeightAt(u, v)
    let satelliteRidge = satelliteRidgeAt(u, v)
    let satelliteDetail = max(0, satelliteRaw - satelliteSmooth * 0.86)
    let imagePower = usesInfraredSample ? 1.08 : 1.00
    let imageHeight = pow(max(satelliteSmooth, satelliteRaw * 0.82), imagePower) * edgeFade
    let satelliteReliefScale = usesInfraredSample ? 0.56 : 0.90
    let satelliteRidgeLift = satelliteRidge.ridge * (usesInfraredSample ? 0.055 : 0.020)
      + satelliteRidge.texture * (usesInfraredSample ? 0.034 : 0.014)
    let satelliteLowCloudDeck = smoothstep(edge0: 0.018, edge1: 0.18, value: satelliteSmooth)
      * (usesInfraredSample ? 0.024 : 0.044 + 0.012 * cloudColdness)
      * edgeFade
    let broadCloudShield = smoothstep(edge0: 0.020, edge1: 0.135, value: satelliteSmooth)
      * gaussian(radius - 0.48, width: 0.52)
      * (usesInfraredSample ? 0.066 : 0.112 + 0.028 * cloudColdness)
      * edgeFade
    let broadCloudAlpha = smoothstep(edge0: 0.020, edge1: 0.145, value: satelliteSmooth)
    let lowCloudCanopy = broadCloudAlpha
      * (0.024 + smoothstep(edge0: 0.36, edge1: 0.88, value: radius) * 0.044)
      * edgeFade
    let smoothStormCanopy = pow(min(max(satelliteSmooth, 0), 1), 0.82)
      * smoothstep(edge0: 1.12, edge1: 0.40, value: radius)
      * (usesInfraredSample ? 0.078 : 0.134 + 0.030 * cloudColdness)
      * edgeFade
    let satelliteRelief = (imageHeight * satelliteReliefScale + satelliteDetail * (usesInfraredSample ? 0.12 : 0.07) + satelliteRidgeLift) * (1.00 + 0.08 * cloudColdness)
    let eyewallZone = gaussian(radius - 0.16, width: 0.060)
    let innerDenseZone = gaussian(radius - 0.27, width: 0.17)
    let rainbandZone = max(gaussian(radius - 0.52, width: 0.21), gaussian(radius - 0.84, width: 0.27))
    let eyeCoreClear = gaussian(radius, width: 0.018 + 0.003 * eyeWarmth)
    let matureCoreCanopy = gaussian(radius - 0.30, width: 0.30)
      * smoothstep(edge0: 0.045, edge1: 0.24, value: satelliteSmooth)
      * (usesInfraredSample ? 0.118 : 0.185)
      * (1.0 - eyeCoreClear * 0.88)
      * edgeFade
    let eyewallLayerLift = eyewallZone
      * ((usesInfraredSample ? 0.175 : 0.145) + satelliteRidge.texture * (usesInfraredSample ? 0.086 : 0.038) + satelliteDetail * (usesInfraredSample ? 0.088 : 0.045))
      * (1.0 - eyeCoreClear * 0.92)
      * edgeFade
    let innerDenseLayerLift = innerDenseZone
      * (0.092 + satelliteSmooth * 0.096 + satelliteRidge.ridge * 0.010)
      * (1.0 - eyeCoreClear * 0.72)
      * edgeFade
    let outerRainbandLayerLift = rainbandZone
      * (satelliteRidge.texture * (usesInfraredSample ? 0.064 : 0.042) + satelliteDetail * (usesInfraredSample ? 0.078 : 0.058))
      * smoothstep(edge0: 0.26, edge1: 0.66, value: radius)
      * edgeFade
    let midbandFiberGate = gaussian(radius - 0.52, width: 0.22)
      * smoothstep(edge0: 0.045, edge1: 0.32, value: broadCloudAlpha)
      * (1.0 - gaussian(radius, width: 0.13))
      * edgeFade
    let midbandFiberCanopy = (
      satelliteRidge.texture * 0.62
        + satelliteDetail * 0.24
        + max(0, satelliteRaw - satelliteSmooth * 0.92) * 0.14
    )
      * midbandFiberGate
      * (usesInfraredSample ? 0.048 : 0.030)
    let spiralStructure = primaryBand
      + secondaryBand
      + outerRainband
      + diagonalOuterWall
      + rearLeftCloudWall
      + rearArcCrest
      + outerFeederRidge
      + transverseRidges
      + fineSpiralTexture * 0.45
      + radialFibers * 0.25
      + spiralRibs * 0.42
    let convectiveTexture = cellularTexture
      + brightGranules
      + cloudTopPebble
      + microCloudlets
      + convectiveNeedles
      + eyewallNeedles
      + fineNeedleField
      + backWallNeedles
      + outerWallNeedles
      + sharpOuterSpikes
      + rainbandNeedleRows
    let innerCanopy = gaussian(radius - 0.22, width: 0.20) * (0.070 + 0.018 * cloudColdness)
    let smoothEyeDeck = gaussian(radius - 0.44, width: 0.38) * (0.052 + 0.012 * cloudColdness)
    let innerCloudDeck = gaussian(radius - 0.31, width: 0.30) * (usesInfraredSample ? 0.060 : 0.090 + 0.022 * cloudColdness)
    let centralDenseDeck = gaussian(radius - 0.16, width: 0.15) * (usesInfraredSample ? 0.034 : 0.060 + 0.016 * cloudColdness)
    let coherentVortexSheet = (
      gaussian(radius - 0.30, width: 0.32) * (usesInfraredSample ? 0.052 : 0.070)
        + gaussian(radius - 0.56, width: 0.48) * (usesInfraredSample ? 0.038 : 0.048)
        + gaussian(radius - 0.86, width: 0.30) * 0.028
    )
      * (1.0 - eyeCoreClear * 0.92)
      * edgeFade
    let coherentSpiralSheet = (
      primaryBand * (usesInfraredSample ? 0.156 : 0.125)
        + secondaryBand * (usesInfraredSample ? 0.110 : 0.088)
        + outerRainband * 0.066
        + outerRidges * 0.040
    )
      * smoothstep(edge0: 0.22, edge1: 0.88, value: radius)
      * edgeFade
    let coherentSpiralGrooves = (
      spiralGroove * 0.22
        + secondaryGroove * 0.18
        + spiralRibCuts * 0.10
    )
      * smoothstep(edge0: 0.24, edge1: 0.82, value: radius)
      * edgeFade
    let wallLift = rearLeftCloudWall * 0.16
      + rearArcCrest * 0.18
      + outerFeederRidge * 0.14
      + outerWallNeedles * 0.055
      + sharpOuterSpikes * 0.070
      + rainbandNeedleRows * 0.065
    let bandLift = max(radialProfile.rainband, radialProfile.outerBand)
    let cloudBodyLift = radialProfile.height * 0.010
      + radialProfile.rainband * 0.007
      + radialProfile.outerBand * 0.010
      + outerRidges * 0.030
    let structuralLift = syntheticHeight * 0.001 * radialProfile.height
      + eyewall * 0.11 * max(radialProfile.eyewall, 0.35)
      + centralDenseOvercast * 0.002
      + innerCanopy
      + smoothEyeDeck
      + innerCloudDeck
      + centralDenseDeck
      + coherentVortexSheet
      + coherentSpiralSheet
      + satelliteLowCloudDeck
      + broadCloudShield
      + lowCloudCanopy
      + smoothStormCanopy
      + matureCoreCanopy
      + eyewallLayerLift
      + innerDenseLayerLift
      + outerRainbandLayerLift
      + midbandFiberCanopy
      + spiralStructure * (usesInfraredSample ? 0.044 : 0.020) * bandLift
      + convectiveTexture * 0.0014 * radialProfile.height
      + wallLift * max(bandLift, radialProfile.outflow * 0.6) * 0.12
      + outerRidges * (usesInfraredSample ? 0.048 : 0.028) * edgeFade
      + cloudBodyLift * edgeFade * (usesInfraredSample ? 0.32 : 0.40)
      + (deepConvectiveMass + rearConvectiveRidge + backWallRidge) * 0.002
    let imageDrivenHeight = satelliteRelief + structuralLift - coherentSpiralGrooves - eyeClearSlot * 0.12 - centerDomeSuppression * 0.020
    let eyeBasin = gaussian(radius, width: 0.034 + 0.005 * eyeWarmth)
    let eyeCore = gaussian(radius, width: 0.014 + 0.003 * eyeWarmth)
    let eyeRimTexture = 0.66
      + spiralBand(radius: radius, angle: angle, turn: 8.0, offset: 0.88, width: 0.14) * 0.24
      + max(0, terrainNoise(u * 4.0 - 0.16, v * 4.0 + 0.24)) * 0.12
    let eyeRimLift = gaussian(radius - 0.138, width: 0.038) * (usesInfraredSample ? 0.215 + 0.052 * cloudColdness : 0.258 + 0.058 * cloudColdness) * eyeRimTexture
    let eyewallCloudMass = gaussian(radius - 0.18, width: 0.11)
      * (0.034 + satelliteRidge.texture * 0.014 + cloudColdness * 0.010)
      * edgeFade
    let innerCoreFloor = gaussian(radius - 0.22, width: 0.17)
      * (usesInfraredSample ? 0.050 : 0.094 + 0.030 * cloudColdness)
      * (1.0 - eyeCore * 0.92)
      * edgeFade
    let candidateHeight = softLimit(max(0, imageDrivenHeight), limit: usesInfraredSample ? 0.70 : 0.92)
    let clearedEyeHeight = max(0, candidateHeight * (1.0 - eyeBasin * (usesInfraredSample ? 0.36 : 0.54)) - eyeCore * (usesInfraredSample ? 0.38 + 0.08 * eyeWarmth : 0.60 + 0.12 * eyeWarmth))
    let innerRestoredHeight = max(clearedEyeHeight + eyewallCloudMass, innerCoreFloor)
    return max(0.004 * edgeFade, innerRestoredHeight + eyeRimLift * edgeFade)
  }

  private func smoothedSatelliteHeightAt(_ u: Double, _ v: Double) -> Double {
    guard let satelliteSample else {
      return 0.0
    }
    let offsets: [(Double, Double, Double)] = [
      (0.0, 0.0, 5.0),
      (-0.030, 0.0, 2.0),
      (0.030, 0.0, 2.0),
      (0.0, -0.030, 2.0),
      (0.0, 0.030, 2.0),
      (-0.022, -0.022, 1.2),
      (0.022, -0.022, 1.2),
      (-0.022, 0.022, 1.2),
      (0.022, 0.022, 1.2)
    ]
    var weighted = 0.0
    var totalWeight = 0.0
    for offset in offsets {
      weighted += satelliteSample.heightAt(u + offset.0, v + offset.1) * offset.2
      totalWeight += offset.2
    }
    return weighted / max(totalWeight, 0.001)
  }

  private func satelliteRidgeAt(_ u: Double, _ v: Double) -> (ridge: Double, texture: Double, edge: Double) {
    guard let satelliteSample else {
      return (0, 0, 0)
    }
    let center = satelliteSample.heightAt(u, v)
    let horizontal = (satelliteSample.heightAt(u - 0.018, v) + satelliteSample.heightAt(u + 0.018, v)) * 0.5
    let vertical = (satelliteSample.heightAt(u, v - 0.018) + satelliteSample.heightAt(u, v + 0.018)) * 0.5
    let diagonal = (
      satelliteSample.heightAt(u - 0.014, v - 0.014)
        + satelliteSample.heightAt(u + 0.014, v - 0.014)
        + satelliteSample.heightAt(u - 0.014, v + 0.014)
        + satelliteSample.heightAt(u + 0.014, v + 0.014)
    ) * 0.25
    let localMean = (horizontal + vertical + diagonal) / 3.0
    let ridgeValue = (center - localMean) * 3.4
    let ridge = min(max(ridgeValue, 0), 1)
    let crossEdge = abs(horizontal - vertical) * 2.7
    let diagonalEdge = abs(center - diagonal) * 1.4
    let edge = min(max(crossEdge + diagonalEdge, 0), 1)
    let textureValue = ridge * 0.58 + edge * 0.24
    let texture = min(max(textureValue, 0), 1)
    return (ridge, texture, edge)
  }

  private func typhoonRadialLayerProfile(
    radius: Double,
    angle: Double
  ) -> (height: Double, eyewall: Double, rainband: Double, outerBand: Double, outflow: Double) {
    let eyewall = gaussian(radius - 0.165, width: 0.050)
    let rainband = gaussian(radius - 0.49, width: 0.22)
    let outerBand = gaussian(radius - 0.86, width: 0.30)
    let outflow = gaussian(radius - 1.12, width: 0.34)
      * smoothstep(edge0: 0.58, edge1: 0.92, value: radius)
    let innerSpiral = max(
      spiralBand(radius: radius, angle: angle, turn: 7.0, offset: 0.35, width: 0.18),
      spiralBand(radius: radius, angle: angle, turn: 6.2, offset: 2.18, width: 0.20)
    )
    let outerSpiral = max(
      spiralBand(radius: radius, angle: angle, turn: 5.4, offset: -0.95, width: 0.22),
      spiralBand(radius: radius, angle: angle, turn: 4.9, offset: 2.70, width: 0.18)
    )
    let transverse = pow(max(0, sin(angle * 9.0 + radius * 34.0)), 2.2)
    let eyeFloor = 1.0 - gaussian(radius, width: 0.074) * 0.98
    let eyewallTexture = 0.78 + innerSpiral * 0.22
    let rainbandTexture = 0.36 + innerSpiral * 0.58 + outerSpiral * 0.18
    let outerBandTexture = 0.28 + outerSpiral * 0.62 + innerSpiral * 0.14
    let outflowTexture = 0.18 + transverse * 0.64 + outerSpiral * 0.22
    let layered = min(max(
      eyewall * 1.00 * eyewallTexture
        + rainband * 0.78 * rainbandTexture
        + outerBand * 0.58 * outerBandTexture
        + outflow * 0.34 * outflowTexture,
      0
    ), 1)
    return (
      height: layered * max(eyeFloor, 0),
      eyewall: eyewall,
      rainband: rainband,
      outerBand: outerBand,
      outflow: outflow
    )
  }

  private func typhoonOuterSpiralRidges(radius: Double, angle: Double) -> Double {
    let outerGate = gaussian(radius - 0.84, width: 0.36)
      * smoothstep(edge0: 0.30, edge1: 0.58, value: radius)
      * smoothstep(edge0: 1.26, edge1: 1.00, value: radius)
    let band1 = spiralBand(radius: radius, angle: angle, turn: 5.55, offset: -0.85, width: 0.13)
    let band2 = spiralBand(radius: radius, angle: angle, turn: 4.85, offset: 2.62, width: 0.15)
    let band3 = spiralBand(radius: radius, angle: angle, turn: 6.35, offset: 0.82, width: 0.19)
    let ridge = max(band1, max(band2 * 0.86, band3 * 0.62))
    return min(max(pow(ridge, 1.35) * outerGate, 0), 1)
  }

  private func gaussian(_ value: Double, width: Double) -> Double {
    exp(-pow(value / width, 2.0))
  }

  private func spiralBand(radius: Double, angle: Double, turn: Double, offset: Double, width: Double) -> Double {
    exp(-pow(sin(angle + radius * turn + offset), 2.0) / width)
  }

  private func smoothstep(edge0: Double, edge1: Double, value: Double) -> Double {
    let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
  }

  private func terrainNoise(_ u: Double, _ v: Double) -> Double {
    let a = sin(u * 46.0 + v * 21.0)
    let b = sin((u - v) * 34.0 + cos(u * 5.0) * 1.5)
    let c = cos(u * 29.0 - v * 43.0 + sin(v * 4.0) * 1.2)
    let d = sin(u * 72.0 + v * 61.0) * 0.35
    return (a + b + c + d) / 3.5
  }

  private func softLimit(_ value: Double, limit: Double) -> Double {
    let knee = limit * 0.72
    guard value > knee else {
      return value
    }
    let headroom = max(limit - knee, 0.001)
    return knee + headroom * (1 - exp(-(value - knee) / headroom))
  }
}

private struct CIMSSWindImagePanel: View {
  var imageURL: URL
  var openProduct: () -> Void
  @State private var aiAnalysis: OpenAICIMSSImageAnalysisResult?
  @State private var aiError: String?
  @State private var isAnalyzing = false
  @State private var showsAIAnalysis = true

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("上層水蒸気・赤外", systemImage: "wind")
          .font(.headline)
        Spacer()
        Button(action: openProduct) {
          Image(systemName: "safari")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("衛星環境場の元資料を開く")
      }

      AsyncImage(url: imageURL) { phase in
        switch phase {
        case .empty:
          ProgressView()
            .frame(maxWidth: .infinity, minHeight: 220)
        case .success(let image):
          image
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity)
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        case .failure:
          ContentUnavailableView("環境場画像を表示できません", systemImage: "photo", description: Text(imageURL.absoluteString))
        @unknown default:
          EmptyView()
        }
      }

      Text("乾燥域、上層流、上空への空気の逃げ、鉛直シアー場の確認に使います。画像は衛星解析元の最新更新に従います。")
        .font(.caption)
        .foregroundStyle(.secondary)

      Button {
        Task { await analyzeImage() }
      } label: {
        if isAnalyzing {
          HStack { ProgressView(); Text("AI画像解析中") }
        } else {
          Label("CIMSS画像をAI解析", systemImage: "sparkles.rectangle.stack")
        }
      }
      .buttonStyle(.borderedProminent)
      .disabled(isAnalyzing)

      Text("画像はOpenAI APIへ送信され、利用料金が発生します。解析は補助情報であり、公式解析を置き換えません。")
        .font(.caption2)
        .foregroundStyle(.orange)

      if let aiAnalysis {
        DisclosureGroup("AI画像解析結果", isExpanded: $showsAIAnalysis) {
          Text(aiAnalysis.text)
            .font(.subheadline)
            .textSelection(.enabled)
          Text("モデル: \(aiAnalysis.model) · response: \(aiAnalysis.responseID)")
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
        }
      }
      if let aiError {
        Text(aiError)
          .font(.caption)
          .foregroundStyle(.red)
      }
    }
  }

  @MainActor
  private func analyzeImage() async {
    isAnalyzing = true
    aiError = nil
    defer { isAnalyzing = false }
    do {
      aiAnalysis = try await OpenAICIMSSImageAnalysisService.analyze(imageURL: imageURL)
    } catch {
      aiError = error.localizedDescription
    }
  }
}

private struct EnvironmentProductLinks: View {
  var products: [EnvironmentProduct]
  var open: (URL) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(products) { product in
        Button {
          open(product.url)
        } label: {
          HStack {
            Label(product.title, systemImage: product.systemImage)
            Spacer()
            Image(systemName: "chevron.right")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .buttonStyle(.plain)
      }
    }
  }
}

private struct AnalysisMetric: View {
  var title: String
  var value: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.subheadline.weight(.semibold))
    }
  }
}

private struct TyphoonAnalysis: Equatable {
  var adt: ADTAnalysis
  var jtwc: JTWCReasoning
  var environment: TyphoonIntensityEnvironment

  var watchPoints: [String] {
    [
      "客観強度番号と米軍合同台風警報センター主観解析の差",
      "鉛直シアーが20ノット超へ上がるタイミング",
      "海面水温・海洋熱容量の低下域への進入",
      "乾燥域の巻き込みとアウトフロー維持",
      "眼の壁置換サイクルの可能性と内核構造の変化"
    ]
  }
}

private struct ADTAnalysis: Equatable {
  var stormName: String
  var sourceURL: URL
  var ci: Double?
  var pressureHPa: Double?
  var vmaxKT: Double?
  var finalT: Double?
  var adjustedT: Double?
  var rawT: Double?
  var rmwKilometers: Double?
  var centerTemperatureC: Double?
  var cloudTemperatureC: Double?
  var latitude: Double?
  var longitude: Double?
  var sceneType: String?
  var positioningMethod: String?
  var availabilityNote: String? = nil

  static func unavailable(sourceURL: URL, status: Int) -> ADTAnalysis {
    unavailable(
      sourceURL: sourceURL,
      reason: "眼の上陸などにより、現在のADT解析が提供されていない可能性があります（HTTP \(status)）。"
    )
  }

  static func unavailable(sourceURL: URL, reason: String) -> ADTAnalysis {
    ADTAnalysis(
      stormName: "客観強度解析",
      sourceURL: sourceURL,
      ci: nil,
      pressureHPa: nil,
      vmaxKT: nil,
      finalT: nil,
      adjustedT: nil,
      rawT: nil,
      rmwKilometers: nil,
      centerTemperatureC: nil,
      cloudTemperatureC: nil,
      latitude: nil,
      longitude: nil,
      sceneType: nil,
      positioningMethod: nil,
      availabilityNote: reason
    )
  }

  var hasIntensityEstimate: Bool {
    ci != nil || pressureHPa != nil || vmaxKT != nil || finalT != nil || sceneType != nil
  }

  var displayName: String {
    TyphoonTextLocalizer.stormTitle(stormName)
  }

  var ciText: String { ci.map { String(format: "%.1f", $0) } ?? "--" }
  var pressureText: String { pressureHPa.map { String(format: "%.0f hPa", $0) } ?? "--" }
  var vmaxText: String { vmaxKT.map { String(format: "%.0fノット", $0) } ?? "--" }
  var rmwText: String { rmwKilometers.map { String(format: "%.0fキロメートル", $0) } ?? "--" }
  var sceneText: String { sceneType.map(TyphoonTextLocalizer.scene) ?? "--" }
  var positioningText: String { positioningMethod.map(TyphoonTextLocalizer.positioning) ?? "--" }
  var coordinateText: String {
    guard let latitude, let longitude else {
      return "--"
    }
    return String(format: "%.2fN %.2fE", latitude, longitude)
  }

  var satelliteImageURL: URL {
    let code = sourceURL.deletingPathExtension().lastPathComponent
      .replacingOccurrences(of: "odt", with: "", options: [.caseInsensitive])
      .uppercased()
    return sourceURL.deletingLastPathComponent().appendingPathComponent("\(code).GIF")
  }

  var stormCode: String? {
    let fileName = sourceURL.deletingPathExtension().lastPathComponent.uppercased()
    let pattern = #"ODT(\d{2}W)"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: fileName, range: NSRange(fileName.startIndex..., in: fileName)),
          let range = Range(match.range(at: 1), in: fileName) else {
      return nil
    }
    return String(fileName[range])
  }

  var eyeContrast: Double? {
    guard let centerTemperatureC, let cloudTemperatureC else {
      return nil
    }
    return centerTemperatureC - cloudTemperatureC
  }

  var eyeContrastText: String {
    eyeContrast.map { String(format: "%.0f℃", $0) } ?? "--"
  }

  var eyeStatusText: String {
    if sceneType?.range(of: "EYE", options: .caseInsensitive) != nil {
      return "ADTで眼を確認"
    }
    if let eyeContrast, eyeContrast >= 28 {
      return "眼らしき暖気中心"
    }
    if let eyeContrast, eyeContrast >= 18 {
      return "眼形成を注視"
    }
    return "明瞭な眼は未確認"
  }

  var hasConfirmedEye: Bool {
    sceneType?.range(of: "EYE", options: .caseInsensitive) != nil
      || (eyeContrast ?? 0) >= 28
  }

  var cloudReliefLevel: String {
    guard let cloudTemperatureC else {
      return "雲頂温度不明"
    }
    if cloudTemperatureC <= -75 {
      return "非常に高い雲頂"
    }
    if cloudTemperatureC <= -65 {
      return "高い雲頂"
    }
    return "雲頂やや低め"
  }

  var explanation: String {
    "客観強度解析は、衛星赤外・眼の構造・雲頂温度などから強度を推定します。ADTで眼あり、または中心が周辺雲頂より大きく暖かい場合は、眼の確認として明示します。"
  }
}

private struct JTWCReasoning: Equatable {
  var title: String
  var sourceURL: URL
  var rawText: String
  var keyFacts: [String]
  var forecastDiscussion: String
  var shearText: String?
  var sstText: String?
  var outflowText: String?
  var availabilityNote: String? = nil

  static func unavailable(sourceURL: URL, status: Int) -> JTWCReasoning {
    JTWCReasoning(
      title: "予報解説",
      sourceURL: sourceURL,
      rawText: "",
      keyFacts: [],
      forecastDiscussion: "",
      shearText: nil,
      sstText: nil,
      outflowText: nil,
      availabilityNote: "現在の米軍合同台風警報センター予報解説を取得できません（HTTP \(status)）。"
    )
  }

  var displayTitle: String {
    "米軍合同台風警報センター予報解説: \(TyphoonTextLocalizer.stormTitle(title))"
  }

  var japaneseForecastSummary: String {
    TyphoonTextLocalizer.forecastSummary(from: rawText)
  }
}

private struct TyphoonIntensityEnvironment: Equatable {
  var imageURL: URL
  var productPageURL: URL
  var products: [EnvironmentProduct]
  var factors: [EnvironmentFactor]
}

private struct EnvironmentFactor: Identifiable, Equatable {
  var id: String
  var title: String
  var level: String
  var detail: String
  var systemImage: String
  var tint: Color
}

private struct EnvironmentProduct: Identifiable, Equatable {
  var id: String
  var title: String
  var url: URL
  var systemImage: String
}

private struct TyphoonAnalysisTarget: Equatable {
  var selectionID: String
  var fallbackStormCode: String?

  var stormCode: String {
    Self.extractStormCode(from: selectionID) ?? fallbackStormCode ?? "09W"
  }

  var adtURL: URL {
    URL(string: "https://tropic.ssec.wisc.edu/real-time/adt/odt\(stormCode).html")!
  }

  var jtwcProgURL: URL {
    let number = stormCode.prefix(2)
    let yy = Self.currentYearSuffix()
    return URL(string: "https://www.metoc.navy.mil/jtwc/products/wp\(number)\(yy)prog.txt")!
  }

  private static func extractStormCode(from value: String) -> String? {
    let upper = value.uppercased()
    let pattern = #"\b(\d{2}W)\b"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)),
          let range = Range(match.range(at: 1), in: upper) else {
      return nil
    }
    return String(upper[range])
  }

  func resolved(using storms: [StormSummary]) -> TyphoonAnalysisTarget {
    if Self.extractStormCode(from: selectionID) != nil {
      return self
    }
    if let selectedStorm = storms.first(where: { $0.analysisMatches(selectionID: selectionID) }),
       let code = Self.extractStormCode(from: "\(selectedStorm.id) \(selectedStorm.displayName)") {
      return TyphoonAnalysisTarget(selectionID: selectionID, fallbackStormCode: code)
    }
    if let code = storms.compactMap({ Self.extractStormCode(from: "\($0.id) \($0.displayName)") }).first {
      return TyphoonAnalysisTarget(selectionID: selectionID, fallbackStormCode: code)
    }
    return self
  }

  private static func currentYearSuffix() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yy"
    return formatter.string(from: Date())
  }
}

private struct TyphoonAnalysisClient {
  var fetch: @Sendable (TyphoonAnalysisTarget) async throws -> TyphoonAnalysis

  static let live = TyphoonAnalysisClient { target in
    async let adt = fetchADT(target.adtURL)
    async let jtwc = fetchJTWC(target.jtwcProgURL)
    let resolvedADT = try await adt
    let resolvedJTWC = try await jtwc
    let environment = TyphoonIntensityEnvironment.make(from: resolvedJTWC)
    return TyphoonAnalysis(adt: resolvedADT, jtwc: resolvedJTWC, environment: environment)
  }

  private static func fetchADT(_ url: URL) async throws -> ADTAnalysis {
    do {
      let analysis = ADTParser.parse(try await fetchText(url), sourceURL: url)
      guard analysis.hasIntensityEstimate else {
        return .unavailable(
          sourceURL: url,
          reason: "眼の上陸などにより、現在のADT解析値が掲載されていません。"
        )
      }
      return analysis
    } catch TyphoonAnalysisError.badStatus(let status) where status == 403 || status == 404 {
      return .unavailable(sourceURL: url, status: status)
    }
  }

  private static func fetchJTWC(_ url: URL) async throws -> JTWCReasoning {
    do {
      return JTWCReasoningParser.parse(try await fetchText(url), sourceURL: url)
    } catch TyphoonAnalysisError.badStatus(let status) where status == 403 || status == 404 {
      return .unavailable(sourceURL: url, status: status)
    }
  }

  private static func fetchText(_ url: URL) async throws -> String {
    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.cachePolicy = .reloadRevalidatingCacheData
    let (data, response) = try await URLSession.shared.data(for: request)
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw TyphoonAnalysisError.badStatus(httpResponse.statusCode)
    }
    return String(decoding: data, as: UTF8.self)
  }
}

private enum TyphoonAnalysisError: LocalizedError {
  case badStatus(Int)

  var errorDescription: String? {
    switch self {
    case .badStatus(let status):
      return "台風解析データの取得に失敗しました。HTTP \(status)"
    }
  }
}

private enum ADTParser {
  static func parse(_ text: String, sourceURL: URL) -> ADTAnalysis {
    let coordinate = coordinatePair(in: text)
    return ADTAnalysis(
      stormName: firstMatch(#"Typhoon\s+([0-9A-Z]+)"#, in: text).map { "台風 \($0)" } ?? "客観強度解析",
      sourceURL: sourceURL,
      ci: firstDouble(#"CI# /Pressure/ Vmax\s+([\d.]+)"#, in: text),
      pressureHPa: firstDouble(#"/\s*([\d.]+)mb/"#, in: text),
      vmaxKT: firstDouble(#"mb/\s*([\d.]+)kt"#, in: text),
      finalT: firstDouble(#"Final T#\s+Adj T#\s+Raw T#\s+([\d.]+)"#, in: text),
      adjustedT: firstDouble(#"Final T#\s+Adj T#\s+Raw T#\s+[\d.]+\s+([\d.]+)"#, in: text),
      rawT: firstDouble(#"Final T#\s+Adj T#\s+Raw T#\s+[\d.]+\s+[\d.]+\s+([\d.]+)"#, in: text),
      rmwKilometers: firstDouble(#"radius of max\. wind based on IR\s*:\s*([\d.]+)\s*km"#, in: text),
      centerTemperatureC: firstDouble(#"Center Temp\s*:\s*([+\-\d.]+)C"#, in: text),
      cloudTemperatureC: firstDouble(#"Cloud Region Temp\s*:\s*([+\-\d.]+)C"#, in: text),
      latitude: coordinate?.latitude,
      longitude: coordinate?.longitude,
      sceneType: firstMatch(#"Scene Type\s*:\s*([A-Z0-9 /_-]+)"#, in: text),
      positioningMethod: firstMatch(#"Positioning Method\s*:\s*([A-Z0-9 /_-]+)"#, in: text)
    )
  }

  private static func coordinatePair(in text: String) -> (latitude: Double, longitude: Double)? {
    let pattern = #"Lat\s*:\s*(\d+):(\d+):(\d+)\s*([NS])\s+Lon\s*:\s*(\d+):(\d+):(\d+)\s*([EW])"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
          let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          match.numberOfRanges >= 9 else {
      return nil
    }

    func capture(_ index: Int) -> String? {
      guard let range = Range(match.range(at: index), in: text) else {
        return nil
      }
      return String(text[range])
    }

    guard let latitudeDegrees = Double(capture(1) ?? ""),
          let latitudeMinutes = Double(capture(2) ?? ""),
          let latitudeSeconds = Double(capture(3) ?? ""),
          let latitudeHemisphere = capture(4)?.uppercased(),
          let longitudeDegrees = Double(capture(5) ?? ""),
          let longitudeMinutes = Double(capture(6) ?? ""),
          let longitudeSeconds = Double(capture(7) ?? ""),
          let longitudeHemisphere = capture(8)?.uppercased() else {
      return nil
    }

    let latitudeSign = latitudeHemisphere == "S" ? -1.0 : 1.0
    let longitudeSign = longitudeHemisphere == "W" ? -1.0 : 1.0
    let latitude = latitudeSign * (latitudeDegrees + latitudeMinutes / 60.0 + latitudeSeconds / 3600.0)
    let longitude = longitudeSign * (longitudeDegrees + longitudeMinutes / 60.0 + longitudeSeconds / 3600.0)
    return (latitude, longitude)
  }
}

private enum JTWCReasoningParser {
  static func parse(_ text: String, sourceURL: URL) -> JTWCReasoning {
    let normalized = text.replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
    let title = firstMatch(#"PROGNOSTIC REASONING FOR\s+([^/]+?)\s+WARNING"#, in: normalized) ?? "予報解説"
    let shear = firstMatch(#"VWS:\s*([^\.]+?KTS)"#, in: normalized)
    let sst = firstMatch(#"SST:\s*([^\.]+?CELSIUS)"#, in: normalized)
    let outflow = firstMatch(#"OUTFLOW:\s*([^ ]+(?:\s+[A-Z-]+)?)"#, in: normalized)
    let intensity = firstMatch(#"INITIAL INTENSITY:\s*([^ ]+\s*KTS)"#, in: normalized)
    let movement = firstMatch(#"MOVEMENT PAST 6 HOURS:\s*([^\.]+?)\s+SIGNIFICANT"#, in: normalized)
    let confidence = firstMatch(#"FORECAST CONFIDENCE:\s*(.+?)//"#, in: normalized)
    let discussion = firstMatch(#"FORECAST DISCUSSION:\s*(.+?)MODEL DISCUSSION:"#, in: normalized) ?? normalized.prefixText(520)
    var facts: [String] = []
    if let intensity { facts.append("初期強度: \(TyphoonTextLocalizer.value(intensity))") }
    if let shear { facts.append("鉛直シアー: \(TyphoonTextLocalizer.value(shear))") }
    if let sst { facts.append("海面水温: \(TyphoonTextLocalizer.value(sst))") }
    if let outflow { facts.append("アウトフロー: \(TyphoonTextLocalizer.outflow(outflow))") }
    if let movement { facts.append("移動: \(TyphoonTextLocalizer.movement(movement))") }
    if let confidence { facts.append("予報信頼度: \(TyphoonTextLocalizer.confidence(confidence.prefixText(90)))") }
    return JTWCReasoning(
      title: title,
      sourceURL: sourceURL,
      rawText: normalized,
      keyFacts: facts,
      forecastDiscussion: discussion,
      shearText: shear.map(TyphoonTextLocalizer.value),
      sstText: sst.map(TyphoonTextLocalizer.value),
      outflowText: outflow.map(TyphoonTextLocalizer.outflow)
    )
  }
}

private extension TyphoonIntensityEnvironment {
  static func make(from reasoning: JTWCReasoning) -> TyphoonIntensityEnvironment {
    TyphoonIntensityEnvironment(
      imageURL: URL(string: "https://tropic.ssec.wisc.edu/real-time/westpac/winds/wgmswvir.GIF")!,
      productPageURL: URL(string: "https://tropic.ssec.wisc.edu/real-time/windmain.php?basin=westpac&sat=wgms&prod=wvir&zoom=&time=")!,
      products: [
        EnvironmentProduct(id: "upper", title: "上層風・水蒸気", url: URL(string: "https://tropic.ssec.wisc.edu/real-time/windmain.php?basin=westpac&sat=wgms&prod=wvir&zoom=&time=")!, systemImage: "wind"),
        EnvironmentProduct(id: "shear", title: "鉛直シアー", url: URL(string: "https://tropic.ssec.wisc.edu/real-time/windmain.php?basin=westpac&sat=wgms&prod=shr&zoom=&time=")!, systemImage: "arrow.up.and.down"),
        EnvironmentProduct(id: "divergence", title: "上層発散", url: URL(string: "https://tropic.ssec.wisc.edu/real-time/windmain.php?basin=westpac&sat=wgms&prod=dvrg&zoom=&time=")!, systemImage: "arrow.up.left.and.arrow.down.right"),
        EnvironmentProduct(id: "convergence", title: "下層収束", url: URL(string: "https://tropic.ssec.wisc.edu/real-time/windmain.php?basin=westpac&sat=wgms&prod=conv&zoom=&time=")!, systemImage: "arrow.down.right.and.arrow.up.left")
      ],
      factors: [
        EnvironmentFactor(id: "shear", title: "鉛直シアー", level: reasoning.shearText ?? "要確認", detail: "20ノットを超えて増加すると、眼・中心密集雲域の対称性が崩れやすく弱化要因になります。", systemImage: "arrow.up.and.down", tint: .orange),
        EnvironmentFactor(id: "sst", title: "海面水温・海洋熱容量", level: reasoning.sstText ?? "要確認", detail: "30度前後の高い海面水温は強度維持に有利ですが、海洋熱容量が低い海域に入ると急に効きが落ちます。", systemImage: "water.waves", tint: .blue),
        EnvironmentFactor(id: "outflow", title: "上層発散・アウトフロー", level: reasoning.outflowText ?? "要確認", detail: "上空への空気の逃げが強い場合は発達維持に有利です。片側だけ強い場合は、鉛直シアーによる換気阻害も見ます。", systemImage: "arrow.up.right.circle", tint: .green),
        EnvironmentFactor(id: "dry", title: "乾燥域巻き込み", level: "水蒸気画像で確認", detail: "水蒸気画像で西側・北側の乾燥域が内核へ近づくと、対流維持の阻害要因です。", systemImage: "sun.max.trianglebadge.exclamationmark", tint: .purple)
      ]
    )
  }
}

private extension StormSummary {
  func analysisMatches(selectionID: String) -> Bool {
    let normalized = selectionID
      .lowercased()
      .replacingOccurrences(of: "jtwc-", with: "")
      .replacingOccurrences(of: "jma-", with: "")
    let haystack = "\(id) \(displayName)"
      .lowercased()
      .replacingOccurrences(of: "jtwc-", with: "")
      .replacingOccurrences(of: "jma-", with: "")
    return !normalized.isEmpty && haystack.contains(normalized)
  }
}

private enum TyphoonTextLocalizer {
  static func stormTitle(_ value: String) -> String {
    let localized = replaceTerms(
      value,
      [
        ("SUPER TYPHOON", "スーパー台風"),
        ("TROPICAL DEPRESSION", "熱帯低気圧"),
        ("TROPICAL STORM", "熱帯暴風"),
        ("TYPHOON", "台風"),
        ("INVEST", "熱帯擾乱")
      ]
    )
    return localized
      .replacingOccurrences(of: #"\s+\([A-Z0-9 -]+\)"#, with: "", options: [.regularExpression])
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func scene(_ value: String) -> String {
    let upper = value.uppercased()
    if upper.contains("EYE") {
      return "眼あり"
    }
    if upper.contains("UNIFORM CDO") {
      return "均質な中心密集雲域"
    }
    if upper.contains("IRREGULAR CDO") {
      return "不規則な中心密集雲域"
    }
    if upper.contains("CDO") {
      return "中心密集雲域"
    }
    if upper.contains("CURVED") {
      return "曲線バンド"
    }
    if upper.contains("SHEAR") {
      return "シアーパターン"
    }
    if upper.contains("EMBEDDED") {
      return "埋没中心"
    }
    if upper.contains("BANDING") {
      return "バンド型"
    }
    return value
  }

  static func positioning(_ value: String) -> String {
    replaceTerms(
      value,
      [
        ("COMPUTER FORECAST INTERPOLATION", "数値予報補間"),
        ("ARCHER POSITIONING", "衛星自動測位"),
        ("FORECAST INTERPOLATION", "予報補間"),
        ("MICROWAVE", "マイクロ波"),
        ("SATELLITE", "衛星"),
        ("MANUAL", "手動"),
        ("FORECAST", "予報"),
        ("INTERPOLATION", "補間"),
        ("EXTRAPOLATION", "外挿"),
        ("POSITIONING", "測位")
      ]
    )
  }

  static func value(_ value: String) -> String {
    replaceTerms(
      value,
      [
        ("LOW TO MODERATE", "弱から中程度"),
        ("WEAK TO MODERATE", "弱から中程度"),
        ("LIGHT TO MODERATE", "弱から中程度"),
        ("MODERATE TO HIGH", "中程度から強い"),
        ("MODERATE TO STRONG", "中程度から強い"),
        ("LOW-MODERATE", "弱から中程度"),
        ("MODERATE-HIGH", "中程度から強い"),
        ("VERY HIGH", "非常に高い"),
        ("VERY LOW", "非常に低い"),
        ("UNFAVORABLE", "発達に不利"),
        ("MARGINALLY FAVORABLE", "やや有利"),
        ("MARGINAL", "ぎりぎり有利"),
        ("FAVORABLE", "発達に有利"),
        ("NEUTRAL", "中立"),
        ("MODERATE", "中程度"),
        ("MEDIUM", "中程度"),
        ("HIGH", "高い"),
        ("LOW", "低い"),
        ("POOR", "低い"),
        ("FAIR", "概ね良好"),
        ("GOOD", "良好"),
        ("ROBUST", "強い"),
        ("STRONG", "強い"),
        ("WEAK", "弱い"),
        ("RAPIDLY", "急速に"),
        ("SLOWLY", "ゆっくり"),
        ("STEADILY", "着実に"),
        ("EASTERLY", "東寄り"),
        ("WESTERLY", "西寄り"),
        ("NORTHERLY", "北寄り"),
        ("SOUTHERLY", "南寄り"),
        ("KNOTS", "ノット"),
        ("KTS", "ノット"),
        ("DEGREES CELSIUS", "℃"),
        ("CELSIUS", "℃")
      ]
    )
  }

  static func outflow(_ value: String) -> String {
    replaceTerms(
      TyphoonTextLocalizer.value(value),
      [
        ("DUAL CHANNEL", "二方向"),
        ("POLEWARD", "極方向"),
        ("EQUATORWARD", "赤道方向"),
        ("WESTWARD", "西向き"),
        ("EASTWARD", "東向き"),
        ("RADIAL", "放射状")
      ]
    )
  }

  static func movement(_ value: String) -> String {
    replaceTerms(
      TyphoonTextLocalizer.value(value),
      [
        ("NORTH-NORTHWESTWARD", "北北西"),
        ("WEST-NORTHWESTWARD", "西北西"),
        ("WEST-SOUTHWESTWARD", "西南西"),
        ("NORTH-NORTHEASTWARD", "北北東"),
        ("EAST-NORTHEASTWARD", "東北東"),
        ("EAST-SOUTHEASTWARD", "東南東"),
        ("SOUTH-SOUTHEASTWARD", "南南東"),
        ("SOUTH-SOUTHWESTWARD", "南南西"),
        ("NORTHWESTWARD", "北西"),
        ("NORTHEASTWARD", "北東"),
        ("SOUTHWESTWARD", "南西"),
        ("SOUTHEASTWARD", "南東"),
        ("NORTHWARD", "北"),
        ("SOUTHWARD", "南"),
        ("WESTWARD", "西"),
        ("EASTWARD", "東"),
        (" AT ", " ")
      ]
    )
  }

  static func confidence(_ value: String) -> String {
    replaceTerms(
      TyphoonTextLocalizer.value(value),
      [
        ("FORECAST", "予報"),
        ("TRACK", "進路"),
        ("INTENSITY", "強度"),
        ("OVERALL", "全体"),
        ("INITIAL", "初期"),
        ("POSITION", "位置"),
        ("HOURS", "時間"),
        ("HR", "時間"),
        ("TO", "から")
      ]
    )
  }

  static func forecastSummary(from text: String) -> String {
    var points: [String] = []
    if text.range(of: "LOW TO MODERATE VWS", options: .caseInsensitive) != nil ||
      text.range(of: "LOW TO MODERATE", options: .caseInsensitive) != nil {
      points.append("短期は弱から中程度の鉛直シアーで、強度維持に比較的有利です。")
    }
    if text.range(of: "STRONGER EASTERLY SHEAR", options: .caseInsensitive) != nil ||
      text.range(of: "INCREASED SHEAR", options: .caseInsensitive) != nil {
      points.append("その後は東寄りシアーの増加が弱化要因になります。")
    }
    if text.range(of: "WARM SST", options: .caseInsensitive) != nil ||
      text.range(of: "HIGH OHC", options: .caseInsensitive) != nil {
      points.append("暖かい海面水温と高い海洋熱容量は、当面の強度維持を支えます。")
    }
    if text.range(of: "ERC", options: .caseInsensitive) != nil ||
      text.range(of: "EYEWALL REPLACEMENT", options: .caseInsensitive) != nil {
      points.append("眼の壁置換サイクルの可能性があり、強度予想の不確実性を高めます。")
    }
    if text.range(of: "TAIWAN", options: .caseInsensitive) != nil ||
      text.range(of: "TERRAIN", options: .caseInsensitive) != nil {
      points.append("台湾付近の地形影響に入ると、循環が崩れて急速に弱まる可能性があります。")
    }
    if text.range(of: "POLEWARD", options: .caseInsensitive) != nil ||
      text.range(of: "NORTHWEST", options: .caseInsensitive) != nil {
      points.append("進路は西北西から北西寄りへ変わる可能性があり、リッジの強さが鍵です。")
    }
    if points.isEmpty {
      return "米軍合同台風警報センターの予報解説を取得しました。原文で進路・強度・環境場の変化を確認してください。"
    }
    return points.joined(separator: " ")
  }

  private static func replaceTerms(_ value: String, _ replacements: [(String, String)]) -> String {
    let replaced = replacements.reduce(value) { text, replacement in
      let trimmed = replacement.0.trimmingCharacters(in: .whitespacesAndNewlines)
      let escaped = NSRegularExpression.escapedPattern(for: trimmed)
        .replacingOccurrences(of: #"\ "#, with: #"\s+"#)
      let pattern = #"(?<![A-Za-z])\#(escaped)(?![A-Za-z])"#
      return text.replacingOccurrences(
        of: pattern,
        with: replacement.1,
        options: [.regularExpression, .caseInsensitive]
      )
    }
    return replaced
      .replacingOccurrences(of: #"\s+ノット"#, with: "ノット", options: .regularExpression)
      .replacingOccurrences(of: #"\s+℃"#, with: "℃", options: .regularExpression)
      .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private func firstMatch(_ pattern: String, in text: String) -> String? {
  guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
        let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
        match.numberOfRanges > 1,
        let range = Range(match.range(at: 1), in: text) else {
    return nil
  }
  return text[range].trimmingCharacters(in: .whitespacesAndNewlines)
}

private func firstDouble(_ pattern: String, in text: String) -> Double? {
  firstMatch(pattern, in: text).flatMap(Double.init)
}

private extension StringProtocol {
  func prefixText(_ count: Int) -> String {
    let value = String(prefix(count))
    return self.count > count ? value + "..." : value
  }
}

#Preview {
  NavigationStack {
    TyphoonAnalysisView()
  }
}
