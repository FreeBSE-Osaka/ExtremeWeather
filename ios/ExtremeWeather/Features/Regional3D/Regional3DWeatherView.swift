import CoreLocation
import Darwin
import SwiftUI
import UIKit

private enum RegionalForecastHorizon: String, CaseIterable, Identifiable {
  case day
  case week
  case twoWeeks

  var id: String { rawValue }

  var title: String {
    switch self {
    case .day: "24時間"
    case .week: "7日"
    case .twoWeeks: "14日"
    }
  }

  var forecastHours: [Int] {
    switch self {
    case .day:
      NOMADSGFSCloudStore.shortForecastHours
    case .week:
      [0, 3, 6, 9, 12, 18, 24, 36, 48]
        + Array(stride(from: 72, through: 168, by: 24))
    case .twoWeeks:
      [0, 3, 6, 9, 12, 18, 24, 36, 48]
        + Array(stride(from: 72, through: 336, by: 24))
    }
  }
}

struct Regional3DWeatherView: View {
  var officialCycloneFocus: RegionalTropicalCycloneCandidate? = nil
  var tourBriefing: ProfessionalForecastBriefing? = nil
  var autoStartsTour = false
  @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.japanese.rawValue

  private static let validTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "MM/dd HH:mm"
    return formatter
  }()

  private struct ModelLoadProgress: Equatable {
    var completed: Int
    var total: Int
    var currentForecastHour: Int?
    var fraction: Double
    var downloadedBytes: Int
    var runDate: Date
    var attempt: Int
    var attemptCount: Int
    var stage: RegionalWeatherLoadStage
    var stageCompleted: Int
    var stageTotal: Int

    var overallFraction: Double {
      switch stage {
      case .downloading:
        return min(0.77, 0.05 + fraction * 0.72)
      case .decoding:
        return min(0.97, 0.78 + fraction * 0.19)
      case .finalizing:
        return 0.99
      }
    }

    var stageTitle: String {
      switch stage {
      case .downloading: "予報データ取得中"
      case .decoding: "GRIB復号中"
      case .finalizing: "時系列を仕上げ中"
      }
    }
  }

  private enum LoadPhase: Equatable {
    case loading(ModelLoadProgress?)
    case restoringCache(Double, String)
    case preparingScene
    case loaded
    case cached
    case fallback(String)
  }

  private enum ObservationPhase: Equatable {
    case loading
    case loaded
    case cached
    case unavailable(String)
  }

  @State private var series = RegionalWeatherSeries.offlinePreview()
  @State private var selectedModel: RegionalForecastModel = .gfs
  @State private var selectedFrameIndex: Int = {
    #if DEBUG
    return max(
      Int(ProcessInfo.processInfo.environment["EXTREMEWEATHER_REGIONAL3D_FRAME_INDEX"] ?? "") ?? 0,
      0
    )
    #else
    return 0
    #endif
  }()
  @State private var didApplyDebugFrameIndex = false
  @State private var quality: Regional3DRenderQuality = .automatic
  @State private var rendererMode: Regional3DRendererMode = {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--realitykit-buildweek-storm-demo") {
      return .realityKit
    }
    switch ProcessInfo.processInfo.environment["EXTREMEWEATHER_REGIONAL3D_RENDERER"]?.lowercased() {
    case "metal": return .metalVolume
    case "realitykit": return .realityKit
    default: break
    }
    #endif
    return DevicePerformanceProfile.current.prefersLightRegional3D ? .metalVolume : .realityKit
  }()
  @State private var mapImage: UIImage?
  @State private var terrainGrid: Regional3DTerrainGrid?
  @State private var terrainStatusText = "地形データを準備中"
  @State private var localTerrainRequest: Regional3DLocalTerrainRequest?
  @State private var localSurface: Regional3DLocalSurface?
  @State private var localSurfaceStatusText: String?
  @State private var jmaSurfaceChart: Regional3DJMAWeatherChart?
  @State private var jmaSurfaceChartError: String?
  @State private var observation: RegionalHimawariObservation?
  @State private var nowcastObservation: RegionalJMANowcastObservation?
  @State private var nowcastObservationError: String?
  @State private var isLoadingNowcastObservation = false
  @State private var phase: LoadPhase = .loading(nil)
  @State private var observationPhase: ObservationPhase = .loading
  @State private var showsClouds = true
  @State private var showsObservation = true
  @State private var showsPrecipitation = true
  @AppStorage("regional3d.showsOrographicInfluence") private var showsOrographicInfluence = false
  @AppStorage("regional3d.showsWinterSnowCloudDiagnosis") private var showsWinterSnowCloudDiagnosis = false
  @State private var cameraMode: Regional3DCameraMode = {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--realitykit-buildweek-storm-demo") {
      return .flight
    }
    switch ProcessInfo.processInfo.environment["EXTREMEWEATHER_REGIONAL3D_CAMERA"]?.lowercased() {
    case "flight": return .flight
    case "cloud": return .cloud
    default: break
    }
    #endif
    return .overview
  }()
  @State private var isPlaying = false
  @State private var animationFraction: Float = 0
  @State private var cameraResetToken = 0
  @State private var cameraZoomCommand = 0
  @State private var cameraZoomDirection: Float = 0
  @State private var cameraDistance: Float = 3.25
  @State private var cameraYaw: Float = 0
  @State private var compositeCameraState = Regional3DCompositeCameraState()
  @State private var prefersDetailedMapForZoom = false
  @StateObject private var locationStore = Regional3DLocationStore()
  @StateObject private var networkMonitor = Regional3DNetworkMonitor()
  @AppStorage("regional3d.forecastHorizon") private var forecastHorizonRawValue = RegionalForecastHorizon.day.rawValue
  @AppStorage("regional3d.verticalScale") private var verticalScaleRawValue = Regional3DVerticalScale.actual.rawValue
  @AppStorage("regional3d.synopticOverlay") private var synopticOverlayRawValue = Regional3DSynopticOverlay.pressure.rawValue
  @AppStorage("regional3d.synopticOverlayDidMigrate") private var synopticOverlayDidMigrate = false
  @State private var usesCurrentLocationForFlight = false
  @State private var emphasizesCyclone = false
  @State private var locationAlertMessage: String?
  @State private var hasRenderableData = false
  @State private var detectedCycloneFocus: RegionalTropicalCycloneCandidate?
  @State private var pendingAcquisition: Regional3DAcquisitionPlan?
  @State private var modelLoadTask: Task<Void, Never>?
  @State private var modelLoadGeneration = UUID()
  @State private var showsAdvancedControls = false
  @State private var showsRendererRole = false
  @State private var showsVerticalSection = false
  @State private var showsModelComparison = false
  @State private var showsDisturbanceEvidence = false
  @State private var showsOfficialDisturbances = false
  @State private var showsObservationComparison = false
  @State private var appleMapTarget = Regional3DAppleMapTarget(
    title: "大阪・近畿（Flyover確認地点）",
    coordinate: CLLocationCoordinate2D(latitude: 34.6937, longitude: 135.5023),
    distance: 18_000,
    pitch: 68,
    heading: 0
  )
  @State private var appleWeatherPayload: Regional3DAppleWeatherPayload?
  @State private var showsAppleMap = false
  @State private var showsArcGISScene = false
  @State private var isUnityPresented = false
  @State private var unityLaunchFailureMessage: String?
  @State private var hybridCameraHandoff: Regional3DHybridCameraHandoff?
  @State private var hybridArrivalWeatherPayload: Regional3DAppleWeatherPayload?
  @State private var showsHybridArrivalBridge = false
  @State private var hybridArrivalBridgeOpacity = 0.0
  @State private var activeDemoScenario: Regional3DWeatherDemoScenario? = {
    #if DEBUG
    ProcessInfo.processInfo.arguments.contains("--realitykit-buildweek-storm-demo")
      ? .buildWeekStorm
      : nil
    #else
    nil
    #endif
  }()
  @State private var demoFrame: RegionalWeatherFrame? = {
    #if DEBUG
    ProcessInfo.processInfo.arguments.contains("--realitykit-buildweek-storm-demo")
      ? Regional3DWeatherDemoScenario.buildWeekStorm.makeFrame()
      : nil
    #else
    nil
    #endif
  }()
  @State private var officialDevelopmentOutlooks: [JTWCDevelopmentOutlook] = []
  @State private var selectedOfficialOutlookID: String?
  @State private var isLoadingOfficialOutlooks = true
  @State private var officialOutlookError: String?
  @State private var lastPhysicalSeries: RegionalWeatherSeries?
  @State private var lastAISeries: RegionalWeatherSeries?
  @StateObject private var tourSpeech = ForecastSpeechController()
  @State private var didAutoStartTour = false

  private var usesEnglish: Bool {
    appLanguageRaw == AppLanguage.english.rawValue
  }

  private func localized(_ japanese: String, _ english: String) -> String {
    usesEnglish ? english : japanese
  }

  var body: some View {
    let displayedFrame = renderedFrame
    let demoIsActive = activeDemoScenario != nil
    let displayedObservation = demoIsActive ? nil : observation
    let displayedNowcastObservation = demoIsActive ? nil : nowcastObservation
    let displayedNowcastObservationWeight: Float = demoIsActive ? 0 : nowcastObservationWeight
    let cycloneFocus = activeDemoScenario?.cycloneMarker
      ?? (emphasizesCyclone ? displayedCycloneFocus(for: displayedFrame) : nil)
    let flightCoordinate = activeDemoScenario?.focusCoordinate ?? currentFlightCoordinate
    let usesCompositeAtmosphere = rendererMode == .realityKit
      && cameraMode != .overview
      && activeDemoScenario == nil
      && (showsClouds || showsPrecipitation)
    let rendererIsCovered = showsAppleMap || showsArcGISScene || isUnityPresented
    VStack(spacing: 0) {
      ZStack(alignment: .top) {
        // Keep the CAMetalLayer-backed renderer mounted while presenting the
        // Apple Map. Removing an active ARView/MTKView in the same transaction
        // as fullScreenCover presentation can race SwiftUI's geometry-observer
        // teardown and crash in UIView._removeGeometryChangeObserver.
        if isUnityPresented {
          // Unity owns the foreground Metal surface.  Unmount the Swift
          // renderer after first suspending it so both engines do not retain
          // full-size color/depth buffers at the same time.
          Color.black
            .ignoresSafeArea()
            .accessibilityHidden(true)
        } else if !hasRenderableData {
          Regional3DInitialLoadingView(
            modelName: modelShortName,
            progress: initialLoadProgress,
            status: initialLoadStatus
          )
        } else if rendererMode == .realityKit {
          Regional3DRealityKitView(
            frame: displayedFrame,
            cycloneFocus: cycloneFocus,
            observation: displayedObservation,
            mapImage: mapImage,
            terrainGrid: terrainGrid,
            localSurface: demoIsActive
              ? nil
              : (synopticOverlay == .none ? localSurface : nil),
            quality: effectiveQuality,
            showsClouds: showsClouds && !usesCompositeAtmosphere,
            showsObservation: showsObservation && !demoIsActive,
            showsPrecipitation: showsPrecipitation && !usesCompositeAtmosphere,
            showsOrographicInfluence: showsOrographicInfluence,
            showsWinterSnowCloudDiagnosis: showsWinterSnowCloudDiagnosis,
            isDemoWeather: activeDemoScenario != nil,
            cameraMode: $cameraMode,
            cameraHandoff: hybridCameraHandoff,
            preferredFlightCoordinate: flightCoordinate,
            showsPreferredFlightMarker: activeDemoScenario == nil,
            compositeCameraState: compositeCameraState,
            cameraResetToken: cameraResetToken,
            cameraZoomCommand: cameraZoomCommand,
            cameraZoomDirection: cameraZoomDirection,
            verticalScale: verticalScale,
            nowcastObservationWeight: displayedNowcastObservationWeight,
            isRenderingSuspended: rendererIsCovered,
            cameraYaw: $cameraYaw,
            cameraDistance: $cameraDistance,
            prefersDetailedMap: $prefersDetailedMapForZoom,
            localTerrainRequest: $localTerrainRequest
          )
          .ignoresSafeArea(edges: .horizontal)
          if usesCompositeAtmosphere {
            Regional3DMetalAtmosphereOverlay(
              frame: displayedFrame,
              cycloneFocus: cycloneFocus,
              observation: displayedObservation,
              nowcast: displayedNowcastObservation,
              quality: effectiveQuality,
              showsClouds: showsClouds,
              showsObservation: showsObservation && !demoIsActive,
              showsPrecipitation: showsPrecipitation,
              cameraMode: cameraMode,
              verticalScale: verticalScale,
              nowcastObservationWeight: displayedNowcastObservationWeight,
              isRenderingSuspended: rendererIsCovered,
              compositeCameraState: compositeCameraState
            )
            .ignoresSafeArea(edges: .horizontal)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
          }
        } else {
          Regional3DMetalVolumeView(
            frame: displayedFrame,
            cycloneFocus: cycloneFocus,
            observation: displayedObservation,
            nowcast: displayedNowcastObservation,
            mapImage: mapImage,
            quality: effectiveQuality,
            showsClouds: showsClouds,
            showsObservation: showsObservation && !demoIsActive,
            showsPrecipitation: showsPrecipitation,
            cameraMode: cameraMode,
            preferredFlightCoordinate: flightCoordinate,
            cameraResetToken: cameraResetToken,
            cameraZoomCommand: cameraZoomCommand,
            cameraZoomDirection: cameraZoomDirection,
            verticalScale: verticalScale,
            nowcastObservationWeight: displayedNowcastObservationWeight,
            isRenderingSuspended: rendererIsCovered,
            cameraYaw: $cameraYaw,
            cameraDistance: $cameraDistance,
            prefersDetailedMap: $prefersDetailedMapForZoom
          )
          .ignoresSafeArea(edges: .horizontal)
        }

        VStack(spacing: 8) {
          HStack(spacing: 8) {
            modelMenu
            rendererMenu
            Spacer()
            quickLayersMenu
            cameraZoomControls
            performanceMenu
            Button {
              showsAdvancedControls.toggle()
            } label: {
              Label(localized("操作", "Controls"), systemImage: "slider.horizontal.3")
                .font(.caption.weight(.semibold))
                .labelStyle(.iconOnly)
                .frame(minWidth: 48, minHeight: 30)
            }
            .buttonStyle(Regional3DControlButtonStyle())
            .contentShape(Rectangle())
            .accessibilityLabel(localized("3D詳細操作を表示", "Show 3D controls"))
          }

          timeDomainBanner(frame: displayedFrame)

          if activeDemoScenario == nil {
            HStack {
              Spacer(minLength: 0)
              Button {
                presentBuildWeekStormDemo()
              } label: {
                Label(
                  localized("Build Week 荒天デモ", "Build Week Severe Weather"),
                  systemImage: "cloud.bolt.rain.fill"
                )
                  .font(.caption2.weight(.bold))
                  .padding(.horizontal, 11)
                  .frame(height: 30)
                  .background(.orange.opacity(0.88), in: Capsule())
                  .foregroundStyle(.black)
              }
              .buttonStyle(.plain)
              .accessibilityLabel(localized(
                "合成気象によるBuild Week荒天デモを開く",
                "Open the synthetic Build Week severe-weather demo"
              ))
            }
          }

          if hybridCameraHandoff != nil {
            HStack(spacing: 8) {
              Label("高高度3D（角度自由）", systemImage: "globe.asia.australia.fill")
                .font(.caption.weight(.semibold))
              Spacer(minLength: 4)
              Button("Apple近景へ") {
                presentApple3DMap()
              }
              .font(.caption.weight(.semibold))
              .buttonStyle(.bordered)
              .tint(.cyan)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black.opacity(0.72), in: Capsule())
            .foregroundStyle(.white)
            .transition(.move(edge: .top).combined(with: .opacity))
          }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
      }
      .frame(maxHeight: .infinity)
      .overlay(alignment: .bottomLeading) {
        layerLegend(
          frame: displayedFrame,
          cycloneFocus: cycloneFocus,
          showsCurrentLocation: activeDemoScenario == nil && currentFlightCoordinate != nil
        )
          .padding(12)
      }
      .overlay(alignment: .bottomTrailing) {
        compassIndicator
          .padding(12)
      }
      .overlay(alignment: .bottom) {
        if showsAdvancedControls {
          advancedControlsSheet
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(20)
        }
      }

      if let tourBriefing {
        tourControls(briefing: tourBriefing)
          .padding(.horizontal, 14)
          .padding(.top, 8)
          .background(.bar)
      }

      if let activeDemoScenario {
        demoControls(scenario: activeDemoScenario)
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .background(.bar)
      } else {
        timelineControls(frame: displayedFrame)
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .background(.bar)
      }
    }
    .background(Color(red: 0.035, green: 0.055, blue: 0.085))
    .overlay {
      if showsHybridArrivalBridge {
        Regional3DHighAltitudeTransitionView(
          weather: hybridArrivalWeatherPayload,
          progress: 1
        )
        .opacity(hybridArrivalBridgeOpacity)
        .allowsHitTesting(false)
        .ignoresSafeArea()
        .zIndex(200)
      }
    }
    .navigationTitle(localized("西太平洋3D気象", "Western Pacific 3D Weather"))
    .navigationBarTitleDisplayMode(.inline)
    .toolbarColorScheme(.dark, for: .navigationBar)
    .toolbarBackground(Color(red: 0.035, green: 0.055, blue: 0.085), for: .navigationBar)
    .toolbarBackground(.visible, for: .navigationBar)
    .task {
      migrateSynopticOverlayIfNeeded()
      await prepareInitialModelData()
      startTourIfNeeded()
    }
    .task {
      await loadObservation()
    }
    .task {
      await loadNowcastObservation()
    }
    .task {
      await loadJMASurfaceChart()
    }
    .task {
      await loadOfficialDevelopmentOutlooks()
    }
    .task(id: mapQualityToken) {
      await loadMapSnapshot()
    }
    .task(id: terrainLoadToken) {
      await loadTerrainIfNeeded()
    }
    .task(id: localTerrainLoadToken) {
      await loadLocalSurfaceIfNeeded()
    }
    .task(id: cycloneDetectionToken) {
      await detectCycloneFocus()
    }
    .onChange(of: locationStore.currentLocation?.timestamp) { _, _ in
      guard usesCurrentLocationForFlight else { return }
      if currentFlightCoordinate != nil {
        cameraMode = .flight
        cameraResetToken += 1
      } else if locationStore.currentLocation != nil {
        usesCurrentLocationForFlight = false
        locationAlertMessage = "現在地は西太平洋3D気象の表示範囲外です。"
      }
    }
    .onChange(of: locationStore.state) { _, state in
      switch state {
      case .denied:
        usesCurrentLocationForFlight = false
        locationAlertMessage = "設定で位置情報の利用を許可してください。"
      case .failed(let message):
        usesCurrentLocationForFlight = false
        locationAlertMessage = message
      default:
        break
      }
    }
    .alert("現在地を利用できません", isPresented: Binding(
      get: { locationAlertMessage != nil },
      set: { if !$0 { locationAlertMessage = nil } }
    )) {
      Button("閉じる", role: .cancel) {}
    } message: {
      Text(locationAlertMessage ?? "位置情報を確認できませんでした。")
    }
    .alert("描画方式の役割", isPresented: $showsRendererRole) {
      Button("閉じる", role: .cancel) {}
    } message: {
      Text("RealityKitは地図と一体化した雲面・立体メッシュ・操作性重視です。Metalは体積雲、密度の連続性、雲中視点と高品質表示を担当します。両者は用途が異なるため完全一致を前提にしません。")
    }
    .sheet(item: $pendingAcquisition) { plan in
      Regional3DAcquisitionConfirmationView(
        plan: plan,
        network: networkMonitor.snapshot,
        quality: $quality,
        onCancel: { pendingAcquisition = nil },
        onStart: { startAcquisition(plan) }
      )
      .presentationDetents([.medium, .large])
    }
    .sheet(isPresented: $showsVerticalSection) {
      Regional3DVerticalSectionView(frame: renderedFrame)
    }
    .sheet(isPresented: $showsModelComparison) {
      if let physical = comparisonPhysicalSeries, let ai = comparisonAISeries {
        Regional3DModelComparisonView(
          physical: physical,
          ai: ai,
          targetValidTime: selectedFrame.validTime
        )
      } else {
        NavigationStack {
          ContentUnavailableView(
            "比較データが未取得です",
            systemImage: "rectangle.split.2x1",
            description: Text("GFSまたはECMWF IFSと、ECMWF AIFSを一度ずつ取得してください。")
          )
          .navigationTitle("物理モデル × AIモデル")
          .navigationBarTitleDisplayMode(.inline)
        }
      }
    }
    .sheet(isPresented: $showsDisturbanceEvidence) {
      if let candidate = disturbanceEvidenceCandidate {
        Regional3DDisturbanceEvidenceView(
          candidate: candidate,
          frame: selectedFrame,
          model: selectedModel
        )
      }
    }
    .sheet(isPresented: $showsOfficialDisturbances) {
      Regional3DOfficialDisturbanceView(
        outlooks: officialDevelopmentOutlooks,
        selectedID: $selectedOfficialOutlookID,
        isLoading: isLoadingOfficialOutlooks,
        errorMessage: officialOutlookError,
        onRefresh: { await loadOfficialDevelopmentOutlooks() }
      )
    }
    .sheet(isPresented: $showsObservationComparison) {
      Regional3DObservationComparisonView(
        series: series,
        selectedFrame: selectedFrame,
        himawari: observation,
        nowcast: nowcastObservation,
        terrainGrid: terrainGrid,
        modelName: modelShortName
      )
    }
    .fullScreenCover(isPresented: $showsAppleMap, onDismiss: {
      appleWeatherPayload = nil
      finishHybridHighAltitudeArrivalIfNeeded()
    }) {
      // The destination must never be conditionally empty. A Menu dismissal
      // and full-screen presentation can be committed in adjacent SwiftUI
      // transactions; an optional target briefly becoming nil used to leave a
      // completely white cover with no close control.
      Regional3DAppleMapView(
        target: appleMapTarget,
        weather: appleWeatherPayload,
        onHighAltitudeHandoff: activateHybridHighAltitude
      )
    }
    .fullScreenCover(isPresented: $showsArcGISScene) {
      Regional3DArcGISSceneView(
        target: appleMapTarget,
        frame: displayedFrame,
        cycloneFocus: cycloneFocus,
        observation: showsObservation ? displayedObservation : nil,
        nowcast: showsPrecipitation ? displayedNowcastObservation : nil,
        quality: effectiveQuality,
        showsClouds: showsClouds,
        showsPrecipitation: showsPrecipitation,
        nowcastObservationWeight: displayedNowcastObservationWeight,
        isDemoWeather: demoIsActive,
        usesBuildWeekStormVolume: activeDemoScenario == .buildWeekStorm,
        demoTitle: activeDemoScenario?.shortTitle
      )
    }
    .alert(
      "Unity Live 3D",
      isPresented: Binding(
        get: { unityLaunchFailureMessage != nil },
        set: { isPresented in
          if !isPresented {
            unityLaunchFailureMessage = nil
          }
        }
      )
    ) {
      Button("OK", role: .cancel) {
        unityLaunchFailureMessage = nil
      }
    } message: {
      Text(unityLaunchFailureMessage ?? "")
    }
    .onReceive(
      NotificationCenter.default.publisher(
        for: Notification.Name("ExtremeWeatherUnityDidDismiss")
      )
    ) { _ in
      isUnityPresented = false
    }
    .task {
#if DEBUG
      let arguments = ProcessInfo.processInfo.arguments
      if arguments.contains("--realitykit-buildweek-storm-demo") {
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, activeDemoScenario == nil else { return }
        startDemoScenario(.buildWeekStorm)
      } else if arguments.contains("--arcgis-buildweek-storm-demo")
        || arguments.contains("--arcgis-buildweek-canopy-test")
        || arguments.contains("--arcgis-buildweek-cloud-tour-test") {
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, !showsArcGISScene else { return }
        presentBuildWeekStormDemo()
      } else if arguments.contains("--arcgis-hokkaido-test")
        || arguments.contains("--arcgis-hokkaido-flight-test")
        || arguments.contains("--arcgis-hokkaido-cloud-test")
        || arguments.contains("--arcgis-hokkaido-animation-test") {
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, !showsArcGISScene else { return }
        presentArcGIS3DScene()
      }
#endif
    }
    .task(id: isPlaying) {
      guard isPlaying else { return }
      while !Task.isCancelled {
        guard series.frames.count > 1 else { return }
        if selectedFrameIndex >= series.frames.count - 1 {
          try? await Task.sleep(for: .seconds(0.65))
          guard !Task.isCancelled, isPlaying else { return }
          selectedFrameIndex = 0
          animationFraction = 0
          continue
        }

        let stepCount = playbackInterpolationSteps
        let stepDuration = 1.15 / Double(stepCount)
        for step in 1...stepCount {
          try? await Task.sleep(for: .seconds(stepDuration))
          guard !Task.isCancelled, isPlaying else { return }
          animationFraction = Float(step) / Float(stepCount)
        }
        selectedFrameIndex += 1
        animationFraction = 0
      }
    }
    .onChange(of: tourSpeech.currentSectionID) { _, sectionID in
      guard let sectionID,
            let section = tourBriefing?.sections.first(where: { $0.id == sectionID }) else {
        return
      }
      applyTourSection(section)
    }
    .onDisappear {
      isPlaying = false
      animationFraction = 0
      showsAdvancedControls = false
      modelLoadGeneration = UUID()
      modelLoadTask?.cancel()
      modelLoadTask = nil
      tourSpeech.stop()
    }
  }

  private func displayedCycloneFocus(
    for frame: RegionalWeatherFrame
  ) -> RegionalTropicalCycloneCandidate? {
    // The analysis screen already owns the official current fix. Keep that fix
    // for +0h instead of replacing it with the strongest unrelated GFS vortex.
    // Forecast frames remain model-derived so a current observation is not
    // misrepresented as an official future track.
    if frame.forecastHour == 0 {
      if let outlook = selectedOfficialDevelopmentOutlook {
        return RegionalTropicalCycloneCandidate(
          latitude: outlook.latitude,
          longitude: outlook.longitude,
          confidence: 1,
          cyclonicVorticity: 0,
          isOfficial: true,
          markerTitle: "JTWC \(outlook.investID) \(outlook.likelihood.title)"
        )
      }
      if let officialCycloneFocus { return officialCycloneFocus }
    }
    return detectedCycloneFocus
  }

  private var disturbanceEvidenceCandidate: RegionalTropicalCycloneCandidate? {
    if selectedFrame.forecastHour == 0 {
      if let official = displayedCycloneFocus(for: selectedFrame), official.isOfficial {
        return official
      }
    }
    return detectedCycloneFocus
  }

  private var selectedOfficialDevelopmentOutlook: JTWCDevelopmentOutlook? {
    if let selectedOfficialOutlookID,
       let selected = officialDevelopmentOutlooks.first(where: { $0.id == selectedOfficialOutlookID }) {
      return selected
    }
    return officialDevelopmentOutlooks.max {
      if $0.likelihood == $1.likelihood { return $0.issuedAt < $1.issuedAt }
      return $0.likelihood < $1.likelihood
    }
  }

  private var selectedFrame: RegionalWeatherFrame {
    series.frames[min(max(selectedFrameIndex, 0), max(series.frames.count - 1, 0))]
  }

  private var renderedFrame: RegionalWeatherFrame {
    if let demoFrame { return demoFrame }
    guard playbackInterpolationSteps > 1,
          animationFraction > 0,
          selectedFrameIndex + 1 < series.frames.count else {
      return selectedFrame
    }
    return selectedFrame.interpolated(
      to: series.frames[selectedFrameIndex + 1],
      fraction: animationFraction
    )
  }

  private var playbackInterpolationSteps: Int {
    // A RealityKit frame owns generated meshes and textures. Rebuilding those
    // several times between every forecast time blocks gestures and can spike
    // memory. Metal can interpolate cheaply in its shader; RealityKit advances
    // once per source frame and keeps interaction responsive.
    if rendererMode == .realityKit {
      return 1
    }
    return switch effectiveQuality {
    case .automatic: 3
    case .detailed: 5
    case .light: 1
    }
  }

  private var effectiveQuality: Regional3DRenderQuality {
    if quality == .automatic, DevicePerformanceProfile.current.prefersLightRegional3D {
      return .light
    }
    return quality
  }

  private var effectiveMapQuality: Regional3DRenderQuality {
    guard quality == .automatic else { return effectiveQuality }
    if cameraMode == .flight || cameraMode == .cloud || prefersDetailedMapForZoom {
      return .detailed
    }
    return effectiveQuality
  }

  private var mapQualityToken: String {
    "\(rendererMode.rawValue)|\(effectiveMapQuality.rawValue)|\(synopticOverlay.rawValue)|\(selectedFrame.forecastHour)|\(series.runDate.timeIntervalSince1970)|\(jmaSurfaceChart?.validTime.timeIntervalSince1970 ?? 0)"
  }

  private var terrainLoadToken: String {
    rendererMode == .realityKit
      ? "gsi-v4|\(effectiveQuality.rawValue)"
      : "terrain-inactive"
  }

  private var localTerrainLoadToken: String {
    guard activeDemoScenario == nil,
          rendererMode == .realityKit,
          let localTerrainRequest else {
      return "local-terrain-inactive"
    }
    return "\(localTerrainRequest.cacheKey)|\(synopticOverlay.rawValue)"
  }

  private var currentLoadProgress: ModelLoadProgress? {
    if case .loading(let progress) = phase { return progress }
    return nil
  }

  private var initialLoadStatus: String {
    if phase == .preparingScene {
      return "3D雲メッシュを構築中"
    }
    if case .restoringCache(_, let message) = phase {
      return message
    }
    return progressText(currentLoadProgress)
  }

  private var initialLoadProgress: Double? {
    if phase == .preparingScene { return 0.96 }
    if case .restoringCache(let fraction, _) = phase { return fraction }
    return currentLoadProgress?.overallFraction ?? 0.02
  }

  private var quickLayersMenu: some View {
    Menu {
      Toggle(isOn: $showsClouds) {
        Label(localized("雲", "Clouds"), systemImage: "cloud.fill")
      }
      Toggle(isOn: $showsObservation) {
        Label(localized("ひまわり実況", "Himawari Nowcast"), systemImage: "antenna.radiowaves.left.and.right")
      }
      Toggle(isOn: $showsPrecipitation) {
        Label(localized("降水", "Precipitation"), systemImage: "cloud.rain.fill")
      }
      Toggle(isOn: $showsOrographicInfluence) {
        Label("山地上昇（推定）", systemImage: "mountain.2.fill")
      }
      .disabled(
        rendererMode != .realityKit
          || terrainGrid == nil
          || renderedFrame.verticalCloudFields == nil
      )
      Toggle(isOn: Binding(
        get: { showsWinterSnowCloudDiagnosis },
        set: { value in
          showsWinterSnowCloudDiagnosis = value
          if value { showsOrographicInfluence = false }
        }
      )) {
        Label("冬型雪雲（診断）", systemImage: "snowflake")
      }
      .disabled(
        rendererMode != .realityKit
          || terrainGrid == nil
          || renderedFrame.verticalCloudFields == nil
      )
      Toggle(isOn: $emphasizesCyclone) {
        Label("擾乱マーカー", systemImage: "tropicalstorm")
      }
    } label: {
      Label(localized("表示", "Layers"), systemImage: "square.3.layers.3d")
        .font(.caption.weight(.semibold))
        .labelStyle(.iconOnly)
        .frame(minHeight: 30)
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel(localized("表示レイヤー", "Display layers"))
  }

  private var advancedControlsSheet: some View {
    VStack(spacing: 0) {
      HStack {
        Label("3D操作", systemImage: "slider.horizontal.3")
          .font(.headline)
        Spacer()
        Button {
          showsAdvancedControls = false
        } label: {
          Label("閉じる", systemImage: "xmark.circle.fill")
            .labelStyle(.titleAndIcon)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("3D操作を閉じる")
      }
      .padding(.horizontal, 16)

      ScrollView {
        VStack(spacing: 14) {
          advancedLaunchControls
          advancedViewpointControls
          advancedLayerControls
          advancedControlsFootnotes
        }
        .padding()
      }
    }
    .frame(maxWidth: 460, maxHeight: 330)
    .padding(.top, 4)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .stroke(.white.opacity(0.16), lineWidth: 1)
    }
    .shadow(color: .black.opacity(0.42), radius: 20, y: 10)
  }

  // Keep each section type-erased at the sheet boundary. On iOS 17.6 the
  // previous single, deeply nested ViewBuilder type overflowed the Swift
  // runtime metadata decoder when the operation panel was first presented.
  private var advancedLaunchControls: AnyView {
    AnyView(
      VStack(spacing: 10) {
        Button {
          presentUnityLive3D()
        } label: {
          HStack(spacing: 12) {
            Image(systemName: "cube.transparent.fill")
              .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 2) {
              Text("Unity Live 3D")
                .font(.subheadline.weight(.bold))
              Text("ひまわり実況に合わせた雲中飛行プレビュー")
                .font(.caption2)
                .opacity(0.86)
            }
            Spacer()
            Image(systemName: "arrow.up.forward.app.fill")
          }
          .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        .buttonStyle(.borderedProminent)
        .tint(.cyan)
        .accessibilityLabel("Unity Live 3D気象画面を開く")

        Button {
          presentUnityStormReplay()
        } label: {
          HStack(spacing: 12) {
            Image(systemName: "cloud.bolt.rain.fill")
              .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 2) {
              Text("Build Week 荒天リプレイ")
                .font(.subheadline.weight(.bold))
              Text("HISTORICAL RECONSTRUCTION / 実況・予報ではありません")
                .font(.caption2)
                .opacity(0.86)
            }
            Spacer()
            Image(systemName: "arrow.up.forward.app.fill")
          }
          .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        .buttonStyle(.borderedProminent)
        .tint(.orange)
        .accessibilityLabel("Build Week用の合成荒天3Dリプレイを開く")
      }
    )
  }

  private var advancedViewpointControls: AnyView {
    AnyView(
      GroupBox("視点") {
        VStack(spacing: 12) {
          Picker("視点モード", selection: $cameraMode) {
            Label("俯瞰", systemImage: "map").tag(Regional3DCameraMode.overview)
            Label("遊覧", systemImage: "airplane").tag(Regional3DCameraMode.flight)
            Label("雲中", systemImage: "cloud.fog").tag(Regional3DCameraMode.cloud)
          }
          .pickerStyle(.segmented)

          HStack(spacing: 10) {
            iconButton(
              systemName: locationButtonSystemName,
              accessibilityLabel: usesCurrentLocationForFlight ? "現在地遊覧を終了" : "GPS現在地から遊覧",
              isActive: usesCurrentLocationForFlight && currentFlightCoordinate != nil
            ) {
              toggleCurrentLocationFlight()
            }
            iconButton(systemName: "viewfinder", accessibilityLabel: "視点をリセット") {
              cameraResetToken += 1
            }
            Spacer()
          }
        }
        .padding(.top, 6)
      }
    )
  }

  private var advancedLayerControls: AnyView {
    AnyView(
      GroupBox("立体表示・天気図") {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 10) {
            qualityMenu
            verticalScaleMenu
            synopticOverlayMenu
            Spacer()
          }
          HStack(spacing: 10) {
            quickLayersMenu
            analysisMenu
            Button {
              showsRendererRole = true
            } label: {
              Label("描画方式", systemImage: "info.circle")
                .font(.caption2.weight(.semibold))
            }
            .buttonStyle(Regional3DControlButtonStyle())
            Spacer()
          }
          HStack(spacing: 10) {
            Button {
              presentApple3DMap()
            } label: {
              Label("Apple 3D", systemImage: "map.fill")
                .font(.caption2.weight(.semibold))
            }
            .buttonStyle(Regional3DControlButtonStyle())
            .accessibilityLabel("Apple 3D地図を開く")

            Button {
              presentArcGIS3DScene()
            } label: {
              Label("ArcGIS 3D 試験", systemImage: "globe.asia.australia.fill")
                .font(.caption2.weight(.semibold))
            }
            .buttonStyle(Regional3DControlButtonStyle())
            .accessibilityLabel("ArcGIS 3D試験画面を開く")

            demoScenarioMenu
            Spacer()
          }
        }
        .padding(.top, 6)
      }
    )
  }

  private var advancedControlsFootnotes: AnyView {
    AnyView(
      VStack(alignment: .leading, spacing: 10) {
        Text("1本指: 移動  •  2本指: 角度/回転  •  ひねる: 回転  •  ピンチ: ズーム")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)

        HStack(spacing: 6) {
          Image(systemName: terrainGrid == nil ? "mountain.2" : "checkmark.circle.fill")
          Text(localSurfaceStatusText ?? terrainStatusText)
          if terrainGrid != nil {
            Link("出典", destination: Regional3DTerrainGrid.sourceURL)
          }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)

        HStack(spacing: 6) {
          Image(systemName: "globe.asia.australia.fill")
          Text("遠景地図面: \(Regional3DPublicMapProvider.sourceTitle)")
          Link("出典", destination: Regional3DPublicMapProvider.sourceURL)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)

        if localSurface != nil {
          HStack(spacing: 6) {
            Image(systemName: "camera.macro")
            Text("接近地表: \(Regional3DLocalMapSnapshotProvider.sourceTitle)")
            Link("出典", destination: Regional3DLocalMapSnapshotProvider.sourceURL)
          }
          .font(.caption2)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
        }

        if showsOrographicInfluence {
          Label(
            "山地上昇は700hPa風・湿度とDEM斜面から求めた可視化推定です",
            systemImage: "exclamationmark.triangle"
          )
          .font(.caption2)
          .foregroundStyle(.orange)
          .frame(maxWidth: .infinity, alignment: .leading)
        }

        if showsWinterSnowCloudDiagnosis {
          Label(
            "冬型雪雲は850/700hPa気温・700hPa風/湿度・降水・雲量・DEM斜面を統合した診断です。降雪実況や公式予報そのものではありません",
            systemImage: "snowflake"
          )
          .font(.caption2)
          .foregroundStyle(.cyan)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    )
  }

  private var modelMenu: some View {
    Menu {
      Button {
        Task { await requestAcquisition(model: .gfs, horizon: forecastHorizon, reason: "予報モデルを切り替えます") }
      } label: {
        Label("GFS 0.25°", systemImage: selectedModel == .gfs ? "checkmark" : "globe")
      }
      Button {
        Task { await requestAcquisition(model: .ecmwfIFS, horizon: forecastHorizon, reason: "予報モデルを切り替えます") }
      } label: {
        Label("ECMWF IFS 0.25°（湿度・風）", systemImage: selectedModel == .ecmwfIFS ? "checkmark" : "globe.europe.africa")
      }
      Button {
        Task { await requestAcquisition(model: .ecmwfAIFS, horizon: forecastHorizon, reason: "AI予報モデルへ切り替えます") }
      } label: {
        Label("ECMWF AIFS Single v2（AI・6時間刻み）", systemImage: selectedModel == .ecmwfAIFS ? "checkmark" : "brain.head.profile")
      }
    } label: {
      Label(modelShortName, systemImage: "square.stack.3d.up.fill")
        .font(.caption.weight(.semibold))
        .labelStyle(.iconOnly)
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel("予報モデル")
  }

  private var forecastHorizonMenu: some View {
    Menu {
      ForEach(RegionalForecastHorizon.allCases) { option in
        Button {
          Task { await requestAcquisition(model: selectedModel, horizon: option, reason: "予想範囲を変更します") }
        } label: {
          Label(option.title, systemImage: option == forecastHorizon ? "checkmark" : "calendar")
        }
      }
    } label: {
      Label(forecastHorizon.title, systemImage: "calendar.badge.clock")
        .font(.caption.weight(.semibold))
    }
    .buttonStyle(.bordered)
    .accessibilityLabel("予想範囲: \(forecastHorizon.title)")
  }

  private var qualityMenu: some View {
    Menu {
      ForEach(Regional3DRenderQuality.allCases) { option in
        Button {
          quality = option
        } label: {
          Label(option.title, systemImage: quality == option ? "checkmark" : option.systemImage)
        }
      }
    } label: {
      Image(systemName: quality.systemImage)
        .frame(width: 22, height: 22)
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel("描画品質: \(quality.title)")
  }

  private var rendererMenu: some View {
    Menu {
      Button {
        rendererMode = .realityKit
      } label: {
        Label("RealityKit（雲面・操作重視）", systemImage: rendererMode == .realityKit ? "checkmark" : "cube.fill")
      }
      Button {
        rendererMode = .metalVolume
      } label: {
        Label("Metal（体積雲・雲中重視）", systemImage: rendererMode == .metalVolume ? "checkmark" : "cube.transparent")
      }
      Divider()
      Button {
        presentApple3DMap()
      } label: {
        Label("Apple 3D地図を開く", systemImage: "map.fill")
      }
      Button {
        presentArcGIS3DScene()
      } label: {
        Label("ArcGIS 3Dを試す", systemImage: "globe.asia.australia.fill")
      }
    } label: {
      Image(systemName: rendererMode == .realityKit ? "cube.fill" : "cube.transparent")
        .frame(width: 22, height: 22)
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel(rendererMode == .realityKit ? "描画方式: RealityKit" : "描画方式: Metal体積雲")
  }

  private var cameraZoomControls: some View {
    HStack(spacing: 0) {
      Button {
        issueZoom(inward: false)
      } label: {
        Image(systemName: "minus")
          .frame(width: 27, height: 30)
      }
      .accessibilityLabel("ズームアウト")

      Text(cameraZoomScaleText)
        .font(.system(size: 8, weight: .bold, design: .rounded))
        .monospacedDigit()
        .frame(width: 34)
        .accessibilityLabel("表示倍率 \(cameraZoomScaleText)")

      Button {
        issueZoom(inward: true)
      } label: {
        Image(systemName: "plus")
          .frame(width: 27, height: 30)
      }
      .accessibilityLabel("ズームイン")
    }
    .buttonStyle(.plain)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 7))
  }

  private var performanceMenu: some View {
    Regional3DPerformanceIndicator(qualityTitle: effectiveQuality.title)
  }

  private var cameraZoomScaleText: String {
    let reference: Float = cameraMode == .overview ? 3.25 : (cameraMode == .cloud ? 0.20 : 0.95)
    let scale = min(max(reference / max(cameraDistance, 0.01), 0.2), 9.9)
    return String(format: "×%.1f", scale)
  }

  private var demoScenarioMenu: some View {
    Menu {
      if activeDemoScenario != nil {
        Button {
          stopDemoScenario()
        } label: {
          Label(
            localized("実データへ戻る", "Return to Live Data"),
            systemImage: "arrow.uturn.backward.circle"
          )
        }
        Divider()
      }
      ForEach(Regional3DWeatherDemoScenario.allCases) { scenario in
        Button {
          startDemoScenario(scenario)
        } label: {
          Label(
            usesEnglish ? scenario.englishTitle : scenario.title,
            systemImage: activeDemoScenario == scenario ? "checkmark" : scenario.systemImage
          )
        }
      }
      Divider()
      Text(localized(
        "デモは実際の実況・予報ではありません",
        "Demo data is not a live observation or forecast"
      ))
    } label: {
      Label(
        activeDemoScenario.map { usesEnglish ? $0.englishShortTitle : $0.shortTitle }
          ?? localized("デモ気象", "Demo Weather"),
        systemImage: activeDemoScenario?.systemImage ?? "sparkles"
      )
      .font(.caption2.weight(.semibold))
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel(localized("雨・風・雪のデモ気象を選択", "Select a demo weather scenario"))
  }

  private func startDemoScenario(_ scenario: Regional3DWeatherDemoScenario) {
    isPlaying = false
    animationFraction = 0
    demoFrame = scenario.makeFrame()
    activeDemoScenario = scenario
    rendererMode = .realityKit
    cameraMode = .flight
    showsClouds = true
    showsObservation = false
    showsPrecipitation = true
    emphasizesCyclone = scenario == .intenseTyphoon
    showsOrographicInfluence = false
    // The diagnostic ribbon overlay is useful for analysis, but it reads as
    // flat strips in a visual demo. The demo frame already contains the
    // winter cloud streets, so render its continuous high-detail canopy.
    showsWinterSnowCloudDiagnosis = false
    synopticOverlayRawValue = Regional3DSynopticOverlay.none.rawValue
    usesCurrentLocationForFlight = false
    cameraResetToken += 1
    showsAdvancedControls = false
  }

  private func presentBuildWeekStormDemo() {
    let scenario = Regional3DWeatherDemoScenario.buildWeekStorm
    startDemoScenario(scenario)
    appleMapTarget = Regional3DAppleMapTarget(
      title: "合成気象: \(scenario.shortTitle)",
      coordinate: scenario.focusCoordinate,
      distance: scenario.appleMapDistance,
      pitch: 68,
      heading: 42
    )
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
      showsArcGISScene = true
    }
  }

  private func stopDemoScenario() {
    activeDemoScenario = nil
    demoFrame = nil
    showsWinterSnowCloudDiagnosis = false
    emphasizesCyclone = false
    showsObservation = true
    cameraMode = .overview
    cameraResetToken += 1
  }

  private func presentApple3DMap() {
    showsHybridArrivalBridge = false
    hybridArrivalBridgeOpacity = 0
    hybridArrivalWeatherPayload = nil
    let target = makeExternal3DTarget()
    showsAdvancedControls = false
    let demoIsActive = activeDemoScenario != nil
    appleWeatherPayload = Regional3DAppleWeatherPayload.make(
      frame: renderedFrame,
      observation: !demoIsActive && showsObservation ? observation : nil,
      nowcast: !demoIsActive && showsPrecipitation ? nowcastObservation : nil,
      observationWeight: demoIsActive ? 0 : nowcastObservationWeight,
      showsClouds: showsClouds,
      showsPrecipitation: showsPrecipitation,
      synopticOverlay: synopticOverlay,
      jmaSurfaceChart: jmaSurfaceChart
    )
    appleMapTarget = target
    // Keep the presentation Boolean independent from the target. SwiftUI can
    // otherwise coalesce the custom overlay dismissal and item-based cover
    // installation into one update and silently drop the cover.
    DispatchQueue.main.async {
      showsAppleMap = true
    }
  }

  private func presentArcGIS3DScene() {
    showsAdvancedControls = false
    appleMapTarget = makeExternal3DTarget()
    DispatchQueue.main.async {
      showsArcGISScene = true
    }
  }

  private func presentUnityLive3D() {
    presentUnity3D(path: "live3d", title: "Unity Live 3D")
  }

  private func presentUnityStormReplay() {
    presentUnity3D(path: "storm-demo", title: "Build Week 過去荒天再構成")
  }

  private func presentUnity3D(path: String, title: String) {
    showsAdvancedControls = false
    isUnityPresented = true

    // Give SwiftUI one run-loop turn to suspend the existing RealityKit/Metal
    // renderer before Unity starts its own display link.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
      let unityBridge = ExtremeWeatherUnityBridge.shared()
      if unityBridge.presentMode(path) {
        return
      }

      isUnityPresented = false
      guard let url = URL(string: "extremeweather-unity://\(path)") else {
        unityLaunchFailureMessage = "\(title)の起動URLを作成できませんでした。"
        return
      }
      UIApplication.shared.open(url, options: [:]) { didOpen in
        guard !didOpen else { return }
        DispatchQueue.main.async {
          unityLaunchFailureMessage =
            unityBridge.lastErrorMessage
            ?? "\(title)を起動できませんでした。Unity統合版またはBuild Week用Unity版が必要です。"
        }
      }
    }
  }

  private func makeExternal3DTarget() -> Regional3DAppleMapTarget {
    let zoomScale = currentCameraZoomScale
    let inheritedDistance = min(
      max(34_000 / sqrt(max(zoomScale, 1)), 5_500),
      30_000
    )
    let inheritedHeading = appleMapHeadingForCurrentCamera
    if let scenario = activeDemoScenario {
      return Regional3DAppleMapTarget(
        title: "デモ地点: \(scenario.shortTitle)",
        coordinate: scenario.focusCoordinate,
        distance: scenario.appleMapDistance,
        pitch: 62,
        heading: inheritedHeading
      )
    } else if let hybridCameraHandoff {
      return Regional3DAppleMapTarget(
        title: "高高度3Dの現在地点",
        coordinate: hybridCameraHandoff.coordinate,
        distance: inheritedDistance,
        pitch: 68,
        heading: inheritedHeading
      )
    } else if rendererMode == .realityKit, let request = localTerrainRequest {
      return Regional3DAppleMapTarget(
        title: request.detailLevel == .close ? "現在の接近地点" : "現在の局地点",
        coordinate: CLLocationCoordinate2D(
          latitude: request.centerLatitude,
          longitude: request.centerLongitude
        ),
        distance: inheritedDistance,
        pitch: 68,
        heading: inheritedHeading
      )
    } else if let coordinate = currentFlightCoordinate {
      return Regional3DAppleMapTarget(
        title: "現在の遊覧地点",
        coordinate: coordinate,
        distance: inheritedDistance,
        pitch: 66,
        heading: inheritedHeading
      )
    } else {
      return Regional3DAppleMapTarget(
        title: "大阪・近畿",
        coordinate: CLLocationCoordinate2D(latitude: 34.6937, longitude: 135.5023),
        distance: inheritedDistance,
        pitch: 68,
        heading: inheritedHeading
      )
    }
  }

  private func activateHybridHighAltitude(_ handoff: Regional3DHybridCameraHandoff) {
    rendererMode = .realityKit
    cameraMode = .flight
    hybridCameraHandoff = handoff
    showsAdvancedControls = false
    hybridArrivalWeatherPayload = appleWeatherPayload
    hybridArrivalBridgeOpacity = 1
    showsHybridArrivalBridge = true
    // Keep the Apple cover alive while its internal public-map bridge fades
    // in. Regional3DAppleMapView dismisses without the default downward slide
    // only after the already-mounted RealityKit camera is ready underneath.
  }

  private func finishHybridHighAltitudeArrivalIfNeeded() {
    guard showsHybridArrivalBridge else { return }
    withAnimation(.easeOut(duration: 0.72)) {
      hybridArrivalBridgeOpacity = 0
    }
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(0.76))
      guard hybridArrivalBridgeOpacity <= 0.01 else { return }
      showsHybridArrivalBridge = false
      hybridArrivalWeatherPayload = nil
    }
  }

  private var currentCameraZoomScale: CLLocationDistance {
    let reference: Float = cameraMode == .overview ? 3.25 : (cameraMode == .cloud ? 0.20 : 0.95)
    return CLLocationDistance(min(max(reference / max(cameraDistance, 0.01), 0.2), 9.9))
  }

  private var appleMapHeadingForCurrentCamera: CLLocationDirection {
    let degrees = Double(cameraYaw) * 180 / .pi
    return degrees.truncatingRemainder(dividingBy: 360) < 0
      ? degrees.truncatingRemainder(dividingBy: 360) + 360
      : degrees.truncatingRemainder(dividingBy: 360)
  }

  private var verticalScaleMenu: some View {
    Menu {
      ForEach(Regional3DVerticalScale.allCases) { option in
        Button {
          verticalScaleRawValue = option.rawValue
        } label: {
          Label(option.title, systemImage: verticalScale == option ? "checkmark" : "arrow.up.and.down")
        }
      }
    } label: {
      Label("鉛直 \(verticalScale.title)", systemImage: "arrow.up.and.down")
        .font(.caption2.weight(.semibold))
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel("鉛直倍率: \(verticalScale.title)")
  }

  private var analysisMenu: some View {
    Menu {
      Button {
        showsVerticalSection = true
      } label: {
        Label("鉛直断面", systemImage: "chart.xyaxis.line")
      }
      .disabled(renderedFrame.verticalCloudFields == nil)

      Button {
        showsModelComparison = true
      } label: {
        Label("物理モデル × AIFS比較", systemImage: "rectangle.split.2x1")
      }

      Button {
        showsObservationComparison = true
      } label: {
        Label(
          isLoadingNowcastObservation ? "実況を整合中" : "実況と同時刻比較",
          systemImage: "clock.arrow.2.circlepath"
        )
      }
      .disabled(observation == nil && nowcastObservation == nil)

      Button {
        showsDisturbanceEvidence = true
      } label: {
        Label("擾乱候補の検出根拠", systemImage: "tropicalstorm")
      }
      .disabled(disturbanceEvidenceCandidate == nil)

      Button {
        showsOfficialDisturbances = true
      } label: {
        Label(
          officialDevelopmentOutlooks.isEmpty
            ? "JTWC公式擾乱"
            : "JTWC公式擾乱（\(officialDevelopmentOutlooks.count)）",
          systemImage: "checkmark.seal"
        )
      }
    } label: {
      Image(systemName: "waveform.path.ecg.rectangle")
        .frame(width: 22, height: 22)
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel("気象診断とモデル比較")
  }

  private var synopticOverlayMenu: some View {
    Menu {
      ForEach(Regional3DSynopticOverlay.allCases) { option in
        Button {
          synopticOverlayRawValue = option.rawValue
        } label: {
          Label(
            option.title,
            systemImage: synopticOverlay == option ? "checkmark" : option.systemImage
          )
        }
        .disabled(!option.isAvailable(in: selectedFrame))
      }
      if synopticOverlay == .jmaSurface {
        if let chart = jmaSurfaceChart {
          Text("実況 \(chart.validTime.formatted(date: .abbreviated, time: .shortened))\(chart.isCached ? "（保存）" : "")")
          if abs(chart.validTime.timeIntervalSince(selectedFrame.validTime)) > 6 * 60 * 60 {
            Text("実況図と表示中の予報時刻は一致しません")
          }
        } else if let jmaSurfaceChartError {
          Text(jmaSurfaceChartError)
        } else {
          Text("気象庁実況図を取得中")
        }
      }
      if selectedModel == .ecmwfAIFS {
        Text("AIFSは現在、全雲量比較のみ")
      }
    } label: {
      Label(
        synopticOverlay == .none ? "地上天気図" : synopticOverlay.shortTitle,
        systemImage: synopticOverlay.systemImage
      )
        .font(.caption2.weight(.semibold))
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel("天気図オーバーレイ: \(synopticOverlay.title)")
  }

  private func migrateSynopticOverlayIfNeeded() {
    guard !synopticOverlayDidMigrate else { return }
    synopticOverlayDidMigrate = true
    if Regional3DSynopticOverlay(rawValue: synopticOverlayRawValue) == Regional3DSynopticOverlay.none {
      synopticOverlayRawValue = Regional3DSynopticOverlay.pressure.rawValue
    }
  }

  private func iconButton(
    systemName: String,
    accessibilityLabel: String,
    isActive: Bool = false,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(isActive ? Color.cyan : Color.primary)
        .frame(width: 22, height: 22)
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel(accessibilityLabel)
  }

  private func labeledIconButton(
    systemName: String,
    title: String,
    accessibilityLabel: String,
    isActive: Bool = false,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(spacing: 1) {
        Image(systemName: systemName)
          .symbolRenderingMode(.hierarchical)
        Text(title)
          .font(.system(size: 8, weight: .semibold))
      }
      .foregroundStyle(isActive ? Color.cyan : Color.primary)
      .frame(width: 28, height: 25)
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel(accessibilityLabel)
  }

  private func timeDomainBanner(frame: RegionalWeatherFrame) -> some View {
    let domain = currentTimeDomain
    let accessibilityText = activeDemoScenario.map {
      usesEnglish
        ? "Synthetic data, \($0.englishTitle), not live observation or forecast data"
        : "模式データ、\($0.title)、実際の実況予報ではありません"
    } ?? "\(domain.title)、\(timelineSourceText)、対象時刻\(Self.validTimeFormatter.string(from: frame.validTime))"
    return HStack(spacing: 7) {
      if let scenario = activeDemoScenario {
        Capsule()
          .fill(.orange)
          .frame(width: 16, height: 5)
        Text(localized("デモ", "DEMO"))
          .fontWeight(.bold)
          .foregroundStyle(.orange)
        Text(usesEnglish ? scenario.englishShortTitle : scenario.shortTitle)
        if scenario == .winterMonsoon {
          Text(localized("模式雪雲", "Synthetic Snow Clouds"))
            .foregroundStyle(.cyan)
        }
        Spacer(minLength: 4)
        Text(localized("模式", "SYNTHETIC"))
          .fontWeight(.bold)
      } else {
        Capsule()
          .fill(domain.color)
          .frame(width: 16, height: 5)
        Text(domain.title)
          .fontWeight(.bold)
        if synopticOverlay != .none {
          Text(synopticOverlay.shortTitle)
            .foregroundStyle(.cyan)
        }
        if showsWinterSnowCloudDiagnosis, rendererMode == .realityKit {
          Text("冬型雪雲 診断")
            .foregroundStyle(.cyan)
        } else if showsOrographicInfluence, rendererMode == .realityKit {
          Text("地形上昇 推定")
            .foregroundStyle(.orange)
        } else if terrainGrid != nil, rendererMode == .realityKit {
          Text("地形")
            .foregroundStyle(.green)
        }
        Spacer(minLength: 4)
        Text(Self.validTimeFormatter.string(from: frame.validTime))
          .monospacedDigit()
      }
    }
    .font(.caption2)
    .foregroundStyle(.white)
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(.black.opacity(0.64), in: Capsule())
    .frame(maxWidth: 330)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(accessibilityText)
  }

  private func layerLegend(
    frame: RegionalWeatherFrame,
    cycloneFocus: RegionalTropicalCycloneCandidate?,
    showsCurrentLocation: Bool
  ) -> some View {
    HStack(spacing: 9) {
      if isObservationActive {
        legendItem(color: Color(white: 0.72), text: localized("低層", "Low"))
        legendItem(color: Color(white: 0.96), text: localized("IR相対雲頂", "IR Cloud Top"))
      } else if frame.cloudLayerMode == .totalOnly {
        legendItem(color: Color(white: 0.90), text: localized("全雲量", "Total Cloud"))
      } else {
        legendItem(color: Color(white: 0.72), text: localized("低層", "Low"))
        legendItem(color: Color(white: 0.84), text: localized("中層", "Mid"))
        legendItem(color: Color(white: 0.96), text: localized("上層", "High"))
      }
      legendItem(color: .blue, text: localized("降水", "Rain"))
      if showsWinterSnowCloudDiagnosis, rendererMode == .realityKit {
        legendItem(color: .cyan, text: localized("冬型雪雲 推定", "Snow Cloud Estimate"))
      }
      if rendererMode == .metalVolume {
        legendItem(
          color: frame.verticalCloudFields == nil ? .yellow : .green,
          text: frame.verticalCloudFields == nil
            ? localized("雲量推定", "Cloud Estimate")
            : localized("鉛直補正", "Vertical Correction")
        )
      }
      if let cyclone = cycloneFocus {
        legendItem(
          color: .orange,
          text: cyclone.isOfficial
            ? "\(cyclone.markerTitle ?? "公式位置") \(String(format: "%.0fN %.0fE", cyclone.latitude, cyclone.longitude))"
            : String(
              format: localized(
                "自動渦候補 %.0fN %.0fE · %.0f%%",
                "Auto Vortex %.0fN %.0fE · %.0f%%"
              ),
              cyclone.latitude,
              cyclone.longitude,
              cyclone.confidence * 100
            )
        )
      }
      if showsCurrentLocation {
        legendItem(color: .cyan, text: localized("現在地", "Current Location"))
      }
    }
    .font(.caption2.weight(.semibold))
    .foregroundStyle(.white)
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 7))
  }

  private func legendItem(color: Color, text: String) -> some View {
    HStack(spacing: 4) {
      Circle()
        .fill(color)
        .frame(width: 7, height: 7)
      Text(text)
    }
  }

  private var cycloneDetectionToken: String {
    "\(series.fetchedAt.timeIntervalSince1970)|\(selectedFrameIndex)|\(hasRenderableData)"
  }

  @MainActor
  private func loadOfficialDevelopmentOutlooks() async {
    isLoadingOfficialOutlooks = true
    officialOutlookError = nil
    do {
      let values = try await JTWCClient.live.fetchDevelopmentOutlooks()
        .filter {
          (Regional3DMapDomain.southLatitude...Regional3DMapDomain.northLatitude).contains($0.latitude)
            && (Regional3DMapDomain.westLongitude...Regional3DMapDomain.eastLongitude).contains($0.longitude)
        }
        .sorted {
          if $0.likelihood == $1.likelihood { return $0.investID < $1.investID }
          return $0.likelihood > $1.likelihood
        }
      officialDevelopmentOutlooks = values
      if let selectedOfficialOutlookID,
         !values.contains(where: { $0.id == selectedOfficialOutlookID }) {
        self.selectedOfficialOutlookID = nil
      }
      if selectedOfficialOutlookID == nil {
        selectedOfficialOutlookID = values.first?.id
      }
      if values.isEmpty {
        officialOutlookError = "現在のJTWC ABPWに解析可能な公式擾乱はありません。"
      }
    } catch {
      officialDevelopmentOutlooks = []
      officialOutlookError = error.localizedDescription
    }
    isLoadingOfficialOutlooks = false
  }

  @MainActor
  private func detectCycloneFocus() async {
    guard hasRenderableData else {
      detectedCycloneFocus = nil
      return
    }
    let frame = selectedFrame
    detectedCycloneFocus = await Task.detached(priority: .utility) {
      frame.tropicalCycloneCandidate()
    }.value
  }

  private var compassIndicator: some View {
    ZStack {
      Circle()
        .fill(.black.opacity(0.62))
      VStack(spacing: 0) {
        Text("N")
          .font(.system(size: 9, weight: .bold, design: .rounded))
        Image(systemName: "location.north.fill")
          .font(.system(size: 17, weight: .semibold))
          .rotationEffect(.radians(Double(cameraYaw)))
      }
      .foregroundStyle(.white)
    }
    .frame(width: 42, height: 42)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("北方向")
    .accessibilityValue("画面上方から時計回りに\(Int((Double(cameraYaw) * 180 / .pi).rounded()))度")
  }

  private func demoControls(scenario: Regional3DWeatherDemoScenario) -> some View {
    HStack(spacing: 12) {
      Image(systemName: scenario.systemImage)
        .font(.title2)
        .foregroundStyle(.orange)
        .frame(width: 42, height: 42)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))

      VStack(alignment: .leading, spacing: 2) {
        Text(localized("サンプル: \(scenario.title)", "SAMPLE: \(scenario.englishTitle)"))
          .font(.subheadline.weight(.bold))
        Text(usesEnglish ? scenario.englishSummary : scenario.summary)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(2)
        Text(localized(
          "模式データです。実際の実況・予報ではありません。",
          "SYNTHETIC RECONSTRUCTION — NOT LIVE DATA"
        ))
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.orange)
      }

      Spacer(minLength: 6)

      Button {
        stopDemoScenario()
      } label: {
        Label(localized("実データ", "Live Data"), systemImage: "arrow.uturn.backward")
          .labelStyle(.iconOnly)
          .frame(width: 40, height: 40)
      }
      .buttonStyle(.bordered)
      .accessibilityLabel(localized("デモを終了して実データへ戻る", "End the demo and return to live data"))
    }
  }

  private func timelineControls(frame: RegionalWeatherFrame) -> some View {
    VStack(spacing: 8) {
      HStack(spacing: 10) {
        Button {
          isPlaying.toggle()
          if !isPlaying {
            animationFraction = 0
          }
        } label: {
          Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityLabel(isPlaying ? "予想アニメーションを停止" : "予想アニメーションを再生")

        VStack(alignment: .leading, spacing: 2) {
          Text(validTimeText(frame: frame))
            .font(.subheadline.weight(.semibold))
          Text(timelineSourceText)
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Spacer()

        forecastHorizonMenu

        Button {
          Task { await refreshAll() }
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("ひまわり実況と予報モデルを再取得")
      }

      Slider(
        value: Binding(
          get: { Double(selectedFrameIndex) + Double(animationFraction) },
          set: {
            isPlaying = false
            animationFraction = 0
            selectedFrameIndex = Int($0.rounded())
          }
        ),
        in: 0...Double(max(series.frames.count - 1, 1)),
        step: 1
      )
      .disabled(series.frames.count < 2)
      .accessibilityLabel("予想時刻")

      VStack(alignment: .leading, spacing: 4) {
        modelStatusRow
        observationStatusRow
      }
    }
  }

  @ViewBuilder
  private var modelStatusRow: some View {
    switch phase {
    case .loading(let progress):
      HStack(spacing: 8) {
        ProgressView(value: progress?.overallFraction ?? 0.02)
          .frame(width: 72)
        Text(progressText(progress))
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer(minLength: 4)
        Button {
          cancelModelAcquisition()
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("データ取得を中止")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    case .restoringCache(let fraction, let message):
      HStack(spacing: 8) {
        ProgressView(value: fraction)
          .frame(width: 72)
        Text("\(message) \(Int((fraction * 100).rounded()))%")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer(minLength: 4)
        Button {
          cancelModelAcquisition()
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("保存データの準備を中止")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    case .preparingScene:
      HStack(spacing: 8) {
        ProgressView(value: 0.96)
          .frame(width: 72)
        Text("3D表示を構築中 96%")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    case .loaded:
      Label(modelLoadedStatusText, systemImage: "checkmark.circle.fill")
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    case .cached:
      Label("キャッシュ · \(modelLoadedStatusText)", systemImage: "internaldrive")
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    case .fallback(let message):
      Label(message, systemImage: "exclamationmark.triangle")
        .font(.caption)
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func validTimeText(frame: RegionalWeatherFrame) -> String {
    if isObservationActive, let observation {
      return Self.validTimeFormatter.string(from: observation.validTime)
    }
    return Self.validTimeFormatter.string(from: frame.validTime)
  }

  private var timelineSourceText: String {
    if isObservationActive {
      return "ひまわり実況 + \(modelShortName)初期値降水"
    }
    let hour = Float(selectedFrame.forecastHour)
      + Float(nextForecastHour - selectedFrame.forecastHour) * animationFraction
    if animationFraction > 0, playbackInterpolationSteps > 1 {
      return String(format: "%@ +%.1f時間", modelShortName, hour)
    }
    return "\(modelShortName) +\(selectedFrame.forecastHour)時間"
  }

  private var forecastLeadHour: Float {
    let current = Float(selectedFrame.forecastHour)
    return current + Float(nextForecastHour - selectedFrame.forecastHour) * animationFraction
  }

  private var nowcastObservationWeight: Float {
    guard showsObservation, observation != nil else { return 0 }
    if forecastLeadHour <= 0 { return 1 }
    // Himawari IR cloud-top brightness and model TCDC grid-cell coverage are
    // different physical quantities. Blend only across the animated 0...+3h
    // hand-off; carrying IR through +15h manufactured a shared +9...+12h
    // cloud increase that does not exist in either GFS or ECMWF.
    return min(max((3 - forecastLeadHour) / 3, 0), 1)
  }

  private var isObservationActive: Bool {
    showsObservation
      && observation != nil
      && selectedFrame.forecastHour == 0
      && animationFraction == 0
  }

  private var nextForecastHour: Int {
    guard selectedFrameIndex + 1 < series.frames.count else {
      return selectedFrame.forecastHour
    }
    return series.frames[selectedFrameIndex + 1].forecastHour
  }

  @ViewBuilder
  private var observationStatusRow: some View {
    switch observationPhase {
    case .loading:
      Label("ひまわりIR実況を準備中", systemImage: "satellite")
        .foregroundStyle(.secondary)
    case .loaded:
      if let observation {
        Label(
          "\(observation.sourceText) · \(byteCountText(observation.imageByteCount))",
          systemImage: "checkmark.circle.fill"
        )
        .foregroundStyle(.secondary)
      }
    case .cached:
      Label("キャッシュ済みひまわりIRを表示中", systemImage: "internaldrive")
        .foregroundStyle(.secondary)
    case .unavailable(let message):
      Label(message, systemImage: "exclamationmark.triangle")
        .foregroundStyle(.orange)
    }
  }

  private var modelShortName: String {
    switch selectedModel {
    case .gfs: "GFS"
    case .ecmwfIFS: "ECMWF"
    case .ecmwfAIFS: "AIFS"
    case .offline: "模式"
    }
  }

  private var comparisonPhysicalSeries: RegionalWeatherSeries? {
    if series.model == .gfs || series.model == .ecmwfIFS { return series }
    return lastPhysicalSeries
  }

  private var comparisonAISeries: RegionalWeatherSeries? {
    if series.model == .ecmwfAIFS { return series }
    return lastAISeries
  }

  private var forecastHorizon: RegionalForecastHorizon {
    RegionalForecastHorizon(rawValue: forecastHorizonRawValue) ?? .day
  }

  private var verticalScale: Regional3DVerticalScale {
    Regional3DVerticalScale(rawValue: verticalScaleRawValue) ?? .actual
  }

  private var synopticOverlay: Regional3DSynopticOverlay {
    let requested = Regional3DSynopticOverlay(rawValue: synopticOverlayRawValue) ?? .none
    return requested.isAvailable(in: selectedFrame) ? requested : .none
  }

  private var currentTimeDomain: Regional3DTimeDomain {
    if isObservationActive { return .observation }
    if selectedFrame.forecastHour == 0 || (selectedFrameIndex == 0 && animationFraction > 0) {
      return .analysis
    }
    return .forecast
  }

  private var rendererPurposeTitle: String {
    rendererMode == .realityKit ? "雲面・操作" : "体積雲・雲中"
  }

  private var currentFlightCoordinate: CLLocationCoordinate2D? {
    if tourBriefing != nil, cameraMode == .flight,
       let coordinate = tourMonitoringCoordinate,
       (Regional3DMapDomain.southLatitude...Regional3DMapDomain.northLatitude).contains(coordinate.latitude),
       (Regional3DMapDomain.westLongitude...Regional3DMapDomain.eastLongitude).contains(coordinate.longitude) {
      return coordinate
    }
    guard usesCurrentLocationForFlight,
          let coordinate = locationStore.currentLocation?.coordinate,
          (Regional3DMapDomain.southLatitude...Regional3DMapDomain.northLatitude).contains(coordinate.latitude),
          (Regional3DMapDomain.westLongitude...Regional3DMapDomain.eastLongitude).contains(coordinate.longitude) else {
      return nil
    }
    return coordinate
  }

  private var tourMonitoringCoordinate: CLLocationCoordinate2D? {
    guard let tourBriefing else { return nil }
    return CLLocationCoordinate2D(latitude: tourBriefing.latitude, longitude: tourBriefing.longitude)
  }

  private func tourControls(briefing: ProfessionalForecastBriefing) -> some View {
    HStack(spacing: 10) {
      Button {
        tourSpeech.play(briefing)
      } label: {
        Image(systemName: "play.fill")
      }
      .buttonStyle(.borderedProminent)
      .accessibilityLabel("3D遊覧解説を再生")

      Button {
        tourSpeech.state == .paused ? tourSpeech.resume() : tourSpeech.pause()
      } label: {
        Image(systemName: tourSpeech.state == .paused ? "play" : "pause")
      }
      .buttonStyle(.bordered)
      .disabled(tourSpeech.state == .stopped)
      .accessibilityLabel(tourSpeech.state == .paused ? "3D遊覧解説を再開" : "3D遊覧解説を一時停止")

      VStack(alignment: .leading, spacing: 2) {
        Text("3D遊覧付き解説")
          .font(.caption.weight(.bold))
        Text(currentTourSectionTitle(briefing: briefing))
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer()
      Menu {
        ForEach(ForecastSpeechEngine.allCases) { engine in
          Button {
            tourSpeech.stop()
            tourSpeech.engine = engine
          } label: {
            Label(engine.title, systemImage: tourSpeech.engine == engine ? "checkmark" : "waveform")
          }
        }
      } label: {
        Image(systemName: tourSpeech.engine == .openAI ? "sparkles" : "iphone")
      }
      .buttonStyle(.bordered)
      .accessibilityLabel("遊覧解説の音声エンジン")
      Button(role: .destructive) {
        tourSpeech.stop()
      } label: {
        Image(systemName: "stop.fill")
      }
      .buttonStyle(.bordered)
      .disabled(tourSpeech.state == .stopped)
      .accessibilityLabel("3D遊覧解説を停止")
    }
  }

  private func currentTourSectionTitle(briefing: ProfessionalForecastBriefing) -> String {
    guard let sectionID = tourSpeech.currentSectionID,
          let section = briefing.sections.first(where: { $0.id == sectionID }) else {
      return "再生すると文章と視点を同期します"
    }
    return section.title
  }

  private func applyTourSection(_ section: ProfessionalForecastSection) {
    isPlaying = false
    animationFraction = 0
    if let forecastHour = section.forecastHour,
       let index = series.frames.indices.min(by: {
         abs(series.frames[$0].forecastHour - forecastHour) < abs(series.frames[$1].forecastHour - forecastHour)
       }) {
      selectedFrameIndex = index
    }
    switch section.tourCue {
    case .overview:
      cameraMode = tourMonitoringCoordinate == nil ? .overview : .flight
    case .cyclone:
      emphasizesCyclone = true
      cameraMode = .flight
    case .monitoringLocation:
      cameraMode = tourMonitoringCoordinate == nil ? .overview : .flight
    case .clouds:
      showsClouds = true
      cameraMode = .cloud
    case .precipitation:
      showsPrecipitation = true
      cameraMode = tourMonitoringCoordinate == nil ? .overview : .flight
    case .forecastTime:
      cameraMode = tourMonitoringCoordinate == nil ? .overview : .flight
    case nil:
      break
    }
    cameraResetToken += 1
  }

  @MainActor
  private func startTourIfNeeded() {
    guard autoStartsTour, !didAutoStartTour, let tourBriefing else { return }
    didAutoStartTour = true
    if tourMonitoringCoordinate != nil {
      cameraMode = .flight
      cameraResetToken += 1
    }
    if let firstSection = tourBriefing.sections.first {
      applyTourSection(firstSection)
    }
    tourSpeech.play(tourBriefing)
  }

  private var locationButtonSystemName: String {
    if usesCurrentLocationForFlight, currentFlightCoordinate != nil {
      return "location.fill"
    }
    return switch locationStore.state {
    case .requesting, .locating: "location.circle"
    case .denied, .failed: "location.slash"
    default: "location"
    }
  }

  private func toggleCurrentLocationFlight() {
    if usesCurrentLocationForFlight {
      usesCurrentLocationForFlight = false
      cameraResetToken += 1
      return
    }
    usesCurrentLocationForFlight = true
    if currentFlightCoordinate != nil {
      cameraMode = .flight
      cameraResetToken += 1
    } else {
      locationStore.requestLocation()
    }
  }

  private func issueZoom(inward: Bool) {
    cameraZoomDirection = inward ? 1 : -1
    cameraZoomCommand += 1
  }

  private func progressText(_ progress: ModelLoadProgress?) -> String {
    guard let progress else { return "接続先と保存データを確認中 2%" }
    let attempt = progress.attemptCount > 1
      ? "候補\(progress.attempt)/\(progress.attemptCount) · "
      : ""
    let percent = Int((progress.overallFraction * 100).rounded())
    let countText = progress.stage == .decoding
      ? "復号 \(progress.stageCompleted)/\(max(progress.stageTotal, 1))"
      : "取得 \(progress.completed)/\(max(progress.total, 1))"
    return "\(progress.stageTitle) \(percent)% · \(countText) · \(modelShortName) \(runDateText(progress.runDate)) · \(attempt)+\(progress.currentForecastHour ?? 0)時間 · \(byteCountText(progress.downloadedBytes))"
  }

  private var modelLoadedStatusText: String {
    "\(series.sourceText) · \(forecastHorizon.title) \(series.frames.count)時刻 · \(byteCountText(series.totalByteCount)) · run \(runDateText(series.runDate))"
  }

  private func runDateText(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return String(
      format: "%02d/%02d %02dZ",
      calendar.component(.month, from: date),
      calendar.component(.day, from: date),
      calendar.component(.hour, from: date)
    )
  }

  private func byteCountText(_ count: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
  }

  @MainActor
  private func prepareInitialModelData() async {
    let model = selectedModel == .offline ? RegionalForecastModel.gfs : selectedModel
    let cached = await cachedSummary(for: model)
    let required = Set(requestedForecastHours(model: model, horizon: forecastHorizon))
    let available = cached?.forecastHours ?? []
    if cached != nil, required.isSubset(of: available) {
      await loadModelData()
      return
    }
    await requestAcquisition(
      model: model,
      horizon: forecastHorizon,
      reason: "初回表示に必要な西太平洋データを取得します"
    )
  }

  @MainActor
  private func requestAcquisition(
    model: RegionalForecastModel,
    horizon: RegionalForecastHorizon,
    reason: String,
    refreshObservation: Bool = false
  ) async {
    let requestedModel = model == .offline ? RegionalForecastModel.gfs : model
    let cached = await cachedSummary(for: requestedModel)
    let requestedHours = requestedForecastHours(model: requestedModel, horizon: horizon)
    let availableHours = cached?.forecastHours ?? []
    let complete = Set(requestedHours).isSubset(of: availableHours)
    let estimatedTotal = Regional3DAcquisitionEstimator.estimatedBytes(
      model: requestedModel,
      frameCount: requestedHours.count
    )
    let cachedBytes = cached?.totalByteCount ?? 0
    pendingAcquisition = Regional3DAcquisitionPlan(
      model: requestedModel,
      horizonID: horizon.rawValue,
      horizonTitle: horizon.title,
      forecastHours: requestedHours,
      estimatedBytes: complete ? 0 : max(estimatedTotal - min(cachedBytes, estimatedTotal), 0),
      cachedBytes: cachedBytes,
      cacheIsComplete: complete,
      reason: reason,
      refreshObservation: refreshObservation
    )
  }

  @MainActor
  private func startAcquisition(_ plan: Regional3DAcquisitionPlan) {
    pendingAcquisition = nil
    modelLoadTask?.cancel()
    let generation = UUID()
    modelLoadGeneration = generation
    let horizon = RegionalForecastHorizon(rawValue: plan.horizonID) ?? .day
    selectedModel = plan.model
    forecastHorizonRawValue = horizon.rawValue
    selectedFrameIndex = 0
    animationFraction = 0
    isPlaying = false
    modelLoadTask = Task { @MainActor in
      if plan.refreshObservation {
        async let model: Void = loadModelData(forceRefresh: true, horizon: horizon, generation: generation)
        async let satellite: Void = loadObservation(forceRefresh: true)
        async let radar: Void = loadNowcastObservation()
        _ = await (model, satellite, radar)
      } else {
        await loadModelData(horizon: horizon, generation: generation)
      }
      if !Task.isCancelled, modelLoadGeneration == generation {
        modelLoadTask = nil
      }
    }
  }

  @MainActor
  private func cancelModelAcquisition() {
    modelLoadGeneration = UUID()
    modelLoadTask?.cancel()
    modelLoadTask = nil
    isPlaying = false
    animationFraction = 0
    if hasRenderableData {
      phase = .cached
    } else {
      series = .offlinePreview(hours: forecastHorizon.forecastHours)
      selectedModel = .offline
      selectedFrameIndex = 0
      hasRenderableData = true
      phase = .fallback("データ取得を中止したため模式データを表示")
    }
  }

  private func cachedSummary(for model: RegionalForecastModel) async -> RegionalWeatherCacheSummary? {
    await Task.detached(priority: .utility) {
      switch model {
      case .gfs: NOMADSGFSCloudStore.cachedSummary()
      case .ecmwfIFS: ECMWFOpenDataCloudStore.cachedSummary()
      case .ecmwfAIFS: AIFSOpenDataCloudStore.cachedSummary()
      case .offline: nil
      }
    }.value
  }

  nonisolated private static func rawCachedSeries(
    for model: RegionalForecastModel,
    forecastHours: [Int]
  ) -> RegionalWeatherSeries? {
    switch model {
    case .gfs:
      NOMADSGFSCloudStore.cachedSeries(forecastHours: forecastHours)
    case .ecmwfIFS:
      ECMWFOpenDataCloudStore.cachedSeries(forecastHours: forecastHours)
    case .ecmwfAIFS:
      AIFSOpenDataCloudStore.cachedSeries(forecastHours: forecastHours)
    case .offline:
      nil
    }
  }

  /// 復号済みキャッシュを優先し、無い場合も GRIB を 1 時刻ずつ復号する。
  /// 最初の 1 時刻が復号できた段階で画面を出せるため、14 日分の完了を待たせない。
  @MainActor
  private func cachedSeries(
    for model: RegionalForecastModel,
    forecastHours: [Int],
    progress: ((RegionalWeatherSeries, Int, Int, Bool) -> Void)? = nil
  ) async -> RegionalWeatherSeries? {
    let requestedHours = Array(Set(forecastHours)).sorted()
    guard model != .offline, !requestedHours.isEmpty else { return nil }

    if let decoded = await Task.detached(priority: .userInitiated, operation: {
      RegionalDecodedSeriesCache.load(model: model, forecastHours: requestedHours)
    }).value {
      progress?(decoded, requestedHours.count, requestedHours.count, true)
      return decoded
    }

    // 先頭時刻は最優先で復号し、最初の地図をできるだけ早く表示する。
    // 残りは utility 優先度で最大2本だけ並列化する。UI/Metal/RealityKitが
    // 高性能コアを使える余地を残し、復号中もカメラ操作を止めない。
    let firstHour = requestedHours[0]
    var accumulated = await Task.detached(priority: .userInitiated) {
      Self.rawCachedSeries(for: model, forecastHours: [firstHour])
    }.value
    var completed = 1
    if let accumulated {
      progress?(accumulated, completed, requestedHours.count, false)
    }

    let remainingHours = Array(requestedHours.dropFirst())
    let parallelism = min(
      2,
      max(1, ProcessInfo.processInfo.activeProcessorCount / 3)
    )
    await withTaskGroup(of: (Int, RegionalWeatherSeries?).self) { group in
      var nextIndex = 0
      let initialCount = min(parallelism, remainingHours.count)
      for _ in 0..<initialCount {
        let hour = remainingHours[nextIndex]
        nextIndex += 1
        group.addTask(priority: .utility) {
          (hour, Self.rawCachedSeries(for: model, forecastHours: [hour]))
        }
      }

      while let (_, part) = await group.next() {
        if Task.isCancelled {
          group.cancelAll()
          return
        }
        completed += 1
        if let part {
          accumulated = mergedSeries(accumulated, with: part)
        }
        // SwiftUIの巨大な3D画面を毎時刻再評価しないよう、進捗と部分表示は
        // 2時刻ごと（および最後）へ集約する。
        let shouldPublishProgress = completed == requestedHours.count || completed.isMultiple(of: 2)
        if shouldPublishProgress, let accumulated {
          progress?(accumulated, completed, requestedHours.count, false)
          await Task.yield()
        }

        if nextIndex < remainingHours.count {
          let hour = remainingHours[nextIndex]
          nextIndex += 1
          group.addTask(priority: .utility) {
            (hour, Self.rawCachedSeries(for: model, forecastHours: [hour]))
          }
        }
      }
    }

    if Task.isCancelled { return nil }

    if let accumulated {
      Task.detached(priority: .utility) {
        RegionalDecodedSeriesCache.store(accumulated)
      }
    }
    return accumulated
  }

  private func mergedSeries(
    _ current: RegionalWeatherSeries?,
    with additional: RegionalWeatherSeries
  ) -> RegionalWeatherSeries {
    guard var result = current else { return additional }
    var framesByHour = Dictionary(uniqueKeysWithValues: result.frames.map { ($0.forecastHour, $0) })
    for frame in additional.frames {
      framesByHour[frame.forecastHour] = frame
    }
    result.frames = framesByHour.values.sorted { $0.forecastHour < $1.forecastHour }
    result.sourceText = additional.sourceText
    result.runDate = additional.runDate
    result.cycleHourUTC = additional.cycleHourUTC
    result.fetchedAt = max(result.fetchedAt, additional.fetchedAt)
    result.byteCountByForecastHour.merge(additional.byteCountByForecastHour) { _, new in new }
    result.totalByteCount = result.byteCountByForecastHour.values.reduce(0, +)
    return result
  }

  @MainActor
  private func refreshAll() async {
    await requestAcquisition(
      model: selectedModel,
      horizon: forecastHorizon,
      reason: "ひまわり実況と予報モデルを再取得します",
      refreshObservation: true
    )
  }

  @MainActor
  private func selectModel(_ model: RegionalForecastModel) async {
    guard model != .offline else { return }
    isPlaying = false
    animationFraction = 0
    selectedFrameIndex = 0
    selectedModel = model
    await loadModelData()
  }

  @MainActor
  private func selectForecastHorizon(_ horizon: RegionalForecastHorizon) async {
    guard horizon != forecastHorizon else { return }
    isPlaying = false
    animationFraction = 0
    selectedFrameIndex = 0
    forecastHorizonRawValue = horizon.rawValue
    await loadModelData(horizon: horizon)
  }

  @MainActor
  private func loadModelData(
    forceRefresh: Bool = false,
    horizon requestedHorizon: RegionalForecastHorizon? = nil,
    generation: UUID? = nil
  ) async {
    let activeHorizon = requestedHorizon ?? forecastHorizon
    let previousSeries = series
    let model = selectedModel
    let requestedHours = requestedForecastHours(model: model, horizon: activeHorizon)
    guard generation == nil || generation == modelLoadGeneration else { return }
    if !forceRefresh {
      phase = .restoringCache(0.03, "復号済みキャッシュを確認中")
    }
    let cachedSeries = await cachedSeries(
      for: model,
      forecastHours: requestedHours
    ) { partial, completed, total, usedDecodedCache in
      guard !forceRefresh,
            generation == nil || generation == modelLoadGeneration,
            !Task.isCancelled else { return }
      let ratio = Double(completed) / Double(max(total, 1))
      let fraction = usedDecodedCache ? 0.88 : 0.08 + ratio * 0.76
      let message = usedDecodedCache
        ? "復号済みデータを読み込み済み"
        : "保存GRIBを順次復号中 \(completed)/\(total)"
      phase = .restoringCache(fraction, message)

      if !hasRenderableData, let firstFrame = partial.frames.first {
        var firstSeries = partial
        firstSeries.frames = [firstFrame]
        firstSeries.byteCountByForecastHour = partial.byteCountByForecastHour.filter {
          $0.key == firstFrame.forecastHour
        }
        firstSeries.totalByteCount = firstSeries.byteCountByForecastHour.values.reduce(0, +)
        series = firstSeries
        rememberComparisonSeries(partial)
        selectedFrameIndex = 0
        animationFraction = 0
        hasRenderableData = true
      }
    }
    if Task.isCancelled {
      return
    }
    guard generation == nil || generation == modelLoadGeneration else { return }
    if !forceRefresh, let cachedSeries {
      // Decoding and publishing the decoded arrays are separate operations.
      // On a physical device the following large SwiftUI/renderer update can
      // take noticeably longer than one decoded frame, so do not leave the
      // user staring at an ambiguous fixed "90%" label after 21/21 finished.
      phase = .restoringCache(
        0.94,
        "復号 \(cachedSeries.frames.count)/\(requestedHours.count) 完了・表示用データを適用中"
      )
      await Task.yield()
      let visibleCached = filteredSeries(cachedSeries, for: activeHorizon)
      series = visibleCached
      rememberComparisonSeries(cachedSeries)
      clampSelectedFrameIndex(frameCount: visibleCached.frames.count)
      animationFraction = 0
      if isModelCacheFresh(cachedSeries, for: activeHorizon) {
        await finishScenePreparation(finalPhase: .cached)
        return
      }
      phase = .loading(nil)
    } else {
      phase = .loading(nil)
    }

    do {
      let loaded: RegionalWeatherSeries
      switch selectedModel {
      case .gfs:
        loaded = try await NOMADSGFSCloudStore.fetchLatestAvailableSeries(
          forecastHours: activeHorizon.forecastHours
        ) { progress in
          await MainActor.run {
            guard generation == nil || generation == modelLoadGeneration,
                  !Task.isCancelled else { return }
            phase = .loading(ModelLoadProgress(
              completed: progress.completed,
              total: progress.total,
              currentForecastHour: progress.currentForecastHour,
              fraction: progress.fraction,
              downloadedBytes: progress.downloadedBytes,
              runDate: progress.runDate,
              attempt: progress.attempt,
              attemptCount: progress.attemptCount,
              stage: progress.stage,
              stageCompleted: progress.stageCompleted,
              stageTotal: progress.stageTotal
            ))
          }
        }
      case .ecmwfIFS:
        loaded = try await ECMWFOpenDataCloudStore.fetchLatestAvailableSeries(
          forecastHours: activeHorizon.forecastHours
        ) { progress in
          await MainActor.run {
            guard generation == nil || generation == modelLoadGeneration,
                  !Task.isCancelled else { return }
            phase = .loading(ModelLoadProgress(
              completed: progress.completed,
              total: progress.total,
              currentForecastHour: progress.currentForecastHour,
              fraction: progress.fraction,
              downloadedBytes: progress.downloadedBytes,
              runDate: progress.runDate,
              attempt: progress.attempt,
              attemptCount: progress.attemptCount,
              stage: progress.stage,
              stageCompleted: progress.stageCompleted,
              stageTotal: progress.stageTotal
            ))
          }
        }
      case .ecmwfAIFS:
        loaded = try await AIFSOpenDataCloudStore.fetchLatestAvailableSeries(
          forecastHours: requestedForecastHours(model: .ecmwfAIFS, horizon: activeHorizon)
        ) { progress in
          await MainActor.run {
            guard generation == nil || generation == modelLoadGeneration,
                  !Task.isCancelled else { return }
            phase = .loading(ModelLoadProgress(
              completed: progress.completed,
              total: progress.total,
              currentForecastHour: progress.currentForecastHour,
              fraction: progress.fraction,
              downloadedBytes: progress.downloadedBytes,
              runDate: progress.runDate,
              attempt: progress.attempt,
              attemptCount: progress.attemptCount,
              stage: progress.stage,
              stageCompleted: progress.stageCompleted,
              stageTotal: progress.stageTotal
            ))
          }
        }
      case .offline:
        throw CancellationError()
      }
      try Task.checkCancellation()
      guard generation == nil || generation == modelLoadGeneration else { return }
      Task.detached(priority: .utility) {
        RegionalDecodedSeriesCache.store(loaded)
      }
      series = loaded
      rememberComparisonSeries(loaded)
      selectedModel = loaded.model
      clampSelectedFrameIndex(frameCount: loaded.frames.count)
      animationFraction = 0
      await finishScenePreparation(finalPhase: .loaded)
    } catch is CancellationError {
      return
    } catch {
      if let cached = cachedSeries {
        let visibleCached = filteredSeries(cached, for: activeHorizon)
        series = visibleCached
        rememberComparisonSeries(cached)
        clampSelectedFrameIndex(frameCount: visibleCached.frames.count)
        animationFraction = 0
        await finishScenePreparation(
          finalPhase: .fallback("\(activeHorizon.title)予想の取得に失敗したためキャッシュ表示を継続")
        )
        return
      }
      if (selectedModel == .ecmwfIFS || selectedModel == .ecmwfAIFS), previousSeries.model != .offline {
        series = previousSeries
        selectedModel = previousSeries.model
        await finishScenePreparation(finalPhase: .fallback("ECMWF取得失敗のため直前のモデル表示を継続"))
        return
      }
      series = .offlinePreview(hours: activeHorizon.forecastHours)
      selectedModel = .offline
      selectedFrameIndex = 0
      animationFraction = 0
      await finishScenePreparation(finalPhase: .fallback("GFS取得失敗のためオフライン模式データ"))
    }
  }

  @MainActor
  private func finishScenePreparation(finalPhase: LoadPhase) async {
    if !hasRenderableData {
      phase = .preparingScene
      await Task.yield()
      try? await Task.sleep(for: .milliseconds(120))
      hasRenderableData = true
    }
    phase = finalPhase
  }

  @MainActor
  private func loadObservation(forceRefresh: Bool = false) async {
    if !forceRefresh {
      let cached = await Task.detached(priority: .utility) {
        RegionalHimawariObservationStore.cachedObservation()
      }.value
      if let cached {
        observation = cached
        if isObservationFresh(cached) {
          observationPhase = .cached
          return
        }
        observationPhase = .loading
      } else {
        observationPhase = .loading
      }
    } else {
      observationPhase = .loading
    }

    do {
      observation = try await RegionalHimawariObservationStore.fetchLatest()
      observationPhase = .loaded
    } catch {
      if observation != nil {
        observationPhase = .cached
      } else {
        observationPhase = .unavailable("ひまわりIR実況を取得できませんでした")
      }
    }
  }

  @MainActor
  private func loadNowcastObservation() async {
    isLoadingNowcastObservation = true
    defer { isLoadingNowcastObservation = false }
    do {
      nowcastObservation = try await RegionalJMANowcastObservationStore.fetchLatest()
      nowcastObservationError = nil
    } catch is CancellationError {
      return
    } catch {
      nowcastObservationError = error.localizedDescription
    }
  }

  @MainActor
  private func loadMapSnapshot() async {
    guard let base = try? Regional3DPublicMapProvider.makeMapImage(
      quality: effectiveMapQuality,
      subduedForSynopticOverlay: synopticOverlay != .none
    ) else {
      return
    }
    mapImage = Regional3DSynopticOverlayRenderer.composite(
      baseImage: base,
      frame: selectedFrame,
      overlay: synopticOverlay,
      jmaSurfaceChart: jmaSurfaceChart?.image
    )
  }

  @MainActor
  private func loadTerrainIfNeeded() async {
    guard rendererMode == .realityKit else { return }
    terrainStatusText = "国土地理院DEMを準備中"
    do {
      let loaded = try await Regional3DTerrainStore.shared.loadJapanTerrain(
        quality: effectiveQuality
      )
      try Task.checkCancellation()
      terrainGrid = loaded
      switch loaded.refinementGrids.count {
      case 0:
        terrainStatusText = "地形: \(Regional3DTerrainGrid.sourceTitle) 広域z7（強調表示）"
      case 1:
        terrainStatusText = "地形: \(Regional3DTerrainGrid.sourceTitle) 日本詳細z8（強調表示）"
      default:
        terrainStatusText = "地形: \(Regional3DTerrainGrid.sourceTitle) 局地高精細z9（ズーム連動）"
      }
    } catch is CancellationError {
      return
    } catch {
      terrainStatusText = "地形を取得できないため平面地図で表示中"
    }
  }

  @MainActor
  private func loadLocalSurfaceIfNeeded() async {
    guard rendererMode == .realityKit,
          synopticOverlay == .none,
          let request = localTerrainRequest else {
      localSurface = nil
      localSurfaceStatusText = nil
      return
    }

    localSurface = nil
    localSurfaceStatusText = "接近地表: Apple衛星画像を取得中"
    do {
      let image = try await Regional3DLocalMapSnapshotProvider.makeMapImage(
        request: request
      )
      try Task.checkCancellation()
      guard localTerrainRequest == request else { return }

      // Show the high-resolution image immediately on the continuous regional
      // relief. The finer DEM can arrive afterwards without making the user
      // wait on a blurry overview texture.
      localSurface = Regional3DLocalSurface(
        request: request,
        terrainGrid: nil,
        mapImage: image
      )
      localSurfaceStatusText = "接近地表: Apple衛星画像（高精細）"
      // Keep one continuous regional relief surface. Replacing this patch
      // later with an independently sampled local DEM created a visible
      // rectangular escarpment at the renderer boundary.
      localSurfaceStatusText = "接近地表: Apple衛星画像 + 連続地形"
    } catch is CancellationError {
      return
    } catch {
      localSurface = nil
      let nsError = error as NSError
      localSurfaceStatusText = "接近地表を取得できません（\(nsError.domain) \(nsError.code)）"
      print(
        "Regional3D Apple snapshot failed:",
        nsError.domain,
        nsError.code,
        nsError.localizedDescription
      )
    }
  }

  @MainActor
  private func loadJMASurfaceChart() async {
    if jmaSurfaceChart == nil {
      jmaSurfaceChart = Regional3DJMAWeatherChartStore.cachedChart()
    }
    do {
      jmaSurfaceChart = try await Regional3DJMAWeatherChartStore.fetchLatest()
      jmaSurfaceChartError = nil
    } catch {
      jmaSurfaceChartError = error.localizedDescription
    }
  }

  private func isModelCacheFresh(
    _ cached: RegionalWeatherSeries,
    for horizon: RegionalForecastHorizon
  ) -> Bool {
    guard let validTime = cached.frames.first?.validTime else { return false }
    let availableHours = Set(cached.frames.map(\.forecastHour))
    guard requestedForecastHours(model: cached.model, horizon: horizon).allSatisfy(availableHours.contains) else {
      return false
    }
    let age = Date().timeIntervalSince(validTime)
    return age >= -30 * 60 && age <= 8 * 60 * 60
  }

  private func filteredSeries(
    _ source: RegionalWeatherSeries,
    for horizon: RegionalForecastHorizon
  ) -> RegionalWeatherSeries {
    let requestedHours = Set(requestedForecastHours(model: source.model, horizon: horizon))
    var result = source
    result.frames = source.frames.filter { requestedHours.contains($0.forecastHour) }
    result.byteCountByForecastHour = source.byteCountByForecastHour.filter {
      requestedHours.contains($0.key)
    }
    result.totalByteCount = result.byteCountByForecastHour.values.reduce(0, +)
    return result
  }

  @MainActor
  private func clampSelectedFrameIndex(frameCount: Int) {
    let maximum = max(frameCount - 1, 0)
    #if DEBUG
    if !didApplyDebugFrameIndex,
       let requested = Int(
         ProcessInfo.processInfo.environment["EXTREMEWEATHER_REGIONAL3D_FRAME_INDEX"] ?? ""
       ) {
      selectedFrameIndex = min(max(requested, 0), maximum)
      didApplyDebugFrameIndex = true
      return
    }
    #endif
    selectedFrameIndex = min(selectedFrameIndex, maximum)
  }

  private func isObservationFresh(_ cached: RegionalHimawariObservation) -> Bool {
    let age = Date().timeIntervalSince(cached.validTime)
    return age >= -5 * 60 && age <= 30 * 60
  }

  private func requestedForecastHours(
    model: RegionalForecastModel,
    horizon: RegionalForecastHorizon
  ) -> [Int] {
    if model == .ecmwfAIFS {
      return AIFSOpenDataCloudStore.supportedForecastHours(from: horizon.forecastHours)
    }
    return horizon.forecastHours
  }

  @MainActor
  private func rememberComparisonSeries(_ loaded: RegionalWeatherSeries) {
    switch loaded.model {
    case .gfs, .ecmwfIFS:
      lastPhysicalSeries = loaded
    case .ecmwfAIFS:
      lastAISeries = loaded
    case .offline:
      break
    }
  }
}

private struct Regional3DInitialLoadingView: View {
  var modelName: String
  var progress: Double?
  var status: String

  var body: some View {
    ZStack {
      Color(red: 0.035, green: 0.055, blue: 0.085)
      VStack(spacing: 14) {
        Image(systemName: "globe.asia.australia.fill")
          .font(.system(size: 38))
          .foregroundStyle(.cyan)
        Text("西太平洋3D気象を準備中")
          .font(.headline)
          .foregroundStyle(.white)
        if let progress {
          ProgressView(value: min(max(progress, 0.02), 1))
            .tint(.cyan)
            .frame(maxWidth: 250)
        } else {
          ProgressView()
            .tint(.cyan)
        }
        Text(status)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.white.opacity(0.78))
        Text("次回からは保存済みデータをすぐに表示します")
          .font(.caption2)
          .foregroundStyle(.white.opacity(0.56))
      }
      .padding(24)
    }
  }
}

private final class Regional3DLocationStore: NSObject, ObservableObject, CLLocationManagerDelegate {
  @Published var currentLocation: CLLocation?
  @Published var state: Regional3DLocationState = .notRequested

  private let manager = CLLocationManager()

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
  }

  func requestLocation() {
    switch manager.authorizationStatus {
    case .notDetermined:
      state = .requesting
      manager.requestWhenInUseAuthorization()
    case .authorizedAlways, .authorizedWhenInUse:
      state = .locating
      manager.requestLocation()
    case .denied, .restricted:
      state = .denied
    @unknown default:
      state = .failed("位置情報の許可状態を確認できません。")
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    switch manager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse:
      state = .locating
      manager.requestLocation()
    case .denied, .restricted:
      state = .denied
    case .notDetermined:
      state = .notRequested
    @unknown default:
      state = .failed("位置情報の許可状態を確認できません。")
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let location = locations.last else { return }
    currentLocation = location
    state = .available(accuracy: location.horizontalAccuracy)
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    state = .failed(error.localizedDescription)
  }
}

private struct Regional3DPerformanceIndicator: View {
  let qualityTitle: String
  @StateObject private var monitor = Regional3DPerformanceMonitor()

  var body: some View {
    Menu {
      Section("端末負荷") {
        Text("アプリCPU  \(Int(monitor.snapshot.cpuPercent.rounded()))%")
        Text("使用メモリ  \(Int(monitor.snapshot.memoryMB.rounded())) MB")
        Text("熱状態  \(monitor.snapshot.thermalTitle)")
        Text("描画品質  \(qualityTitle)")
        if monitor.snapshot.lowPowerModeEnabled {
          Text("低電力モード中")
        }
      }
      Text("iOSの公開APIではGPU使用率そのものは取得できません")
    } label: {
      VStack(spacing: 1) {
        Image(systemName: monitor.snapshot.systemImage)
          .font(.caption)
        Text(monitor.snapshot.shortTitle)
          .font(.system(size: 7, weight: .bold, design: .rounded))
          .monospacedDigit()
      }
      .foregroundStyle(monitor.snapshot.color)
      .frame(width: 30, height: 30)
    }
    .buttonStyle(Regional3DControlButtonStyle())
    .accessibilityLabel("端末負荷 \(monitor.snapshot.accessibilityTitle)")
  }
}

private struct Regional3DPerformanceSnapshot {
  var cpuPercent: Double
  var memoryMB: Double
  var thermalState: ProcessInfo.ThermalState
  var lowPowerModeEnabled: Bool

  var isThermallyConstrained: Bool {
    thermalState == .serious || thermalState == .critical
  }

  var thermalTitle: String {
    switch thermalState {
    case .nominal: "正常"
    case .fair: "やや高い"
    case .serious: "高い・軽量化中"
    case .critical: "非常に高い・軽量化中"
    @unknown default: "不明"
    }
  }

  var shortTitle: String {
    if isThermallyConstrained { return "熱" }
    return "\(min(Int(cpuPercent.rounded()), 999))%"
  }

  var accessibilityTitle: String {
    "CPU \(Int(cpuPercent.rounded()))パーセント、メモリ\(Int(memoryMB.rounded()))メガバイト、熱状態\(thermalTitle)"
  }

  var systemImage: String {
    switch thermalState {
    case .nominal: "gauge.with.dots.needle.50percent"
    case .fair: "thermometer.medium"
    case .serious: "thermometer.high"
    case .critical: "exclamationmark.triangle.fill"
    @unknown default: "gauge.with.dots.needle.50percent"
    }
  }

  var color: Color {
    switch thermalState {
    case .nominal: .green
    case .fair: .yellow
    case .serious: .orange
    case .critical: .red
    @unknown default: .secondary
    }
  }

  static var initial: Regional3DPerformanceSnapshot {
    Regional3DPerformanceSnapshot(
      cpuPercent: 0,
      memoryMB: 0,
      thermalState: ProcessInfo.processInfo.thermalState,
      lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled
    )
  }
}

@MainActor
private final class Regional3DPerformanceMonitor: ObservableObject {
  @Published private(set) var snapshot = Regional3DPerformanceSnapshot.initial

  private var previousCPUTime: Double = 0
  private var previousUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  private var timer: Timer?

  init() {
    previousCPUTime = Self.processCPUTime()
    refresh()
    let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.refresh()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  deinit {
    timer?.invalidate()
  }

  private func refresh() {
    let uptime = ProcessInfo.processInfo.systemUptime
    let cpuTime = Self.processCPUTime()
    let elapsed = max(uptime - previousUptime, 0.001)
    let cpuPercent = max((cpuTime - previousCPUTime) / elapsed * 100, 0)
    previousCPUTime = cpuTime
    previousUptime = uptime
    snapshot = Regional3DPerformanceSnapshot(
      cpuPercent: cpuPercent,
      memoryMB: Self.physicalFootprintMB(),
      thermalState: ProcessInfo.processInfo.thermalState,
      lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled
    )
  }

  nonisolated private static func processCPUTime() -> Double {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
    let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
    let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    return user + system
  }

  nonisolated private static func physicalFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
    )
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
      }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return Double(info.phys_footprint) / 1_048_576
  }
}

private enum Regional3DLocationState: Equatable {
  case notRequested
  case requesting
  case locating
  case available(accuracy: CLLocationAccuracy)
  case denied
  case failed(String)
}

private struct Regional3DControlButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.horizontal, 9)
      .padding(.vertical, 7)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 7))
      .opacity(configuration.isPressed ? 0.72 : 1)
  }
}

private extension RegionalWeatherSeries {
  static func offlinePreview(
    now: Date = Date(),
    hours: [Int] = NOMADSGFSCloudStore.shortForecastHours
  ) -> RegionalWeatherSeries {
    let frames = hours.map { hour in
      RegionalWeatherFrame.offlinePreview(forecastHour: hour, runDate: now)
    }
    return RegionalWeatherSeries(
      model: .offline,
      sourceText: "オフライン模式データ",
      runDate: now,
      cycleHourUTC: 0,
      fetchedAt: now,
      frames: frames,
      totalByteCount: 0,
      byteCountByForecastHour: [:]
    )
  }
}

private extension RegionalWeatherFrame {
  static func offlinePreview(forecastHour: Int, runDate: Date) -> RegionalWeatherFrame {
    let width = 121
    let height = 91
    var total = [Float](repeating: 0, count: width * height)
    var low = total
    var middle = total
    var high = total
    var precipitation = total
    let movement = Double(forecastHour) * 0.34

    for row in 0..<height {
      let latitude = 55 - Double(row) * 55 / Double(height - 1)
      for column in 0..<width {
        let longitude = 100 + Double(column) * 70 / Double(width - 1)
        let frontLatitude = 33.5 + sin((longitude + movement - 120) * 0.12) * 4.6
        let front = exp(-pow((latitude - frontLatitude) / 3.0, 2))
          * exp(-pow((longitude - 132 - movement) / 25, 4))
        let centerLongitude = 150 - movement * 0.42
        let centerLatitude = 13 + movement * 0.08
        let radius = hypot((longitude - centerLongitude) * 0.72, latitude - centerLatitude)
        let disturbance = exp(-pow(radius / 7.0, 2))
        let japanCloud = exp(-pow((longitude - 139) / 8, 2) - pow((latitude - 38) / 6, 2))
        let index = row * width + column
        low[index] = Float(min(max(front * 0.82 + japanCloud * 0.42 + disturbance * 0.36, 0), 1))
        middle[index] = Float(min(max(front * 0.68 + disturbance * 0.72, 0), 1))
        high[index] = Float(min(max(front * 0.56 + disturbance * 0.92, 0), 1))
        total[index] = max(low[index], max(middle[index], high[index]))
        precipitation[index] = max(0, (low[index] * 0.62 + middle[index] * 0.58 - 0.62) * 14)
      }
    }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return RegionalWeatherFrame(
      forecastHour: forecastHour,
      validTime: calendar.date(byAdding: .hour, value: forecastHour, to: runDate) ?? runDate,
      width: width,
      height: height,
      latitudeFirst: 55,
      longitudeFirst: 100,
      latitudeLast: 0,
      longitudeLast: 170,
      latitudeIncrement: 55 / Double(height - 1),
      longitudeIncrement: 70 / Double(width - 1),
      cloudLayerMode: .threeLayer,
      totalCloud: total,
      lowCloud: low,
      middleCloud: middle,
      highCloud: high,
      precipitationMMH: precipitation
    )
  }
}
