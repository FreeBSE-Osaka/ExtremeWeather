import MapKit
import SwiftUI

private enum WindSpeedUnit: String, CaseIterable, Identifiable {
  case metersPerSecond = "m/s"
  case knots = "kt"

  var id: String { rawValue }
  var title: String { rawValue }

  func value(fromMetersPerSecond speedMS: Double) -> Double {
    switch self {
    case .metersPerSecond:
      speedMS
    case .knots:
      speedMS * 1.94384
    }
  }

  func formatted(_ speedMS: Double, precision: Int = 0) -> String {
    let value = value(fromMetersPerSecond: speedMS)
    return String(format: "%.\(precision)f %@", value, rawValue)
  }

  var legendStops: [String] {
    switch self {
    case .metersPerSecond:
      ["m/s", "0", "3", "5", "10", "15", "20", "30"]
    case .knots:
      ["kt", "0", "5", "10", "20", "30", "40", "60"]
    }
  }
}

private enum WindMapLayer: String, CaseIterable, Identifiable {
  case wind
  case pressure
  case rain

  var id: String { rawValue }

  var title: String {
    switch self {
    case .wind: "風"
    case .pressure: "気圧"
    case .rain: "雨"
    }
  }

  var headline: String {
    switch self {
    case .wind: "風の流れ"
    case .pressure: "気圧場"
    case .rain: "雨雲・降水"
    }
  }

  var symbolName: String {
    switch self {
    case .wind: "wind"
    case .pressure: "barometer"
    case .rain: "cloud.rain"
    }
  }

  var accentColor: Color {
    switch self {
    case .wind: Color.orange
    case .pressure: Color.blue
    case .rain: Color.cyan
    }
  }
}

struct WindFlowView: View {
  @Environment(\.weatherAPIClient) private var weatherAPI
  @StateObject private var locationStore = MonitoringLocationStore.shared
  @AppStorage("selectedStormID") private var selectedStormID = ""
  @AppStorage("wind.renderQuality") private var renderQualityRawValue = WindRenderQuality.automatic.rawValue
  @State private var selectedModel: WindModel = .ecmwf
  @State private var speedUnit: WindSpeedUnit = .metersPerSecond
  @State private var selectedLayer: WindMapLayer = .wind
  @State private var snapshot: WindFieldSnapshot?
  @State private var frameIndex = 0
  @State private var phase: LoadingPhase = .loading
  @State private var isPlaying = false
  @State private var mapPosition = MapCameraPosition.region(WindMapViewport.initialRegion)
  @State private var visibleMapRect = WindMapViewport.initialMapRect
  @State private var isMapInteracting = false
  @State private var didReceiveInitialMapCamera = false
  @State private var mapUpdateCoordinator = WindMapUpdateCoordinator()
  @State private var renderGridCache = WindRenderGridCache()
  @State private var selectedProbe: WindProbe?
  @State private var suppressProbeTapUntil = Date.distantPast
  @State private var isOverlayCollapsed = true
  @State private var isTimelineCollapsed = false
  @State private var isObservationMode = false
  @State private var selectedStormCoordinate: CLLocationCoordinate2D?
  @State private var isWaitingForCurrentLocation = false
  @State private var lowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
  @State private var thermalState = ProcessInfo.processInfo.thermalState
  @State private var reloadRequest = 0
  @State private var windLoadTask: Task<Void, Never>?
  @State private var windLoadGeneration = UUID()

  private let client: WindFieldClient
  private let performance = DevicePerformanceProfile.current
  private let playbackTimer = Timer.publish(every: 0.62, on: .main, in: .common).autoconnect()

  init(client: WindFieldClient = .appDefault) {
    self.client = client
  }

  var body: some View {
    GeometryReader { outerGeometry in
      ZStack(alignment: .top) {
        switch phase {
        case .loading:
          if let snapshot {
            windMapContent(snapshot: snapshot, safeAreaInsets: outerGeometry.safeAreaInsets)
          } else {
            StandardWindMap(position: $mapPosition, visibleMapRect: $visibleMapRect, onCameraChange: handleMapCameraChange)
              .overlay {
                VStack(spacing: 12) {
                  ProgressView("風データを取得中")
                  Button("取得を中止", role: .cancel, action: cancelWindLoad)
                    .buttonStyle(.bordered)
                }
                .padding(14)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
              }
          }
        case .failed(let message):
          if let snapshot {
            windMapContent(snapshot: snapshot, safeAreaInsets: outerGeometry.safeAreaInsets)
          } else {
            StandardWindMap(position: $mapPosition, visibleMapRect: $visibleMapRect, onCameraChange: handleMapCameraChange)
              .overlay {
                ContentUnavailableView("風データを取得できません", systemImage: "exclamationmark.triangle", description: Text(message))
                  .padding()
                  .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
                  .padding()
              }
          }
        case .loaded:
          if let snapshot {
            windMapContent(snapshot: snapshot, safeAreaInsets: outerGeometry.safeAreaInsets)
          } else {
            StandardWindMap(position: $mapPosition, visibleMapRect: $visibleMapRect, onCameraChange: handleMapCameraChange)
          }
        }

        if !isObservationMode {
          WindMapOverlay(
            selectedModel: $selectedModel,
            speedUnit: $speedUnit,
            selectedLayer: $selectedLayer,
            renderQuality: renderQualityBinding,
            isCollapsed: $isOverlayCollapsed,
            snapshot: snapshot,
            frameIndex: $frameIndex,
            isPlaying: isPlaying,
            phase: phase
          )
          .padding(.horizontal, 12)
          .padding(.top, outerGeometry.safeAreaInsets.top + 8)
          .transition(.opacity.combined(with: .move(edge: .top)))
        }

        if !isObservationMode && shouldShowLoadingPill {
          WindLoadingPill(model: selectedModel, onCancel: cancelWindLoad)
            .padding(.top, outerGeometry.safeAreaInsets.top + (isOverlayCollapsed ? 58 : 108))
            .transition(.opacity.combined(with: .move(edge: .top)))
        }

        if !isObservationMode, case .failed(let message) = phase, snapshot != nil {
          WindInlineErrorPill(message: message)
            .padding(.top, outerGeometry.safeAreaInsets.top + (isOverlayCollapsed ? 58 : 108))
            .transition(.opacity.combined(with: .move(edge: .top)))
        }

        if !isObservationMode {
          VStack(spacing: 0) {
            Spacer()
            if let snapshot, snapshot.frames.count > 1 {
              WindBottomTimeline(
                snapshot: snapshot,
                frameIndex: $frameIndex,
                isPlaying: $isPlaying,
                isCollapsed: $isTimelineCollapsed,
                speedUnit: speedUnit,
                selectedLayer: selectedLayer
              )
              .padding(.horizontal, 10)
              .padding(.bottom, max(outerGeometry.safeAreaInsets.bottom, 8))
            } else {
              WindLayerLegend(layer: selectedLayer, speedUnit: speedUnit)
                .padding(.horizontal, 12)
                .padding(.bottom, max(outerGeometry.safeAreaInsets.bottom, 6))
            }
          }
          .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else {
          VStack {
            Spacer()
            Text("観察モード・画面をタップして操作を表示")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 12)
              .padding(.vertical, 8)
              .background(.black.opacity(0.52), in: Capsule())
              .padding(.bottom, max(outerGeometry.safeAreaInsets.bottom, 12))
              .allowsHitTesting(false)
          }
        }
      }
      .ignoresSafeArea(edges: .top)
      .simultaneousGesture(
        TapGesture().onEnded {
          guard isObservationMode else { return }
          withAnimation(.easeInOut(duration: 0.18)) {
            isObservationMode = false
          }
        }
      )
    }
    .navigationTitle("風")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .navigationBar)
    .task(id: windLoadTaskID) {
      await startWindLoad()
    }
    .task(id: selectedStormID) {
      await loadSelectedStormCoordinate()
    }
    .onChange(of: locationStore.snapshot?.updatedAt) { _, _ in
      guard isWaitingForCurrentLocation,
            let coordinate = locationStore.snapshot?.coordinate else {
        return
      }
      isWaitingForCurrentLocation = false
      focusMap(on: coordinate, latitudeSpan: 12, longitudeSpan: 16)
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("NSProcessInfoPowerStateDidChange"))) { _ in
      lowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("NSProcessInfoThermalStateDidChange"))) { _ in
      thermalState = ProcessInfo.processInfo.thermalState
    }
    .onReceive(playbackTimer) { _ in
      guard isPlaying, let snapshot, snapshot.frames.count > 1 else {
        return
      }
      withAnimation(.linear(duration: 0.18)) {
        frameIndex = (frameIndex + 1) % snapshot.frames.count
      }
    }
    .onChange(of: isPlaying) { _, playing in
      guard playing else {
        return
      }
      selectedProbe = nil
      withAnimation(.easeOut(duration: 0.18)) {
        isOverlayCollapsed = true
      }
    }
    .onChange(of: isOverlayCollapsed) { _, collapsed in
      guard !collapsed else { return }
      withAnimation(.easeInOut(duration: 0.18)) {
        isTimelineCollapsed = true
      }
    }
    .onChange(of: isTimelineCollapsed) { _, collapsed in
      guard !collapsed else { return }
      withAnimation(.easeInOut(duration: 0.18)) {
        isOverlayCollapsed = true
      }
    }
    .onDisappear {
      mapUpdateCoordinator.cancel()
      cancelWindLoad()
    }
  }

  private var selectedRenderQuality: WindRenderQuality {
    WindRenderQuality(rawValue: renderQualityRawValue) ?? .automatic
  }

  private var renderQualityBinding: Binding<WindRenderQuality> {
    Binding(
      get: { selectedRenderQuality },
      set: { renderQualityRawValue = $0.rawValue }
    )
  }

  private var renderProfile: WindRenderProfile {
    performance.windRenderProfile(
      quality: selectedRenderQuality,
      lowPowerMode: lowPowerModeEnabled,
      thermalState: thermalState
    )
  }

  @ViewBuilder
  private func windMapContent(snapshot: WindFieldSnapshot, safeAreaInsets: EdgeInsets) -> some View {
    let frame = snapshot.frame(at: frameIndex)
    GeometryReader { geometry in
      let renderGrid = renderGridCache.grid(
        size: geometry.size,
        mapRect: visibleMapRect,
        frame: frame,
        frameIndex: frameIndex,
        fetchedAt: snapshot.fetchedAt,
        usesReducedDetail: renderProfile.reducesAccents || phase == .loading
      )
      ZStack {
        StandardWindMap(position: $mapPosition, visibleMapRect: $visibleMapRect, onCameraChange: handleMapCameraChange)
        if selectedLayer != .wind {
          WindParticleCanvas(
            renderGrid: renderGrid,
            modelMaxSpeed: snapshot.maxSpeed,
            modelMaxPrecipitation: snapshot.maxPrecipitation,
            selectedLayer: selectedLayer,
            date: Date(timeIntervalSinceReferenceDate: 0),
            mapRect: visibleMapRect,
            renderMode: .staticLayers,
            renderProfile: renderProfile
          )
          .allowsHitTesting(false)
        }

        if WindParticleMetalView.isSupported, !renderGrid.isEmpty {
          WindParticleMetalView(
            field: renderGridCache.metalField(for: renderGrid, maxSpeed: snapshot.maxSpeed),
            renderProfile: renderProfile,
            reducesMotion: phase == .loading || isMapInteracting,
            showsWindBackground: selectedLayer == .wind
          )
          .opacity(isMapInteracting ? 0.28 : 1.0)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        } else {
          TimelineView(.animation(minimumInterval: 1 / renderProfile.framesPerSecond)) { timeline in
            WindParticleCanvas(
              renderGrid: renderGrid,
              modelMaxSpeed: snapshot.maxSpeed,
              modelMaxPrecipitation: snapshot.maxPrecipitation,
              selectedLayer: selectedLayer,
              date: timeline.date,
              mapRect: visibleMapRect,
              renderMode: .particles,
              isInteractionReduced: phase == .loading || isMapInteracting,
              renderProfile: renderProfile
            )
              .allowsHitTesting(false)
          }
        }

        WindCityLabels(frame: frame, size: geometry.size, mapRect: visibleMapRect, unit: speedUnit, layer: selectedLayer)
          .allowsHitTesting(false)

        WindForecastTimeGuide(isActive: isPlaying || isOverlayCollapsed)
          .allowsHitTesting(false)

        if selectedProbe == nil,
           !renderGrid.isEmpty {
          let centerWind = renderGrid.smoothWind(
            at: CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
          )
          WindCenterValuePill(wind: centerWind, unit: speedUnit, layer: selectedLayer, isActive: isPlaying || isOverlayCollapsed)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2 - 34)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
            .allowsHitTesting(false)
        }

        Button {
          updateProbe(at: CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2), size: geometry.size, frame: frame)
        } label: {
          ZStack {
            Circle()
              .fill(.black.opacity(0.22))
              .frame(width: 18, height: 18)
            Circle()
              .fill(.white)
              .frame(width: 8, height: 8)
          }
        }
        .buttonStyle(.plain)
        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        .accessibilityLabel("中央地点の風")
        .accessibilityHint("現在の地図中心付近の風速と風向を表示します")

        if let selectedProbe,
           let point = WindMapDrawing.point(latitude: selectedProbe.coordinate.latitude, longitude: selectedProbe.coordinate.longitude, size: geometry.size, mapRect: visibleMapRect, margin: 0.0) {
          let calloutPoint = calloutPosition(for: point, size: geometry.size)
          WindProbeConnector(point: point, calloutPoint: calloutPoint)
            .allowsHitTesting(false)
            .transition(.opacity)

          WindProbeCallout(probe: selectedProbe, unit: speedUnit, layer: selectedLayer) {
            closeProbeCallout()
          }
            .position(calloutPoint)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }

        if !isObservationMode {
          VStack {
            HStack {
              Spacer()
              WindSideControls(
                selectedLayer: $selectedLayer,
                hasStormFocus: selectedStormCoordinate != nil,
                onHome: resetWindViewport,
                onLocation: focusCurrentLocation,
                onStorm: focusSelectedStorm,
                onZoomIn: {
                  zoomWindMap(by: 0.62)
                },
                onZoomOut: {
                  zoomWindMap(by: 1.55)
                },
                onProbe: {
                  updateProbe(at: CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2), size: geometry.size, frame: frame)
                },
                onReload: {
                  reloadRequest += 1
                },
                onObserve: {
                  selectedProbe = nil
                  isPlaying = false
                  withAnimation(.easeInOut(duration: 0.18)) {
                    isObservationMode = true
                  }
                }
              )
              .padding(.trailing, 10)
              .padding(.top, safeAreaInsets.top + (isOverlayCollapsed ? 68 : 190))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            Spacer(minLength: isTimelineCollapsed ? 76 : 214)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .contentShape(Rectangle())
      .simultaneousGesture(
        SpatialTapGesture()
          .onEnded { value in
            guard shouldAcceptMapProbeTap(value.location, in: geometry.size) else {
              return
            }
            updateProbe(at: value.location, size: geometry.size, frame: frame)
          }
      )
      .accessibilityElement(children: .contain)
      .accessibilityLabel("風マップ")
      .accessibilityHint("タップした地点の風速と風向を表示します")
    }
  }

  private var shouldShowLoadingPill: Bool {
    if case .loading = phase, snapshot != nil {
      return true
    }
    return false
  }

  private var windLoadTaskID: String {
    "\(selectedModel.rawValue)|\(reloadRequest)"
  }

  @MainActor
  private func startWindLoad() async {
    windLoadTask?.cancel()
    let generation = UUID()
    windLoadGeneration = generation
    let task = Task { @MainActor in
      await loadWind(generation: generation)
    }
    windLoadTask = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    if windLoadGeneration == generation {
      windLoadTask = nil
    }
  }

  @MainActor
  private func cancelWindLoad() {
    windLoadGeneration = UUID()
    windLoadTask?.cancel()
    windLoadTask = nil
    isPlaying = false
    phase = snapshot == nil ? .failed("風データの取得を中止しました。再読み込みできます。") : .loaded
  }

  @MainActor
  private func loadWind(generation: UUID) async {
    let shouldKeepStatusVisible = snapshot != nil
    let startedAt = Date()
    let requestedValidTime = snapshot?.frame(at: frameIndex).validTime
    phase = .loading
    isPlaying = false
    do {
      let fetchedSnapshot = try await client.fetchSnapshot(selectedModel)
      try Task.checkCancellation()
      await keepRefreshStatusVisibleIfNeeded(startedAt: startedAt, enabled: shouldKeepStatusVisible)
      guard windLoadGeneration == generation, !Task.isCancelled else { return }
      snapshot = fetchedSnapshot
      frameIndex = nearestFrameIndex(in: fetchedSnapshot, to: requestedValidTime)
      selectedProbe = nil
      phase = .loaded
    } catch is CancellationError {
      return
    } catch let error as URLError where error.code == .cancelled {
      return
    } catch {
      await keepRefreshStatusVisibleIfNeeded(startedAt: startedAt, enabled: shouldKeepStatusVisible)
      guard windLoadGeneration == generation, !Task.isCancelled else { return }
      selectedProbe = nil
      phase = .failed(error.localizedDescription)
    }
  }

  private func nearestFrameIndex(in snapshot: WindFieldSnapshot, to validTime: Date?) -> Int {
    guard let validTime, !snapshot.frames.isEmpty else {
      return 0
    }
    let candidate = snapshot.frames.indices.min { lhs, rhs in
      let lhsInterval = abs((snapshot.frames[lhs].validTime ?? .distantPast).timeIntervalSince(validTime))
      let rhsInterval = abs((snapshot.frames[rhs].validTime ?? .distantPast).timeIntervalSince(validTime))
      return lhsInterval < rhsInterval
    }
    return candidate ?? 0
  }

  private func keepRefreshStatusVisibleIfNeeded(startedAt: Date, enabled: Bool) async {
    guard enabled else {
      return
    }
    let elapsed = Date().timeIntervalSince(startedAt)
    let minimumDuration = 0.70
    guard elapsed < minimumDuration else {
      return
    }
    try? await Task.sleep(nanoseconds: UInt64((minimumDuration - elapsed) * 1_000_000_000))
  }

  private func handleMapCameraChange(_ mapRect: MKMapRect) {
    guard didReceiveInitialMapCamera else {
      didReceiveInitialMapCamera = true
      visibleMapRect = mapRect
      mapUpdateCoordinator.registerInitial(mapRect)
      return
    }

    let accepted = mapUpdateCoordinator.submit(mapRect) { committedRect in
      visibleMapRect = committedRect
      isMapInteracting = false
    }
    guard accepted else {
      return
    }

    if !isMapInteracting {
      isMapInteracting = true
    }
    if !isOverlayCollapsed {
      withAnimation(.easeOut(duration: 0.18)) {
        isOverlayCollapsed = true
      }
    }
  }

  private func resetWindViewport() {
    selectedProbe = nil
    withAnimation(.easeInOut(duration: 0.24)) {
      mapPosition = .region(WindMapViewport.initialRegion)
      visibleMapRect = WindMapViewport.initialMapRect
    }
  }

  private func loadSelectedStormCoordinate() async {
    guard !selectedStormID.isEmpty else {
      selectedStormCoordinate = nil
      return
    }
    let storms = (try? await weatherAPI.fetchStorms()) ?? []
    let selectedStorm = storms.first { storm in
      storm.matchesWindSelectionID(selectedStormID)
    }
    guard let latitude = selectedStorm?.latitude,
          let longitude = selectedStorm?.longitude else {
      selectedStormCoordinate = nil
      return
    }
    selectedStormCoordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }

  private func focusSelectedStorm() {
    guard let coordinate = selectedStormCoordinate else {
      return
    }
    focusMap(on: coordinate, latitudeSpan: 18, longitudeSpan: 24)
  }

  private func focusCurrentLocation() {
    isWaitingForCurrentLocation = true
    locationStore.requestGPSLocation()
    if let coordinate = locationStore.snapshot?.coordinate {
      focusMap(on: coordinate, latitudeSpan: 12, longitudeSpan: 16)
    }
  }

  private func focusMap(on coordinate: CLLocationCoordinate2D, latitudeSpan: Double, longitudeSpan: Double) {
    let currentRegion = WindMapViewport.region(for: visibleMapRect)
    let nextRegion = MKCoordinateRegion(
      center: coordinate,
      span: MKCoordinateSpan(
        latitudeDelta: min(max(currentRegion.span.latitudeDelta, 6), latitudeSpan),
        longitudeDelta: min(max(currentRegion.span.longitudeDelta, 8), longitudeSpan)
      )
    )
    selectedProbe = nil
    withAnimation(.easeInOut(duration: 0.24)) {
      mapPosition = .region(nextRegion)
      visibleMapRect = WindMapViewport.mapRect(for: nextRegion)
      isOverlayCollapsed = true
    }
  }

  private func zoomWindMap(by factor: Double) {
    let currentRegion = WindMapViewport.region(for: visibleMapRect)
    let nextSpan = MKCoordinateSpan(
      latitudeDelta: min(max(currentRegion.span.latitudeDelta * factor, 2.0), 75.0),
      longitudeDelta: min(max(currentRegion.span.longitudeDelta * factor, 2.4), 95.0)
    )
    let nextRegion = MKCoordinateRegion(center: currentRegion.center, span: nextSpan)
    selectedProbe = nil
    withAnimation(.easeInOut(duration: 0.20)) {
      mapPosition = .region(nextRegion)
      visibleMapRect = WindMapViewport.mapRect(for: nextRegion)
    }
  }

  private func updateProbe(at point: CGPoint, size: CGSize, frame: WindFieldFrame) {
    guard !frame.points.isEmpty else {
      selectedProbe = nil
      return
    }
    let coordinate = WindMapDrawing.coordinate(at: point, size: size, mapRect: visibleMapRect)
    let index = WindSpatialIndex(points: frame.points)
    let wind = WindFieldInterpolator.wind(
      latitude: coordinate.latitude,
      longitude: coordinate.longitude,
      index: index,
      fallback: frame.points
    )
    withAnimation(.easeOut(duration: 0.16)) {
      selectedProbe = WindProbe(coordinate: coordinate, wind: wind, validTime: frame.validTime)
    }
  }

  private func closeProbeCallout() {
    suppressProbeTapUntil = Date().addingTimeInterval(0.35)
    withAnimation(.easeOut(duration: 0.14)) {
      selectedProbe = nil
    }
  }

  private func centerWind(for frame: WindFieldFrame) -> WindVectorPoint? {
    guard !frame.points.isEmpty else {
      return nil
    }
    let coordinate = MKMapPoint(x: visibleMapRect.midX, y: visibleMapRect.midY).coordinate
    let index = WindSpatialIndex(points: frame.points)
    return WindFieldInterpolator.wind(
      latitude: coordinate.latitude,
      longitude: coordinate.longitude,
      index: index,
      fallback: frame.points
    )
  }

  private func shouldAcceptMapProbeTap(_ point: CGPoint, in size: CGSize) -> Bool {
    guard Date() >= suppressProbeTapUntil else {
      return false
    }
    let topControlHeight: CGFloat = isOverlayCollapsed ? 124 : 184
    let bottomTimelineHeight: CGFloat = isTimelineCollapsed ? 74 : 218
    let sideControlWidth: CGFloat = 98

    guard point.y > topControlHeight else {
      return false
    }
    guard point.y < size.height - bottomTimelineHeight else {
      return false
    }
    guard point.x < size.width - sideControlWidth else {
      return false
    }
    return true
  }

  private func calloutPosition(for point: CGPoint, size: CGSize) -> CGPoint {
    CGPoint(
      x: min(max(point.x, 88), max(size.width - 88, 88)),
      y: min(max(point.y - 58, 110), max(size.height - 150, 110))
    )
  }
}

private extension StormSummary {
  func matchesWindSelectionID(_ selectionID: String) -> Bool {
    let normalizedSelection = selectionID
      .lowercased()
      .replacingOccurrences(of: "jtwc-", with: "")
      .replacingOccurrences(of: "jma-", with: "")
    let normalizedStorm = "\(id) \(displayName)"
      .lowercased()
      .replacingOccurrences(of: "jtwc-", with: "")
      .replacingOccurrences(of: "jma-", with: "")
    return !normalizedSelection.isEmpty && normalizedStorm.contains(normalizedSelection)
  }
}

private enum WindMapViewport {
  static let initialRegion = MKCoordinateRegion(
    center: CLLocationCoordinate2D(latitude: 30.5, longitude: 139.0),
    span: MKCoordinateSpan(latitudeDelta: 41.0, longitudeDelta: 50.0)
  )

  static var initialMapRect: MKMapRect {
    mapRect(for: initialRegion)
  }

  static func mapRect(for region: MKCoordinateRegion) -> MKMapRect {
    let topLeft = MKMapPoint(
      CLLocationCoordinate2D(
        latitude: region.center.latitude + region.span.latitudeDelta / 2,
        longitude: region.center.longitude - region.span.longitudeDelta / 2
      )
    )
    let bottomRight = MKMapPoint(
      CLLocationCoordinate2D(
        latitude: region.center.latitude - region.span.latitudeDelta / 2,
        longitude: region.center.longitude + region.span.longitudeDelta / 2
      )
    )
    return MKMapRect(
      x: min(topLeft.x, bottomRight.x),
      y: min(topLeft.y, bottomRight.y),
      width: abs(bottomRight.x - topLeft.x),
      height: abs(bottomRight.y - topLeft.y)
    )
  }

  static func region(for mapRect: MKMapRect) -> MKCoordinateRegion {
    let center = MKMapPoint(x: mapRect.midX, y: mapRect.midY).coordinate
    let topLeft = MKMapPoint(x: mapRect.minX, y: mapRect.minY).coordinate
    let bottomRight = MKMapPoint(x: mapRect.maxX, y: mapRect.maxY).coordinate
    return MKCoordinateRegion(
      center: center,
      span: MKCoordinateSpan(
        latitudeDelta: abs(topLeft.latitude - bottomRight.latitude),
        longitudeDelta: abs(bottomRight.longitude - topLeft.longitude)
      )
    )
  }

  static func hasMeaningfulMovement(from previous: MKMapRect, to current: MKMapRect) -> Bool {
    let positionDelta = abs(previous.midX - current.midX) + abs(previous.midY - current.midY)
    let sizeDelta = abs(previous.width - current.width) + abs(previous.height - current.height)
    let positionThreshold = max(previous.width + previous.height, 1) * 0.0015
    let sizeThreshold = max(previous.width + previous.height, 1) * 0.0015
    return positionDelta > positionThreshold || sizeDelta > sizeThreshold
  }
}

/// MapKitはドラッグ中に毎フレームカメラ位置を通知する。
/// そのたびに風格子を再補間すると地図自体のジェスチャーを塞ぐため、
/// 最終位置だけを短いデバウンス後に風レイヤーへ反映する。
@MainActor
private final class WindMapUpdateCoordinator {
  private var latestRect: MKMapRect?
  private var commitTask: Task<Void, Never>?

  func registerInitial(_ mapRect: MKMapRect) {
    latestRect = mapRect
  }

  @discardableResult
  func submit(
    _ mapRect: MKMapRect,
    commit: @escaping @MainActor (MKMapRect) -> Void
  ) -> Bool {
    if let latestRect,
       !WindMapViewport.hasMeaningfulMovement(from: latestRect, to: mapRect) {
      return false
    }
    latestRect = mapRect
    commitTask?.cancel()
    commitTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 170_000_000)
      guard !Task.isCancelled,
            let finalRect = self?.latestRect else { return }
      commit(finalRect)
    }
    return true
  }

  func cancel() {
    commitTask?.cancel()
    commitTask = nil
  }
}

/// SwiftUIの再評価では同じ表示範囲の格子を再利用する。
/// MapCameraPositionがドラッグ中に変化しても、CPU風補間とMetalバッファ変換は
/// 確定した表示範囲・予報時刻が変わるまで1回だけにする。
private final class WindRenderGridCache {
  private struct Key: Equatable {
    var width: Int
    var height: Int
    var minX: Int64
    var minY: Int64
    var mapWidth: Int64
    var mapHeight: Int64
    var frameIndex: Int
    var validTime: Int64
    var fetchedAt: Int64
    var pointCount: Int
    var usesReducedDetail: Bool
  }

  private var key: Key?
  private var cachedGrid: WindRenderGrid?
  private var cachedMetalField: WindMetalField?
  private var cachedMetalMaxSpeed = -Double.infinity

  func grid(
    size: CGSize,
    mapRect: MKMapRect,
    frame: WindFieldFrame,
    frameIndex: Int,
    fetchedAt: Date,
    usesReducedDetail: Bool
  ) -> WindRenderGrid {
    let nextKey = Key(
      width: Int(size.width.rounded()),
      height: Int(size.height.rounded()),
      minX: Self.quantized(mapRect.minX),
      minY: Self.quantized(mapRect.minY),
      mapWidth: Self.quantized(mapRect.width),
      mapHeight: Self.quantized(mapRect.height),
      frameIndex: frameIndex,
      validTime: Int64((frame.validTime?.timeIntervalSince1970 ?? 0).rounded()),
      fetchedAt: Int64(fetchedAt.timeIntervalSince1970.rounded()),
      pointCount: frame.points.count,
      usesReducedDetail: usesReducedDetail
    )
    if key == nextKey, let cachedGrid {
      return cachedGrid
    }

    let spatialIndex = WindSpatialIndex(points: frame.points)
    let grid = WindRenderGrid(
      size: size,
      mapRect: mapRect,
      index: spatialIndex,
      fallback: frame.points,
      usesReducedDetail: usesReducedDetail
    )
    key = nextKey
    cachedGrid = grid
    cachedMetalField = nil
    cachedMetalMaxSpeed = -Double.infinity
    return grid
  }

  func metalField(for grid: WindRenderGrid, maxSpeed: Double) -> WindMetalField {
    if abs(cachedMetalMaxSpeed - maxSpeed) < 0.0001,
       let cachedMetalField {
      return cachedMetalField
    }
    let field = grid.metalField(maxSpeed: maxSpeed)
    cachedMetalField = field
    cachedMetalMaxSpeed = maxSpeed
    return field
  }

  private static func quantized(_ value: Double) -> Int64 {
    guard value.isFinite else { return 0 }
    return Int64((value * 100).rounded())
  }
}

private struct StandardWindMap: View {
  @Binding var position: MapCameraPosition
  @Binding var visibleMapRect: MKMapRect
  var onCameraChange: (MKMapRect) -> Void = { _ in }

  var body: some View {
    Map(position: $position, interactionModes: [.pan, .zoom])
      .mapStyle(.standard(elevation: .flat, pointsOfInterest: .including([.airport, .publicTransport]), showsTraffic: false))
      .onMapCameraChange(frequency: .continuous) { context in
        onCameraChange(context.rect)
      }
      .overlay {
        Rectangle()
          .fill(.black.opacity(0.00))
          .allowsHitTesting(false)
      }
    .ignoresSafeArea(edges: .top)
  }
}

private struct WindLayerLegend: View {
  var layer: WindMapLayer
  var speedUnit: WindSpeedUnit

  var body: some View {
    HStack(spacing: 0) {
      ForEach(labels.indices, id: \.self) { index in
        Text(labels[index])
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 4)
          .background(colors[index].opacity(index == 0 ? 0 : 0.95))
      }
    }
    .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 8))
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  private var labels: [String] {
    switch layer {
    case .wind:
      speedUnit.legendStops
    case .pressure:
      ["hPa", "996", "1000", "1004", "1008", "1012", "1016", "1020"]
    case .rain:
      ["mm/h", "0", "0.5", "1", "3", "8", "16", "30"]
    }
  }

  private var colors: [Color] {
    switch layer {
    case .wind:
      WindLayerPalette.windLegendColors
    case .pressure:
      WindLayerPalette.pressureLegendColors
    case .rain:
      WindLayerPalette.rainLegendColors
    }
  }
}

private enum WindLayerPalette {
  private typealias Stop = (value: Double, red: Double, green: Double, blue: Double)

  static let windLegendColors: [Color] = [.clear] + [0, 5, 10, 20, 30, 40, 60].map { wind(speedKt: Double($0)) }
  static let pressureLegendColors: [Color] = [.clear] + [996, 1000, 1004, 1008, 1012, 1016, 1020].map { pressure(hPa: Double($0)) }
  static let rainLegendColors: [Color] = [.clear] + [0, 0.5, 1, 3, 8, 16, 30].map { rain(mmPerHour: Double($0)) }

  static func wind(speedMS: Double) -> Color {
    wind(speedKt: speedMS * 1.94384)
  }

  static func pressure(hPa: Double?) -> Color {
    guard let hPa else {
      return Color(red: 0.08, green: 0.45, blue: 0.66)
    }
    return pressure(hPa: hPa)
  }

  static func rain(mmPerHour: Double) -> Color {
    interpolate(
      value: mmPerHour,
      stops: [
        (0.0, 0.05, 0.30, 0.72),
        (0.1, 0.04, 0.52, 0.82),
        (0.5, 0.04, 0.62, 0.84),
        (1.0, 0.08, 0.72, 0.34),
        (3.0, 0.95, 0.78, 0.18),
        (8.0, 0.91, 0.42, 0.18),
        (16.0, 0.78, 0.12, 0.58),
        (30.0, 0.44, 0.12, 0.72)
      ]
    )
  }

  private static func wind(speedKt: Double) -> Color {
    interpolate(
      value: speedKt,
	      stops: [
	        (0.0, 0.10, 0.24, 0.72),
	        (3.0, 0.08, 0.38, 0.86),
	        (5.0, 0.06, 0.54, 0.90),
	        (8.0, 0.04, 0.66, 0.78),
	        (10.0, 0.05, 0.72, 0.54),
	        (15.0, 0.12, 0.77, 0.30),
	        (20.0, 0.45, 0.78, 0.25),
	        (25.0, 0.78, 0.67, 0.24),
	        (30.0, 0.94, 0.49, 0.22),
	        (35.0, 0.90, 0.30, 0.36),
	        (40.0, 0.83, 0.20, 0.56),
	        (50.0, 0.72, 0.15, 0.76),
	        (60.0, 0.47, 0.16, 0.92),
	        (80.0, 0.36, 0.11, 0.70)
	      ]
	    )
	  }

  private static func pressure(hPa: Double) -> Color {
    interpolate(
      value: hPa,
      stops: [
        (992.0, 0.46, 0.18, 0.68),
        (996.0, 0.34, 0.27, 0.78),
        (1000.0, 0.18, 0.44, 0.82),
        (1004.0, 0.05, 0.58, 0.80),
        (1008.0, 0.08, 0.66, 0.42),
        (1012.0, 0.72, 0.68, 0.28),
        (1016.0, 0.87, 0.43, 0.20),
        (1024.0, 0.72, 0.14, 0.18)
      ]
    )
  }

  private static func interpolate(value: Double, stops: [Stop]) -> Color {
    guard let first = stops.first else {
      return .clear
    }
    guard value > first.value else {
      return color(first)
    }
    for index in 1..<stops.count {
      let previous = stops[index - 1]
      let next = stops[index]
      guard value <= next.value else {
        continue
      }
      let ratio = max(0, min(1, (value - previous.value) / max(next.value - previous.value, 0.0001)))
      return Color(
        red: previous.red + (next.red - previous.red) * ratio,
        green: previous.green + (next.green - previous.green) * ratio,
        blue: previous.blue + (next.blue - previous.blue) * ratio
      )
    }
    return color(stops[stops.count - 1])
  }

  private static func color(_ stop: Stop) -> Color {
    Color(red: stop.red, green: stop.green, blue: stop.blue)
  }
}

private struct WindMapOverlay: View {
  @Binding var selectedModel: WindModel
  @Binding var speedUnit: WindSpeedUnit
  @Binding var selectedLayer: WindMapLayer
  @Binding var renderQuality: WindRenderQuality
  @Binding var isCollapsed: Bool
  var snapshot: WindFieldSnapshot?
  @Binding var frameIndex: Int
  var isPlaying: Bool
  var phase: LoadingPhase

  var body: some View {
    Group {
      if isCollapsed {
        compactBody
      } else {
        expandedBody
      }
    }
    .animation(.easeInOut(duration: 0.18), value: isCollapsed)
  }

  private var expandedBody: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Picker("モデル", selection: $selectedModel) {
          ForEach(WindModel.allCases) { model in
            Text(model.title).tag(model)
          }
        }
        .pickerStyle(.segmented)

        Menu {
          Picker("描画品質", selection: $renderQuality) {
            ForEach(WindRenderQuality.allCases) { quality in
              Label(quality.title, systemImage: quality.systemImage).tag(quality)
            }
          }
        } label: {
          Image(systemName: renderQuality.systemImage)
            .font(.caption.weight(.bold))
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .background(.white.opacity(0.22), in: Circle())
        .accessibilityLabel("描画品質 \(renderQuality.title)")

        Button {
          isCollapsed = true
        } label: {
          Image(systemName: "chevron.up")
            .font(.caption.weight(.bold))
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .background(.white.opacity(0.22), in: Circle())
        .accessibilityLabel("上部パネルを折りたたむ")
      }

      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 4) {
          Label(selectedLayer.headline, systemImage: selectedLayer.symbolName)
            .font(.headline)
          Text(sourceLine)
            .font(.caption)
            .foregroundStyle(.secondary)
          Picker("単位", selection: $speedUnit) {
            ForEach(WindSpeedUnit.allCases) { unit in
              Text(unit.title).tag(unit)
            }
          }
          .pickerStyle(.segmented)
          .frame(width: 104)

          Picker("表示", selection: $selectedLayer) {
            ForEach(WindMapLayer.allCases) { layer in
              Text(layer.title).tag(layer)
            }
          }
          .pickerStyle(.segmented)
          .frame(width: 150)
        }
        Spacer()
        if let snapshot {
          let frame = snapshot.frame(at: frameIndex)
          VStack(alignment: .trailing, spacing: 4) {
            Text(summaryText(for: frame))
              .font(.subheadline.weight(.semibold))
            Text(timeText(frame, fallback: snapshot))
              .font(.caption2)
              .foregroundStyle(.secondary)
            Label(fetchText(snapshot), systemImage: phase == .loading ? "arrow.clockwise" : "clock")
              .font(.caption2)
              .foregroundStyle(phase == .loading ? .orange : .secondary)
          }
        }
      }
    }
    .padding(12)
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
  }

  private var compactBody: some View {
    Button {
      isCollapsed = false
    } label: {
      HStack(spacing: 8) {
        Image(systemName: selectedLayer.symbolName)
          .font(.subheadline.weight(.bold))
          .frame(width: 22)
        VStack(alignment: .leading, spacing: 1) {
          Text(selectedLayer.headline)
            .font(.subheadline.weight(.semibold))
          Text(compactSecondaryLine)
            .font(.caption2)
            .foregroundStyle(isPlaying ? .orange : .secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 8)
        if let snapshot {
          Text(summaryText(for: snapshot.frame(at: frameIndex)))
            .font(.caption.weight(.bold))
            .monospacedDigit()
            .lineLimit(1)
        }
        Image(systemName: renderQuality.systemImage)
          .font(.caption2.weight(.bold))
          .foregroundStyle(.secondary)
        Image(systemName: "chevron.down")
          .font(.caption.weight(.bold))
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      .background(.thinMaterial, in: Capsule())
      .overlay(
        Capsule()
          .stroke(.white.opacity(0.30), lineWidth: 0.8)
      )
    }
    .buttonStyle(.plain)
    .accessibilityLabel("上部パネルを展開")
  }

  private var compactSecondaryLine: String {
    if isPlaying {
      return "再生中 / \(sourceLine)"
    }
    return sourceLine
  }

  private var sourceLine: String {
    if let snapshot {
      return snapshot.sourceText ?? snapshot.model.sourceText
    }
    if phase == .loading {
      return "GFS/ECMWFを取得中"
    }
    return "GFS/ECMWF 10m風"
  }

  private func timeText(_ frame: WindFieldFrame, fallback snapshot: WindFieldSnapshot) -> String {
    guard let validTime = frame.validTime ?? snapshot.validTime else {
      return "取得 \(snapshot.fetchedAt.formatted(date: .omitted, time: .shortened))"
    }
    let provenance = frame.provenance.statusText.map { "・\($0)" } ?? ""
    return "予想 \(validTime.formatted(date: .numeric, time: .shortened))\(provenance)"
  }

  private func fetchText(_ snapshot: WindFieldSnapshot) -> String {
    "取得 \(snapshot.fetchedAt.formatted(date: .omitted, time: .shortened))"
  }

  private func summaryText(for frame: WindFieldFrame) -> String {
    switch selectedLayer {
    case .wind:
      return "最大 \(speedUnit.formatted(frame.maxSpeed, precision: 1))"
    case .pressure:
      let pressures = frame.points.compactMap(\.pressureHPa)
      guard let minPressure = pressures.min(),
            let maxPressure = pressures.max() else {
        return "気圧 -- hPa"
      }
      return "\(Int(minPressure.rounded()))-\(Int(maxPressure.rounded())) hPa"
    case .rain:
      return String(format: "最大 %.1f mm/h", frame.maxPrecipitation)
    }
  }
}

private struct WindSideControls: View {
  @Binding var selectedLayer: WindMapLayer
  var hasStormFocus: Bool
  var onHome: () -> Void
  var onLocation: () -> Void
  var onStorm: () -> Void
  var onZoomIn: () -> Void
  var onZoomOut: () -> Void
  var onProbe: () -> Void
  var onReload: () -> Void
  var onObserve: () -> Void

  var body: some View {
    VStack(spacing: 6) {
      toolbarGroup {
        controlGrid {
          ForEach(WindMapLayer.allCases) { layer in
            layerButton(layer)
          }
        }
      }

      toolbarGroup {
        controlGrid {
          controlButton(systemName: "house.fill", label: "初期表示に戻す", action: onHome)
          controlButton(systemName: "location.fill", label: "現在地へ移動", action: onLocation)
          controlButton(systemName: "hurricane", label: "選択中の台風へ移動", isEnabled: hasStormFocus, action: onStorm)
          controlButton(systemName: "plus", label: "拡大", action: onZoomIn)
          controlButton(systemName: "minus", label: "縮小", action: onZoomOut)
        }
      }

      toolbarGroup {
        controlGrid {
          controlButton(systemName: "scope", label: "中央地点の風", action: onProbe)
          controlButton(systemName: "eye.fill", label: "観察モード", action: onObserve)
          controlButton(systemName: "arrow.clockwise", label: "風データ再取得", action: onReload)
        }
      }
    }
    .frame(width: 82)
    .padding(4)
    .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 18))
    .overlay(
      RoundedRectangle(cornerRadius: 18)
        .stroke(.white.opacity(0.18), lineWidth: 0.8)
    )
    .shadow(color: .black.opacity(0.24), radius: 10, x: 0, y: 5)
  }

  private func layerButton(_ layer: WindMapLayer) -> some View {
    Button {
      withAnimation(.easeInOut(duration: 0.18)) {
        selectedLayer = layer
      }
    } label: {
      VStack(spacing: 2) {
        Image(systemName: layer.symbolName)
          .font(.system(size: 15, weight: .bold))
          .frame(width: 30, height: 27)
        if selectedLayer == layer {
          Text(layer.title)
            .font(.system(size: 8, weight: .heavy))
            .lineLimit(1)
        }
      }
      .foregroundStyle(selectedLayer == layer ? .black : .white)
      .frame(width: 32, height: selectedLayer == layer ? 38 : 31)
      .background(selectedLayer == layer ? Color.orange : .white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
      .overlay(
        RoundedRectangle(cornerRadius: 14)
          .stroke(selectedLayer == layer ? .white.opacity(0.72) : .white.opacity(0.13), lineWidth: 0.8)
      )
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(layer.title)レイヤー")
  }

  private func controlButton(systemName: String, label: String, isEnabled: Bool = true, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
          RoundedRectangle(cornerRadius: 12)
            .stroke(.white.opacity(0.12), lineWidth: 0.7)
        )
    }
    .buttonStyle(.plain)
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : 0.38)
    .accessibilityLabel(label)
  }

  private func controlGrid<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    LazyVGrid(
      columns: [GridItem(.fixed(34), spacing: 6), GridItem(.fixed(34), spacing: 6)],
      spacing: 4
    ) {
      content()
    }
  }

  private func toolbarGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(spacing: 5) {
      content()
    }
    .padding(.vertical, 4)
    .padding(.horizontal, 2)
    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
  }
}

private struct WindLoadingPill: View {
  var model: WindModel
  var onCancel: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      ProgressView()
        .controlSize(.small)
        .tint(.white)
      Text("\(model.title) 風データ更新中")
        .font(.caption.weight(.semibold))
      Button(action: onCancel) {
        Image(systemName: "xmark.circle.fill")
      }
      .buttonStyle(.plain)
      .accessibilityLabel("風データの取得を中止")
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.black.opacity(0.52), in: Capsule())
    .overlay(
      Capsule()
        .stroke(.white.opacity(0.20), lineWidth: 0.7)
    )
    .shadow(color: .black.opacity(0.20), radius: 8, x: 0, y: 4)
    .accessibilityLabel("\(model.title) 風データ更新中")
  }
}

private struct WindInlineErrorPill: View {
  var message: String

  var body: some View {
    Label(shortMessage, systemImage: "exclamationmark.triangle.fill")
      .font(.caption.weight(.semibold))
      .foregroundStyle(.white)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(Color.red.opacity(0.72), in: Capsule())
      .overlay(
        Capsule()
          .stroke(.white.opacity(0.22), lineWidth: 0.7)
      )
      .shadow(color: .black.opacity(0.20), radius: 8, x: 0, y: 4)
      .accessibilityLabel(shortMessage)
  }

  private var shortMessage: String {
    if message.count > 18 {
      return "更新に失敗しました"
    }
    return message
  }
}

private struct WindBottomTimeline: View {
  var snapshot: WindFieldSnapshot
  @Binding var frameIndex: Int
  @Binding var isPlaying: Bool
  @Binding var isCollapsed: Bool
  var speedUnit: WindSpeedUnit
  var selectedLayer: WindMapLayer
  @State private var isTimePickerPresented = false

  var body: some View {
    Group {
      if isCollapsed {
        compactBody
      } else {
        expandedBody
      }
    }
    .animation(.easeInOut(duration: 0.18), value: isCollapsed)
    .sheet(isPresented: $isTimePickerPresented) {
      WindTimePickerSheet(
        snapshot: snapshot,
        frameIndex: $frameIndex,
        isPlaying: $isPlaying
      )
      .presentationDetents([.medium, .large])
    }
  }

  private var expandedBody: some View {
    VStack(spacing: 7) {
      HStack(alignment: .center, spacing: 10) {
        Button {
          isPlaying.toggle()
        } label: {
          Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .font(.title3.weight(.bold))
            .frame(width: 46, height: 42)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isPlaying ? .black : .white)
        .background(isPlaying ? Color.orange : .white.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10)
            .stroke(isPlaying ? .white.opacity(0.78) : .white.opacity(0.20), lineWidth: isPlaying ? 1.6 : 0.8)
        )
        .shadow(color: isPlaying ? Color.orange.opacity(0.35) : .clear, radius: 8, x: 0, y: 0)
        .animation(.easeInOut(duration: 0.15), value: isPlaying)

        Button {
          jump(by: -8)
        } label: {
          Image(systemName: "chevron.left")
            .font(.subheadline.weight(.bold))
            .frame(width: 30, height: 34)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.92))

        Spacer(minLength: 4)
        timeBubble
        Spacer(minLength: 4)

        Button {
          jump(by: 8)
        } label: {
          Image(systemName: "chevron.right")
            .font(.subheadline.weight(.bold))
            .frame(width: 30, height: 34)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.92))

        Button {
          isCollapsed = true
        } label: {
          Image(systemName: "chevron.down")
            .font(.caption.weight(.bold))
            .frame(width: 30, height: 34)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.92))
        .accessibilityLabel("時間パネルを折りたたむ")
      }

      WindTimelineScrubber(snapshot: snapshot, frameIndex: $frameIndex, isPlaying: $isPlaying)
        .padding(.horizontal, 4)

      WindDateRail(snapshot: snapshot, frameIndex: $frameIndex, isPlaying: $isPlaying)
        .padding(.top, -1)

      WindLeadTicks(snapshot: snapshot, frameIndex: frameIndex)
        .padding(.top, -4)

      HStack {
        Text(dayText(for: 0))
        Spacer()
        Text("1時間表示")
        Spacer()
        Text(dayText(for: snapshot.frames.count - 1))
      }
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.78))

      WindLayerLegend(layer: selectedLayer, speedUnit: speedUnit)
    }
    .padding(.horizontal, 10)
    .padding(.top, 9)
    .padding(.bottom, 10)
    .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .stroke(.white.opacity(0.12), lineWidth: 0.8)
    )
  }

  private var compactBody: some View {
    HStack(spacing: 9) {
      Button {
        isPlaying.toggle()
      } label: {
        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
          .font(.subheadline.weight(.bold))
          .frame(width: 38, height: 36)
      }
      .buttonStyle(.plain)
      .foregroundStyle(isPlaying ? .black : .white)
      .background(isPlaying ? Color.orange : .white.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))

      Button {
        isTimePickerPresented = true
      } label: {
        VStack(alignment: .leading, spacing: 1) {
          Text(timeText)
            .font(.subheadline.weight(.heavy))
            .monospacedDigit()
          Text(compactStatusText)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white.opacity(0.70))
        }
        .foregroundStyle(.white)
      }
      .buttonStyle(.plain)

      Spacer(minLength: 4)

      Button {
        isCollapsed = false
      } label: {
        Image(systemName: "chevron.up")
          .font(.caption.weight(.bold))
          .frame(width: 36, height: 36)
      }
      .buttonStyle(.plain)
      .foregroundStyle(.white)
      .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
      .accessibilityLabel("時間パネルを展開")
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .stroke(.white.opacity(0.12), lineWidth: 0.8)
    )
  }

  private var timeBubble: some View {
    Button {
      isPlaying = false
      isTimePickerPresented = true
    } label: {
      VStack(spacing: 0) {
      VStack(spacing: 1) {
        Text(timeText)
          .font(.system(size: 18, weight: .heavy))
          .monospacedDigit()
        Text(leadTimeText)
          .font(.caption2.weight(.bold))
          .monospacedDigit()
          .foregroundStyle(.white.opacity(0.86))
      }
      .foregroundStyle(.white)
      .padding(.horizontal, 18)
      .padding(.vertical, 7)
      .background(Color.orange, in: Capsule())
      .shadow(color: .black.opacity(0.25), radius: 5, x: 0, y: 3)

      TrianglePointer()
        .fill(Color.orange)
        .frame(width: 18, height: 9)
        .rotationEffect(.degrees(180))
        .offset(y: -1)
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel("予想時刻 \(timeText) \(leadTimeText)")
    .accessibilityHint("時刻一覧を開きます")
  }

  private var compactStatusText: String {
    let status = snapshot.frame(at: frameIndex).provenance.statusText ?? "モデル時刻"
    return "\(leadTimeText)・\(status)"
  }

  private var timeText: String {
    let frame = snapshot.frame(at: frameIndex)
    guard let validTime = frame.validTime else {
      return "予想時刻 --"
    }
    return format(validTime, pattern: "M/d HH:mm")
  }

  private var leadTimeText: String {
    guard let firstTime = snapshot.frames.first?.validTime,
          let validTime = snapshot.frame(at: frameIndex).validTime else {
      return "+--h"
    }
    let hours = Int(validTime.timeIntervalSince(firstTime).rounded() / 3600)
    return String(format: "+%dh", max(hours, 0))
  }

  private func jump(by amount: Int) {
    isPlaying = false
    frameIndex = clamped(frameIndex + amount)
  }

  private func clamped(_ value: Int) -> Int {
    min(max(value, 0), max(snapshot.frames.count - 1, 0))
  }

  private func dayText(for index: Int) -> String {
    guard let date = snapshot.frame(at: index).validTime else {
      return "--"
    }
    return format(date, pattern: "M/d(E)")
  }

  private func format(_ date: Date, pattern: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.dateFormat = pattern
    return formatter.string(from: date)
  }
}

private struct WindLeadTicks: View {
  var snapshot: WindFieldSnapshot
  var frameIndex: Int

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Rectangle()
          .fill(.white.opacity(0.12))
          .frame(height: 1)
          .position(x: geometry.size.width / 2, y: 7)

        ForEach(ticks, id: \.index) { tick in
          VStack(spacing: 2) {
            Rectangle()
              .fill(tick.index == frameIndex ? Color.orange : Color.white.opacity(tick.isMajor ? 0.72 : 0.42))
              .frame(width: tick.isMajor ? 1.2 : 0.8, height: tick.isMajor ? 8 : 5)
            if tick.isMajor {
              Text("+\(tick.hour)h")
                .font(.system(size: 8, weight: tick.index == frameIndex ? .bold : .medium))
                .monospacedDigit()
                .foregroundStyle(tick.index == frameIndex ? Color.orange : Color.white.opacity(0.68))
                .fixedSize()
            }
          }
          .position(x: markerX(for: tick.index, width: geometry.size.width), y: tick.isMajor ? 11 : 7)
        }
      }
    }
    .frame(height: 24)
    .accessibilityHidden(true)
  }

  private var ticks: [LeadTick] {
    guard let firstTime = snapshot.frames.first?.validTime else {
      return []
    }
    let maximumLeadHour = maxLeadHour(from: firstTime)
    let tickStep = maximumLeadHour > 120 ? 24 : 6
    let majorStep = maximumLeadHour > 240 ? 48 : 24
    return snapshot.frames.indices.compactMap { index in
      guard let validTime = snapshot.frames[index].validTime else {
        return nil
      }
      let hour = Int(validTime.timeIntervalSince(firstTime).rounded() / 3600)
      guard hour % tickStep == 0 else {
        return nil
      }
      return LeadTick(index: index, hour: max(hour, 0), isMajor: hour % majorStep == 0 || index == frameIndex)
    }
  }

  private func maxLeadHour(from firstTime: Date) -> Int {
    guard let lastTime = snapshot.frames.last?.validTime else {
      return 0
    }
    return Int(lastTime.timeIntervalSince(firstTime).rounded() / 3600)
  }

  private func markerX(for index: Int, width: CGFloat) -> CGFloat {
    guard snapshot.frames.count > 1 else {
      return width / 2
    }
    let progress = CGFloat(index) / CGFloat(snapshot.frames.count - 1)
    return min(max(progress * width, 4), width - 4)
  }

  private struct LeadTick {
    var index: Int
    var hour: Int
    var isMajor: Bool
  }
}

private struct WindTimePickerSheet: View {
  @Environment(\.dismiss) private var dismiss
  var snapshot: WindFieldSnapshot
  @Binding var frameIndex: Int
  @Binding var isPlaying: Bool

  var body: some View {
    NavigationStack {
      List(snapshot.frames.indices, id: \.self) { index in
        Button {
          isPlaying = false
          frameIndex = index
          dismiss()
        } label: {
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
              Text(dateText(for: index))
                .font(.body.weight(index == frameIndex ? .bold : .regular))
                .monospacedDigit()
              Text(detailText(for: index))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if index == frameIndex {
              Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.orange)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
      .navigationTitle("予想時刻を選択")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("閉じる") { dismiss() }
        }
      }
    }
  }

  private func dateText(for index: Int) -> String {
    guard let date = snapshot.frame(at: index).validTime else {
      return "時刻不明"
    }
    return date.formatted(
      .dateTime
        .locale(Locale(identifier: "ja_JP"))
        .month(.defaultDigits)
        .day(.defaultDigits)
        .weekday(.abbreviated)
        .hour(.twoDigits(amPM: .omitted))
        .minute(.twoDigits)
    )
  }

  private func detailText(for index: Int) -> String {
    let frame = snapshot.frame(at: index)
    let lead: String
    if let firstTime = snapshot.frames.first?.validTime,
       let validTime = frame.validTime {
      lead = "+\(max(Int(validTime.timeIntervalSince(firstTime).rounded() / 3600), 0))時間"
    } else {
      lead = "+--時間"
    }
    if let status = frame.provenance.statusText {
      return "\(lead)・\(status)"
    }
    return "\(lead)・モデル時刻"
  }
}

private struct WindTimelineScrubber: View {
  var snapshot: WindFieldSnapshot
  @Binding var frameIndex: Int
  @Binding var isPlaying: Bool

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(.white.opacity(0.18))
          .frame(height: 5)
          .position(x: geometry.size.width / 2, y: 16)

        Capsule()
          .fill(Color.orange.opacity(0.95))
          .frame(width: markerX(in: geometry.size.width), height: 5)
          .position(x: markerX(in: geometry.size.width) / 2, y: 16)

        Capsule()
          .fill(Color.orange.opacity(0.95))
          .frame(width: 3, height: 26)
          .position(x: markerX(in: geometry.size.width), y: 16)
          .shadow(color: .black.opacity(0.24), radius: 3, x: 0, y: 1)

        if isPlaying {
          Capsule()
            .fill(
              LinearGradient(
                colors: [
                  .clear,
                  Color.orange.opacity(0.22),
                  Color.white.opacity(0.40),
                  Color.orange.opacity(0.22),
                  .clear
                ],
                startPoint: .leading,
                endPoint: .trailing
              )
            )
            .frame(width: 74, height: 13)
            .position(x: markerX(in: geometry.size.width), y: 16)
            .blur(radius: 1.3)
            .transition(.opacity)
        }

        Circle()
          .fill(isPlaying ? Color.orange : .white)
          .frame(width: isPlaying ? 24 : 22, height: isPlaying ? 24 : 22)
          .shadow(color: .black.opacity(0.28), radius: 4, x: 0, y: 2)
          .overlay(
            Circle()
              .stroke(isPlaying ? Color.white.opacity(0.92) : Color.orange.opacity(0.90), lineWidth: 3)
          )
          .position(x: markerX(in: geometry.size.width), y: 16)
          .animation(.easeInOut(duration: 0.16), value: isPlaying)
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            isPlaying = false
            updateFrameIndex(x: value.location.x, width: geometry.size.width)
          }
      )
    }
    .frame(height: 32)
    .accessibilityLabel("予想時刻スライダー")
    .accessibilityValue("\(frameIndex + 1) / \(snapshot.frames.count)")
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment:
        isPlaying = false
        frameIndex = min(frameIndex + 1, max(snapshot.frames.count - 1, 0))
      case .decrement:
        isPlaying = false
        frameIndex = max(frameIndex - 1, 0)
      @unknown default:
        break
      }
    }
  }

  private func markerX(in width: CGFloat) -> CGFloat {
    guard snapshot.frames.count > 1 else {
      return width / 2
    }
    let progress = CGFloat(frameIndex) / CGFloat(snapshot.frames.count - 1)
    return min(max(progress * width, 12), width - 12)
  }

  private func updateFrameIndex(x: CGFloat, width: CGFloat) {
    guard snapshot.frames.count > 1 else {
      frameIndex = 0
      return
    }
    let progress = min(max(x / max(width, 1), 0), 1)
    frameIndex = min(max(Int((progress * CGFloat(snapshot.frames.count - 1)).rounded()), 0), snapshot.frames.count - 1)
  }
}

private struct WindDateRail: View {
  var snapshot: WindFieldSnapshot
  @Binding var frameIndex: Int
  @Binding var isPlaying: Bool

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        HStack(spacing: 1) {
          ForEach(daySegments.indices, id: \.self) { index in
            let segment = daySegments[index]
            Text(displayLabel(for: segment, at: index))
              .font(.system(size: segment.contains(frameIndex) ? 11 : 10, weight: segment.contains(frameIndex) ? .heavy : .semibold))
              .foregroundStyle(segment.contains(frameIndex) ? .black : .white.opacity(0.84))
              .lineLimit(1)
              .minimumScaleFactor(0.68)
              .frame(width: max(geometry.size.width * segment.widthFraction, 28), height: 27)
              .background(segment.contains(frameIndex) ? Color.orange : Color.white.opacity(index.isMultiple(of: 2) ? 0.15 : 0.10))
              .overlay(alignment: .trailing) {
                Rectangle()
                  .fill(.white.opacity(0.10))
                  .frame(width: 1)
              }
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
          RoundedRectangle(cornerRadius: 8)
            .stroke(.white.opacity(0.10), lineWidth: 0.8)
        )

        TrianglePointer()
          .fill(Color.orange)
          .frame(width: 16, height: 9)
          .position(x: markerX(in: geometry.size.width), y: -1)
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            isPlaying = false
            updateFrameIndex(x: value.location.x, width: geometry.size.width)
          }
      )
    }
    .frame(height: 28)
    .accessibilityLabel("日付レール")
    .accessibilityValue("\(frameIndex + 1) / \(snapshot.frames.count)")
  }

  private var daySegments: [DaySegment] {
    var segments: [DaySegment] = []
    var currentKey: String?
    var startIndex = 0
    for index in snapshot.frames.indices {
      guard let date = snapshot.frames[index].validTime else {
        continue
      }
      let key = format(date, pattern: "M/d(E)")
      if currentKey == nil {
        currentKey = key
        startIndex = index
      } else if currentKey != key {
        segments.append(DaySegment(label: currentKey ?? "--", range: startIndex...(index - 1), totalCount: snapshot.frames.count))
        currentKey = key
        startIndex = index
      }
    }
    if let currentKey {
      segments.append(DaySegment(label: currentKey, range: startIndex...max(snapshot.frames.count - 1, startIndex), totalCount: snapshot.frames.count))
    }
    return segments.isEmpty ? [DaySegment(label: "--", range: 0...0, totalCount: 1)] : segments
  }

  private func markerX(in width: CGFloat) -> CGFloat {
    guard snapshot.frames.count > 1 else {
      return width / 2
    }
    let progress = CGFloat(frameIndex) / CGFloat(snapshot.frames.count - 1)
    return min(max(progress * width, 8), width - 8)
  }

  private func updateFrameIndex(x: CGFloat, width: CGFloat) {
    guard snapshot.frames.count > 1 else {
      frameIndex = 0
      return
    }
    let progress = min(max(x / max(width, 1), 0), 1)
    frameIndex = min(max(Int((progress * CGFloat(snapshot.frames.count - 1)).rounded()), 0), snapshot.frames.count - 1)
  }

  private func displayLabel(for segment: DaySegment, at index: Int) -> String {
    guard daySegments.count > 8 else {
      return segment.label
    }
    if segment.contains(frameIndex) || index == 0 || index == daySegments.count - 1 {
      return segment.shortLabel
    }
    return index.isMultiple(of: 3) ? segment.dayOnlyLabel : ""
  }

  private func format(_ date: Date, pattern: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.dateFormat = pattern
    return formatter.string(from: date)
  }

  private struct DaySegment {
    var label: String
    var range: ClosedRange<Int>
    var totalCount: Int

    var shortLabel: String {
      dayOnlyLabel
    }

    var dayOnlyLabel: String {
      label.components(separatedBy: "(").first ?? label
    }

    var widthFraction: CGFloat {
      CGFloat(range.count) / CGFloat(max(totalCount, 1))
    }

    func contains(_ index: Int) -> Bool {
      range.contains(index)
    }
  }
}

private struct TrianglePointer: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    path.closeSubpath()
    return path
  }
}

private struct WindProbe: Equatable {
  var coordinate: CLLocationCoordinate2D
  var wind: WindVectorPoint
  var validTime: Date?

  static func == (lhs: WindProbe, rhs: WindProbe) -> Bool {
    lhs.coordinate.latitude == rhs.coordinate.latitude &&
      lhs.coordinate.longitude == rhs.coordinate.longitude &&
      lhs.wind == rhs.wind &&
      lhs.validTime == rhs.validTime
  }
}

private struct WindCityLabels: View {
  var frame: WindFieldFrame
  var size: CGSize
  var mapRect: MKMapRect
  var unit: WindSpeedUnit
  var layer: WindMapLayer

  var body: some View {
    let index = WindSpatialIndex(points: frame.points)
    ZStack {
      ForEach(placedLabels(index: index)) { label in
        WindCityLabel(city: label.city.name, wind: label.wind, unit: unit, layer: layer)
          .position(label.point)
      }
    }
    .accessibilityHidden(true)
  }

  private func placedLabels(index: WindSpatialIndex) -> [PlacedCityLabel] {
    var placed: [PlacedCityLabel] = []
    let style = labelDensityStyle
    for city in Self.cities.sorted(by: { $0.priority < $1.priority }) {
      guard city.priority <= style.maximumPriority,
            let point = WindMapDrawing.point(latitude: city.latitude, longitude: city.longitude, size: size, mapRect: mapRect, margin: 0.02),
            point.y > 158,
            point.y < size.height - 250,
            !placed.contains(where: { distanceSquared($0.point, point) < style.minimumDistanceSquared }) else {
        continue
      }
      let wind = WindFieldInterpolator.wind(
        latitude: city.latitude,
        longitude: city.longitude,
        index: index,
        fallback: frame.points
      )
      placed.append(PlacedCityLabel(city: city, point: point, wind: wind))
    }
    return placed
  }

  private var labelDensityStyle: LabelDensityStyle {
    let region = WindMapViewport.region(for: mapRect)
    switch region.span.latitudeDelta {
    case 0..<14:
      return LabelDensityStyle(maximumPriority: 13, minimumDistanceSquared: 1_500)
    case 14..<28:
      return LabelDensityStyle(maximumPriority: 10, minimumDistanceSquared: 2_050)
    case 28..<46:
      return LabelDensityStyle(maximumPriority: 7, minimumDistanceSquared: 2_750)
    default:
      return LabelDensityStyle(maximumPriority: 5, minimumDistanceSquared: 3_450)
    }
  }

  private func distanceSquared(_ lhs: CGPoint, _ rhs: CGPoint) -> CGFloat {
    let dx = lhs.x - rhs.x
    let dy = lhs.y - rhs.y
    return dx * dx + dy * dy
  }

  private static let cities: [WindCity] = [
    WindCity(name: "大阪", latitude: 34.69, longitude: 135.50, priority: 0),
    WindCity(name: "東京", latitude: 35.68, longitude: 139.76, priority: 1),
    WindCity(name: "那覇", latitude: 26.21, longitude: 127.68, priority: 2),
    WindCity(name: "札幌", latitude: 43.06, longitude: 141.35, priority: 3),
    WindCity(name: "福岡", latitude: 33.59, longitude: 130.40, priority: 4),
    WindCity(name: "父島", latitude: 27.09, longitude: 142.19, priority: 5),
    WindCity(name: "ソウル", latitude: 37.57, longitude: 126.98, priority: 6),
    WindCity(name: "上海", latitude: 31.23, longitude: 121.47, priority: 7),
    WindCity(name: "台北", latitude: 25.04, longitude: 121.56, priority: 8),
    WindCity(name: "仙台", latitude: 38.27, longitude: 140.87, priority: 9),
    WindCity(name: "鹿児島", latitude: 31.60, longitude: 130.56, priority: 10),
    WindCity(name: "青森", latitude: 40.82, longitude: 140.74, priority: 11),
    WindCity(name: "広島", latitude: 34.39, longitude: 132.46, priority: 12),
    WindCity(name: "マニラ", latitude: 14.60, longitude: 120.98, priority: 13)
  ]

  private struct WindCity: Identifiable {
    var id: String { name }
    var name: String
    var latitude: Double
    var longitude: Double
    var priority: Int
  }

  private struct PlacedCityLabel: Identifiable {
    var id: String { city.id }
    var city: WindCity
    var point: CGPoint
    var wind: WindVectorPoint
  }

  private struct LabelDensityStyle {
    var maximumPriority: Int
    var minimumDistanceSquared: CGFloat
  }
}

private struct WindCityLabel: View {
  var city: String
  var wind: WindVectorPoint
  var unit: WindSpeedUnit
  var layer: WindMapLayer

  var body: some View {
    HStack(alignment: .top, spacing: 3) {
      Circle()
        .fill(.white.opacity(0.86))
        .frame(width: 4, height: 4)
        .overlay(
          Circle()
            .stroke(.black.opacity(0.48), lineWidth: 0.8)
        )
        .padding(.top, 3)

      VStack(alignment: .leading, spacing: -1) {
        Text(city)
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(.white.opacity(0.95))
        Text(valueText)
          .font(.system(size: 8.5, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(valueColor)
      }
    }
    .shadow(color: .black.opacity(0.90), radius: 1.3, x: 0, y: 0.7)
    .shadow(color: .black.opacity(0.65), radius: 2.6, x: 0, y: 1.3)
    .padding(.horizontal, 2)
    .padding(.vertical, 1)
  }

  private var valueText: String {
    switch layer {
    case .wind:
      return unit.formatted(wind.speedMS)
    case .pressure:
      guard let pressure = wind.pressureHPa else {
        return "-- hPa"
      }
      return "\(Int(pressure.rounded())) hPa"
    case .rain:
      guard let precipitation = wind.precipitationMMH else {
        return "-- mm/h"
      }
      return String(format: "%.1f mm/h", precipitation)
    }
  }

  private var valueColor: Color {
    switch layer {
    case .wind:
      return .white.opacity(0.80)
    case .pressure:
      return .white.opacity(0.76)
    case .rain:
      return wind.precipitationMMH ?? 0 > 0.5 ? Color.cyan.opacity(0.88) : .white.opacity(0.70)
    }
  }
}

private struct WindForecastTimeGuide: View {
  var isActive: Bool

  var body: some View {
    GeometryReader { geometry in
      let centerX = geometry.size.width / 2
      let topY = min(max(geometry.size.height * 0.18, 112), 168)
      let bottomY = max(topY + 80, geometry.size.height - 245)
      ZStack {
        Rectangle()
          .fill(
            LinearGradient(
              colors: [
                .clear,
                .white.opacity(isActive ? 0.38 : 0.22),
                .white.opacity(isActive ? 0.52 : 0.30),
                .white.opacity(isActive ? 0.34 : 0.20),
                .clear
              ],
              startPoint: .top,
              endPoint: .bottom
            )
          )
          .frame(width: isActive ? 1.4 : 1.0, height: bottomY - topY)
          .position(x: centerX, y: (topY + bottomY) / 2)
          .shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 0)

        Circle()
          .fill(.white.opacity(isActive ? 0.96 : 0.82))
          .frame(width: isActive ? 7 : 6, height: isActive ? 7 : 6)
          .overlay(
            Circle()
              .stroke(.black.opacity(0.30), lineWidth: 0.8)
          )
          .position(x: centerX, y: bottomY)
      }
    }
    .accessibilityHidden(true)
  }
}

private struct WindCenterValuePill: View {
  var wind: WindVectorPoint
  var unit: WindSpeedUnit
  var layer: WindMapLayer
  var isActive: Bool

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: layer.symbolName)
        .font(.system(size: 10, weight: .heavy))
        .foregroundStyle(layer.accentColor)
      VStack(alignment: .leading, spacing: -1) {
        Text("中央")
          .font(.system(size: 7, weight: .heavy))
          .foregroundStyle(.white.opacity(0.68))
        Text(valueText)
          .font(.system(size: 10, weight: .heavy))
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.78)
      }
      if layer == .wind {
        Image(systemName: "arrow.up")
          .font(.system(size: 8, weight: .black))
          .foregroundStyle(.white.opacity(0.94))
          .frame(width: 14, height: 14)
          .background(layer.accentColor.opacity(isActive ? 0.36 : 0.26), in: Circle())
          .rotationEffect(.degrees(wind.flowToDegrees))
          .accessibilityHidden(true)
      }
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(.black.opacity(isActive ? 0.58 : 0.46), in: Capsule())
    .overlay(
      Capsule()
        .stroke(layer.accentColor.opacity(isActive ? 0.72 : 0.46), lineWidth: 0.9)
    )
    .shadow(color: .black.opacity(0.30), radius: 5, x: 0, y: 2)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityText)
  }

  private var valueText: String {
    switch layer {
    case .wind:
      return unit.formatted(wind.speedMS, precision: 0)
    case .pressure:
      guard let pressure = wind.pressureHPa else {
        return "-- hPa"
      }
      return "\(Int(pressure.rounded())) hPa"
    case .rain:
      guard let precipitation = wind.precipitationMMH else {
        return "-- mm/h"
      }
      return String(format: "%.1f mm/h", precipitation)
    }
  }

  private var accessibilityText: String {
    if layer == .wind {
      return "中央地点 \(layer.title) \(valueText) 流向 \(directionText)"
    }
    return "中央地点 \(layer.title) \(valueText)"
  }

  private var directionText: String {
    let labels = ["北", "北東", "東", "南東", "南", "南西", "西", "北西"]
    let normalized = (wind.flowToDegrees.truncatingRemainder(dividingBy: 360) + 360)
      .truncatingRemainder(dividingBy: 360)
    let index = Int(((normalized + 22.5) / 45).rounded(.down)) % labels.count
    return labels[index]
  }
}

private struct WindProbeConnector: View {
  var point: CGPoint
  var calloutPoint: CGPoint

  var body: some View {
    Canvas { context, _ in
      let calloutAnchor = CGPoint(x: calloutPoint.x, y: calloutPoint.y + 44)
      var path = Path()
      path.move(to: point)
      path.addLine(to: calloutAnchor)
      context.stroke(path, with: .color(.black.opacity(0.28)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
      context.stroke(path, with: .color(.white.opacity(0.82)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))

      let outer = CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)
      let inner = CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)
      context.fill(Path(ellipseIn: outer), with: .color(.black.opacity(0.24)))
      context.fill(Path(ellipseIn: inner), with: .color(.white))
    }
  }
}

private struct WindProbeCallout: View {
  var probe: WindProbe
  var unit: WindSpeedUnit
  var layer: WindMapLayer
  var onClose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 5) {
        Image(systemName: layer.symbolName)
          .font(.system(size: 10, weight: .heavy))
        Text("この地点")
          .font(.system(size: 10, weight: .heavy))
        Spacer(minLength: 0)
        Button(action: onClose) {
          Image(systemName: "xmark")
            .font(.system(size: 9, weight: .heavy))
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.82))
        .background(.white.opacity(0.12), in: Circle())
        .accessibilityLabel("地点情報を閉じる")
      }
      .foregroundStyle(.white.opacity(0.88))

      HStack(alignment: .lastTextBaseline, spacing: 7) {
        Text(primaryValueText)
          .font(.system(size: 19, weight: .heavy))
          .monospacedDigit()
          .foregroundStyle(.white)
        Text(secondaryValueText)
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(.white.opacity(0.68))
          .lineLimit(1)
      }

      Label(directionText, systemImage: "location.north.line")
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.white.opacity(0.76))
        .lineLimit(1)

      HStack(spacing: 5) {
        probeMetricChip(title: "風", value: unit.formatted(probe.wind.speedMS, precision: 1), systemName: "wind", isActive: layer == .wind)
        probeMetricChip(title: "気圧", value: pressureText, systemName: "barometer", isActive: layer == .pressure)
        probeMetricChip(title: "雨", value: precipitationText, systemName: "cloud.rain", isActive: layer == .rain)
      }

      HStack(spacing: 6) {
        Label(coordinateText, systemImage: "mappin.and.ellipse")
        Spacer(minLength: 2)
        if let validTimeText {
          Text(validTimeText)
            .monospacedDigit()
        }
      }
      .font(.system(size: 8.5, weight: .semibold))
      .foregroundStyle(.white.opacity(0.58))
      .lineLimit(1)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .frame(width: 190, alignment: .leading)
    .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .stroke(.white.opacity(0.18), lineWidth: 0.8)
    )
    .shadow(color: .black.opacity(0.32), radius: 10, x: 0, y: 5)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(accessibilitySummary)
  }

  private var primaryValueText: String {
    switch layer {
    case .wind:
      return unit.formatted(probe.wind.speedMS, precision: 1)
    case .pressure:
      guard let pressure = probe.wind.pressureHPa else {
        return "-- hPa"
      }
      return "\(Int(pressure.rounded())) hPa"
    case .rain:
      guard let precipitation = probe.wind.precipitationMMH else {
        return "-- mm/h"
      }
      return String(format: "%.1f mm/h", precipitation)
    }
  }

  private var secondaryValueText: String {
    switch layer {
    case .wind:
      return secondarySpeedText
    case .pressure:
      return unit.formatted(probe.wind.speedMS, precision: 1)
    case .rain:
      if let pressure = probe.wind.pressureHPa {
        return "\(Int(pressure.rounded())) hPa"
      }
      return unit.formatted(probe.wind.speedMS, precision: 1)
    }
  }

  private var pressureText: String {
    guard let pressure = probe.wind.pressureHPa else {
      return "--"
    }
    return "\(Int(pressure.rounded())) hPa"
  }

  private var precipitationText: String {
    guard let precipitation = probe.wind.precipitationMMH else {
      return "--"
    }
    return String(format: "%.1f mm/h", precipitation)
  }

  private var directionText: String {
    let degrees = normalized(probe.wind.flowToDegrees)
    return "\(compassText(for: degrees))へ流れる / \(Int(degrees.rounded()))°"
  }

  private var coordinateText: String {
    let latitude = abs(probe.coordinate.latitude)
    let longitude = abs(probe.coordinate.longitude)
    let latitudeSuffix = probe.coordinate.latitude >= 0 ? "N" : "S"
    let longitudeSuffix = probe.coordinate.longitude >= 0 ? "E" : "W"
    return String(format: "%.1f%@ %.1f%@", latitude, latitudeSuffix, longitude, longitudeSuffix)
  }

  private var validTimeText: String? {
    guard let validTime = probe.validTime else {
      return nil
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.dateFormat = "M/d HH:mm"
    return formatter.string(from: validTime)
  }

  private var secondarySpeedText: String {
    switch unit {
    case .metersPerSecond:
      WindSpeedUnit.knots.formatted(probe.wind.speedMS)
    case .knots:
      WindSpeedUnit.metersPerSecond.formatted(probe.wind.speedMS, precision: 1)
    }
  }

  private var accessibilitySummary: String {
    "この地点、\(primaryValueText)、\(secondaryValueText)、\(directionText)、\(coordinateText)"
  }

  private func probeMetricChip(title: String, value: String, systemName: String, isActive: Bool) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Label(title, systemImage: systemName)
        .font(.system(size: 7.5, weight: .heavy))
        .lineLimit(1)
      Text(value)
        .font(.system(size: 9, weight: .heavy))
        .monospacedDigit()
        .lineLimit(1)
    }
    .foregroundStyle(isActive ? .black : .white.opacity(0.82))
    .padding(.horizontal, 6)
    .padding(.vertical, 5)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(isActive ? Color.orange : .white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
    .overlay(
      RoundedRectangle(cornerRadius: 7)
        .stroke(isActive ? .white.opacity(0.55) : .white.opacity(0.12), lineWidth: 0.7)
    )
  }

  private func normalized(_ degrees: Double) -> Double {
    let value = degrees.truncatingRemainder(dividingBy: 360)
    return value < 0 ? value + 360 : value
  }

  private func compassText(for degrees: Double) -> String {
    let labels = ["北", "北東", "東", "南東", "南", "南西", "西", "北西"]
    let index = Int(((degrees + 22.5) / 45).rounded(.down)) % labels.count
    return labels[index]
  }
}

private enum WindFlowZoomClass {
  case wide
  case medium
  case close
}

private struct WindFlowTuning {
  var zoomClass: WindFlowZoomClass
  var densityDivisor: CGFloat
  var minParticles: Int
  var maxParticles: Int
  var segmentScale: Double
  var stepScale: Double
  var lineScale: CGFloat
  var alphaScale: Double
  var accentScale: Double
  var phaseSpeed: Double
}

private enum WindCanvasRenderMode {
  case all
  case staticLayers
  case particles
}

private struct WindParticleCanvas: View {
  var renderGrid: WindRenderGrid
  var modelMaxSpeed: Double
  var modelMaxPrecipitation: Double
  var selectedLayer: WindMapLayer
  var date: Date
  var mapRect: MKMapRect
  var renderMode: WindCanvasRenderMode = .all
  var isInteractionReduced = false
  var renderProfile: WindRenderProfile

  var body: some View {
    Canvas(rendersAsynchronously: true) { context, size in
      if renderMode != .particles {
        drawBaseLayer(context: &context, grid: renderGrid)
        WindMapDrawing.drawGrid(context: &context, size: size, mapRect: mapRect)
        if selectedLayer == .pressure {
          drawPressureContours(context: &context, grid: renderGrid)
        }
        drawPressureCenters(context: &context, grid: renderGrid)
        WindMapDrawing.drawCoastlines(context: &context, size: size, mapRect: mapRect)
      }
      if renderMode != .staticLayers {
        drawWindParticles(context: &context, size: size, grid: renderGrid)
      }
    }
    .ignoresSafeArea(edges: .top)
    .accessibilityHidden(true)
  }

  private func drawWindParticles(context: inout GraphicsContext, size: CGSize, grid: WindRenderGrid) {
    let seconds = date.timeIntervalSinceReferenceDate
    guard !grid.isEmpty else {
      return
    }

    let tuning = flowTuning()
    let particleCount = max(20, Int(Double(particleCount(for: size, tuning: tuning)) * renderProfile.particleScale))
    let isConstrained = renderProfile.reducesAccents
    // Prefer shorter, faster-updating streaks. This lowers integration work on
    // older devices while reading as continuous flow instead of long static lines.
    let trajectoryBase = isConstrained ? 8 : (isInteractionReduced ? 9 : 16)
    let baseTrajectoryCount = max(8, Int(Double(trajectoryBase) * tuning.segmentScale))
    let baseLineWidth: CGFloat = (isConstrained ? 0.70 : (isInteractionReduced ? 0.72 : 0.74))
      * tuning.lineScale * renderProfile.lineScale

    for particleIndex in 0..<particleCount {
      let seed = Double(particleIndex)
      let speedProbePoint = particleStartPoint(
        index: particleIndex,
        count: particleCount,
        size: size,
        phase: 0,
        seedOffset: 0
      )
      let speedProbeWind = grid.smoothWind(at: speedProbePoint)
      let speedProbeRatio = min(1.0, speedProbeWind.speedMS / max(modelMaxSpeed, 1))
      let rawMotionPhase = seconds * tuning.phaseSpeed * (isConstrained ? 1.12 : 1.0)
        * (0.78 + speedProbeRatio * 1.12) + seed * 0.071
      let generation = Int(floor(rawMotionPhase))
      let motionPhase = fractional(rawMotionPhase)
      var current = particleStartPoint(
        index: particleIndex,
        count: particleCount,
        size: size,
        phase: 0,
        seedOffset: generation &* 104_729
      )
      let startingWind = grid.smoothWind(at: current)
      let startingSpeedRatio = min(1.0, startingWind.speedMS / max(modelMaxSpeed, 1))
      let segmentCount = baseTrajectoryCount
        + (isInteractionReduced || isConstrained ? 0 : Int((startingSpeedRatio * 4.0 * tuning.segmentScale).rounded()))
      let lineWidth = baseLineWidth + CGFloat(startingSpeedRatio) * (isInteractionReduced ? 0.14 : 0.20)
      var points = [current]
      var speeds: [Double] = []
      points.reserveCapacity(segmentCount + 1)
      speeds.reserveCapacity(segmentCount)

      for _ in 0..<segmentCount {
        let wind = grid.smoothWind(at: current)
        speeds.append(wind.speedMS)
        let normalizedSpeed = min(1.0, wind.speedMS / max(modelMaxSpeed, 1))
        let deviceStepScale = isConstrained ? 0.66 : 1.0
        let minimumStep = isConstrained ? 5.0 : 3.6
        let step = min(33, max(minimumStep, wind.speedMS * (0.78 + normalizedSpeed * 0.82) * tuning.stepScale * deviceStepScale))
        let next = advectedPoint(
          from: current,
          wind: wind,
          step: step,
          grid: grid,
          usesSimplifiedIntegration: isConstrained || isInteractionReduced
        )
        points.append(next)
        current = next

        if current.x < -30 || current.x > size.width + 30 || current.y < -30 || current.y > size.height + 30 {
          break
        }
      }

      let headIndex = max(1, min(points.count - 1, Int(motionPhase * Double(points.count - 1))))
      let visibleSegments = isConstrained
        ? 6
        : max(4, Int(Double(isInteractionReduced ? 5 : 7) * tuning.segmentScale))
      let tailIndex = max(0, headIndex - visibleSegments)
      let visiblePoints = Array(points[tailIndex...headIndex])
      let visibleSpeeds = Array(speeds[tailIndex..<headIndex])
      let lifeAlpha = smoothstep(0.0, 0.12, motionPhase)
        * (1.0 - smoothstep(0.84, 1.0, motionPhase))

      drawParticleTrail(
        context: &context,
        points: visiblePoints,
        speeds: visibleSpeeds,
        baseWidth: lineWidth,
        alphaMultiplier: (0.72 + startingSpeedRatio * 0.52) * tuning.alphaScale
          * (isConstrained ? 0.96 : 1.0) * lifeAlpha,
        pulsePhase: seconds * 0.95 + seed * 0.37
      )
    }
  }

  private func drawStrongWindAccents(context: inout GraphicsContext, size: CGSize, grid: WindRenderGrid, seconds: TimeInterval, tuning: WindFlowTuning) {
    let rawAccentCount = Int((size.width * size.height) / 2_800 * tuning.accentScale)
    let accentCount = min(40, max(15, rawAccentCount))
    let speedThreshold = max(modelMaxSpeed * 0.42, 8.0)

    for accentIndex in 0..<accentCount {
      let seed = Double(accentIndex) + 11_317
      let phase = fractional(seconds * 0.082 + seed * 0.053)
      var current = particleStartPoint(
        index: accentIndex,
        count: accentCount,
        size: size,
        phase: phase,
        seedOffset: 11_317
      )
      let startingWind = grid.smoothWind(at: current)
      guard startingWind.speedMS >= speedThreshold else {
        continue
      }

      var points = [current]
      var speeds: [Double] = []
      points.reserveCapacity(13)
      speeds.reserveCapacity(12)
      for _ in 0..<12 {
        let wind = grid.smoothWind(at: current)
        speeds.append(wind.speedMS)
        let normalizedSpeed = min(1.0, wind.speedMS / max(modelMaxSpeed, 1))
        let step = min(30, max(6.8, wind.speedMS * (0.95 + normalizedSpeed * 0.58) * tuning.stepScale))
        let next = advectedPoint(from: current, wind: wind, step: step, grid: grid)
        points.append(next)
        current = next

        if current.x < -35 || current.x > size.width + 35 || current.y < -35 || current.y > size.height + 35 {
          break
        }
      }

      drawParticleTrail(
        context: &context,
        points: points,
        speeds: speeds,
        baseWidth: 1.18 * tuning.lineScale,
        alphaMultiplier: 1.10 * tuning.alphaScale,
        pulsePhase: seconds * 1.15 + seed * 0.43
      )
    }
  }

  private func drawCurvatureAccents(context: inout GraphicsContext, size: CGSize, grid: WindRenderGrid, seconds: TimeInterval, tuning: WindFlowTuning) {
    let rowStep = max(3, Int(Double(grid.rows) / (34 * tuning.accentScale)))
    let columnStep = max(3, Int(Double(grid.columns) / (22 * tuning.accentScale)))
    let phase = fractional(seconds * 0.075)

    for row in stride(from: 2, to: max(grid.rows - 2, 2), by: rowStep) {
      for column in stride(from: 2, to: max(grid.columns - 2, 2), by: columnStep) {
        let curvature = grid.curvatureScore(row: row, column: column)
        let wind = grid.wind(row: row, column: column)
        guard curvature > 0.24,
              wind.speedMS >= max(4.0, modelMaxSpeed * 0.16) else {
          continue
        }

        let jitterSeed = Double(row * 167 + column * 331)
        let jitterX = (fractional(sin(jitterSeed * 12.9898) * 43758.5453) - 0.5) * grid.cellWidth * 1.4
        let jitterY = (fractional(sin(jitterSeed * 78.233) * 24634.6345) - 0.5) * grid.cellHeight * 1.4
        var current = CGPoint(
          x: (CGFloat(column) + 0.5 + CGFloat(phase * 0.72)) * grid.cellWidth + jitterX,
          y: (CGFloat(row) + 0.5 + CGFloat(phase * 0.34)) * grid.cellHeight + jitterY
        )
        var points = [current]
        var speeds: [Double] = []
        points.reserveCapacity(9)
        speeds.reserveCapacity(8)

        for _ in 0..<8 {
          let localWind = grid.smoothWind(at: current)
          speeds.append(localWind.speedMS)
          let speedRatio = min(1.0, localWind.speedMS / max(modelMaxSpeed, 1))
          let step = min(24, max(5.4, localWind.speedMS * (0.76 + speedRatio * 0.42) * tuning.stepScale))
          let next = advectedPoint(from: current, wind: localWind, step: step, grid: grid)
          points.append(next)
          current = next

          if current.x < -24 || current.x > size.width + 24 || current.y < -24 || current.y > size.height + 24 {
            break
          }
        }

        drawParticleTrail(
          context: &context,
          points: points,
          speeds: speeds,
          baseWidth: (1.06 + CGFloat(min(curvature, 1.0)) * 0.46) * tuning.lineScale,
          alphaMultiplier: (0.78 + min(curvature, 1.0) * 0.42) * tuning.alphaScale,
          pulsePhase: seconds * 1.02 + jitterSeed * 0.011
        )
      }
    }
  }

  private func drawVortexFocusAccents(context: inout GraphicsContext, size: CGSize, grid: WindRenderGrid, seconds: TimeInterval, tuning: WindFlowTuning) {
    let centers = grid.vortexFocusCenters()
      .filter { center in
        center.point.y > 126 && center.point.y < size.height - 180 &&
          center.point.x > -40 && center.point.x < size.width + 40
      }
      .prefix(3)

    for (centerIndex, center) in centers.enumerated() {
      let centerWind = grid.wind(at: center.point)
      let centerSpeedRatio = min(1.0, centerWind.speedMS / max(modelMaxSpeed, 1))
      let ringCount = tuning.zoomClass == .close ? 3 : 2
      let spokeCount = tuning.zoomClass == .wide ? 8 : 7
      let swirlPhase = seconds * (0.24 + Double(centerIndex) * 0.035)

      for ring in 0..<ringCount {
        let ringRadius = CGFloat(10 + ring * 15) + CGFloat(centerSpeedRatio) * 9
        for spoke in 0..<spokeCount {
          let seed = Double(centerIndex * 4_091 + ring * 521 + spoke * 37)
          let angle = (Double(spoke) / Double(spokeCount)) * .pi * 2 + swirlPhase + seed * 0.007
          let radiusJitter = CGFloat(0.78 + fractional(sin(seed * 41.23) * 9123.31) * 0.44)
          var current = CGPoint(
            x: center.point.x + cos(angle) * ringRadius * radiusJitter,
            y: center.point.y + sin(angle) * ringRadius * radiusJitter
          )
          var points = [current]
          var speeds: [Double] = []
          points.reserveCapacity(13)
          speeds.reserveCapacity(12)

          for _ in 0..<12 {
            let wind = grid.smoothWind(at: current)
            speeds.append(wind.speedMS)
            let speedRatio = min(1.0, wind.speedMS / max(modelMaxSpeed, 1))
            let step = min(23, max(3.8, wind.speedMS * (0.62 + speedRatio * 0.62) * tuning.stepScale))
            let next = advectedPoint(from: current, wind: wind, step: step, grid: grid)
            points.append(next)
            current = next

            if current.x < -35 || current.x > size.width + 35 || current.y < -35 || current.y > size.height + 35 {
              break
            }
          }

          drawParticleTrail(
            context: &context,
            points: points,
            speeds: speeds,
            baseWidth: (0.84 + CGFloat(center.strength) * 0.34 + CGFloat(ring) * 0.045) * tuning.lineScale,
            alphaMultiplier: (0.52 + center.strength * 0.54) * tuning.alphaScale,
            pulsePhase: seconds * 1.18 + seed * 0.09
          )
        }
      }
    }
  }

  private func drawParticleTrail(context: inout GraphicsContext, points: [CGPoint], speeds: [Double], baseWidth: CGFloat, alphaMultiplier: Double, pulsePhase: Double) {
    guard points.count > 1 else {
      return
    }

    let maxSpeed = max(modelMaxSpeed, 1)
    let averageSpeed = speeds.reduce(0, +) / Double(max(speeds.count, 1))
    let speedRatio = min(1.0, max(0.0, averageSpeed / maxSpeed))
    let shimmer = 0.86 + 0.14 * sin(pulsePhase)
    let alpha = min(0.96, (0.38 + speedRatio * 0.62) * alphaMultiplier * shimmer)
    let width = baseWidth + CGFloat(pow(speedRatio, 0.75)) * 0.32
    let path = smoothedPath(points: points)
    context.stroke(
      path,
      with: .color(.white.opacity(alpha * 0.50)),
      style: StrokeStyle(lineWidth: width * 0.78, lineCap: .round, lineJoin: .round)
    )

    let brightStart = max(points.count / 2, 1)
    let brightPath = smoothedPath(points: Array(points[(brightStart - 1)...]))
    context.stroke(
      brightPath,
      with: .color(.white.opacity(alpha)),
      style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    )

  }

  private func smoothedPath(points: [CGPoint]) -> Path {
    var path = Path()
    guard let first = points.first else { return path }
    path.move(to: first)
    guard points.count > 2 else {
      if let last = points.last { path.addLine(to: last) }
      return path
    }
    for index in 1..<(points.count - 1) {
      let control = points[index]
      let next = points[index + 1]
      let midpoint = CGPoint(x: (control.x + next.x) * 0.5, y: (control.y + next.y) * 0.5)
      path.addQuadCurve(to: midpoint, control: control)
    }
    if let last = points.last { path.addLine(to: last) }
    return path
  }

  private func particleCount(for size: CGSize, tuning: WindFlowTuning) -> Int {
    let area = max(size.width * size.height, 1)
    let density = area / tuning.densityDivisor
    let base = min(tuning.maxParticles, max(tuning.minParticles, Int(density)))
    let minimum: Int
    switch DevicePerformanceProfile.current.tier {
    case .constrained:
      minimum = 190
    case .balanced:
      minimum = 210
    case .high:
      minimum = 240
    }
    let scaled = Int(Double(base) * DevicePerformanceProfile.current.windParticleScale)
    return min(tuning.maxParticles, max(minimum, scaled))
  }

  private func flowTuning() -> WindFlowTuning {
    if isInteractionReduced {
      return WindFlowTuning(
        zoomClass: .medium,
        densityDivisor: 900,
        minParticles: 95,
        maxParticles: 180,
        segmentScale: 0.78,
        stepScale: 1.0,
        lineScale: 1.0,
        alphaScale: 1.0,
        accentScale: 0.8,
        phaseSpeed: 0.145
      )
    }

    let span = visibleLatitudeSpan()
    switch span {
    case 46...:
      return WindFlowTuning(zoomClass: .wide, densityDivisor: 1_150, minParticles: 150, maxParticles: 300, segmentScale: 0.90, stepScale: 1.14, lineScale: 1.04, alphaScale: 1.16, accentScale: 0.32, phaseSpeed: 0.165)
    case 28..<46:
      return WindFlowTuning(zoomClass: .wide, densityDivisor: 1_180, minParticles: 145, maxParticles: 285, segmentScale: 0.96, stepScale: 1.08, lineScale: 1.08, alphaScale: 1.18, accentScale: 0.30, phaseSpeed: 0.158)
    case 12..<28:
      return WindFlowTuning(zoomClass: .medium, densityDivisor: 1_220, minParticles: 140, maxParticles: 270, segmentScale: 1.04, stepScale: 0.98, lineScale: 1.14, alphaScale: 1.20, accentScale: 0.28, phaseSpeed: 0.150)
    default:
      return WindFlowTuning(zoomClass: .close, densityDivisor: 1_260, minParticles: 135, maxParticles: 250, segmentScale: 1.12, stepScale: 0.86, lineScale: 1.20, alphaScale: 1.24, accentScale: 0.26, phaseSpeed: 0.142)
    }
  }

  private func visibleLatitudeSpan() -> Double {
    let topLeft = MKMapPoint(x: mapRect.minX, y: mapRect.minY).coordinate
    let bottomRight = MKMapPoint(x: mapRect.maxX, y: mapRect.maxY).coordinate
    return abs(topLeft.latitude - bottomRight.latitude)
  }

  private func particleStartPoint(index: Int, count: Int, size: CGSize, phase: Double, seedOffset: Int) -> CGPoint {
    let aspect = max(size.width / max(size.height, 1), 0.45)
    let columns = max(6, Int(sqrt(Double(max(count, 1)) * Double(aspect)).rounded(.up)))
    let rows = max(1, Int(ceil(Double(max(count, 1)) / Double(columns))))
    let column = index % columns
    let row = (index / columns) % rows
    let cellWidth = mapRect.width / Double(columns)
    let cellHeight = mapRect.height / Double(rows)
    let originX = floor(mapRect.minX / cellWidth) * cellWidth
    let originY = floor(mapRect.minY / cellHeight) * cellHeight
    let seed = Double(index + seedOffset)
    let jitterX = 0.12 + fractional(sin(seed * 12.9898) * 43758.5453) * 0.76
    let jitterY = 0.12 + fractional(sin(seed * 78.233) * 24634.6345) * 0.76
    let mapX = originX + Double(column) * cellWidth + (jitterX + phase * 0.78) * cellWidth
    let mapY = originY + Double(row) * cellHeight + (jitterY + phase * 0.42) * cellHeight
    return CGPoint(
      x: CGFloat((mapX - mapRect.minX) / mapRect.width) * size.width,
      y: CGFloat((mapY - mapRect.minY) / mapRect.height) * size.height
    )
  }

  private func drawBaseLayer(context: inout GraphicsContext, grid: WindRenderGrid) {
    context.drawLayer { layer in
      layer.addFilter(.blur(radius: selectedLayer == .rain ? 4.2 : 3.2))
      for row in 0..<grid.rows {
        for column in 0..<grid.columns {
          let wind = grid.wind(row: row, column: column)
          let rect = CGRect(
            x: CGFloat(column) * grid.cellWidth - 1.5,
            y: CGFloat(row) * grid.cellHeight - 1.5,
            width: grid.cellWidth + 3,
            height: grid.cellHeight + 3
          )
          layer.fill(Path(rect), with: .color(baseColor(for: wind).opacity(baseOpacity(for: wind))))
        }
      }
    }
  }

  private func baseColor(for wind: WindVectorPoint) -> Color {
    switch selectedLayer {
    case .wind:
      return windyColor(for: wind.speedMS)
    case .pressure:
      return pressureColor(for: wind.pressureHPa)
    case .rain:
      return rainColor(for: wind.precipitationMMH ?? 0)
    }
  }

  private func baseOpacity(for wind: WindVectorPoint) -> Double {
    switch selectedLayer {
    case .wind:
      return speedFillOpacity(for: wind.speedMS)
    case .pressure:
      return wind.pressureHPa == nil ? 0.10 : 0.38
    case .rain:
      let rain = wind.precipitationMMH ?? 0
      let normalized = min(1.0, rain / max(modelMaxPrecipitation, 2.0))
      return rain <= 0.05 ? 0.04 : 0.18 + normalized * 0.38
    }
  }

  private func drawPressureContours(context: inout GraphicsContext, grid: WindRenderGrid) {
    guard let range = grid.pressureRange, range.max - range.min >= 2 else {
      return
    }
    let firstLevel = ceil(range.min / 4) * 4
    let lastLevel = floor(range.max / 4) * 4
    guard firstLevel <= lastLevel else {
      return
    }

    for level in stride(from: firstLevel, through: lastLevel, by: 4.0) {
      var contourPath = Path()
      var labelPoint: CGPoint?
      for row in 0..<(grid.rows - 1) {
        for column in 0..<(grid.columns - 1) {
          for segment in grid.contourSegments(row: row, column: column, level: level) {
            contourPath.move(to: segment.start)
            contourPath.addLine(to: segment.end)
            if labelPoint == nil,
               row.isMultiple(of: 10),
               column.isMultiple(of: 6) {
              labelPoint = segment.start
            }
          }
        }
      }
      let isMajor = Int(level).isMultiple(of: 8)
      context.stroke(
        contourPath,
        with: .color(.black.opacity(isMajor ? 0.22 : 0.15)),
        style: StrokeStyle(lineWidth: isMajor ? 1.35 : 1.05, lineCap: .round, lineJoin: .round, dash: [5, 5])
      )
      context.stroke(
        contourPath,
        with: .color(.white.opacity(isMajor ? 0.58 : 0.40)),
        style: StrokeStyle(lineWidth: isMajor ? 0.82 : 0.58, lineCap: .round, lineJoin: .round, dash: [5, 5])
      )

      if !isInteractionReduced,
         let labelPoint {
        let labelRect = CGRect(x: labelPoint.x - 15, y: labelPoint.y - 8, width: 30, height: 16)
        context.fill(
          Path(roundedRect: labelRect, cornerRadius: 5),
          with: .color(.black.opacity(0.28))
        )
        let label = Text("\(Int(level))")
          .font(.system(size: 8, weight: .semibold))
          .foregroundStyle(.white.opacity(0.88))
        context.draw(label, at: labelPoint)
      }
    }
  }

  private func drawPressureCenters(context: inout GraphicsContext, grid: WindRenderGrid) {
    guard !isInteractionReduced,
          let range = grid.pressureRange,
          range.max - range.min >= 4 else {
      return
    }

    var candidates: [PressureCenter] = []
    candidates.append(contentsOf: grid.pressureExtremeCenters())

    let rowStep = max(2, grid.rows / 20)
    let columnStep = max(2, grid.columns / 14)
    for row in stride(from: 1, to: max(grid.rows - 1, 1), by: rowStep) {
      for column in stride(from: 1, to: max(grid.columns - 1, 1), by: columnStep) {
        guard let center = grid.pressureCenterCandidate(row: row, column: column) else {
          continue
        }
        candidates.append(center)
      }
    }

    let visibleCandidates = candidates.filter { center in
      center.point.y > 178 && center.point.y < grid.size.height - 210
    }
    let lows = visibleCandidates
      .filter { $0.kind == .low }
      .sorted { $0.pressure < $1.pressure }
      .prefix(2)
    let highs = visibleCandidates
      .filter { $0.kind == .high }
      .sorted { $0.pressure > $1.pressure }
      .prefix(2)

    var drawnCenters: [PressureCenter] = []
    for center in Array(lows) + Array(highs) {
      guard !drawnCenters.contains(where: { distanceSquared($0.point, center.point) < 3_600 }) else {
        continue
      }
      drawPressureCenter(context: &context, center: center)
      drawnCenters.append(center)
    }
  }

  private func drawPressureCenter(context: inout GraphicsContext, center: PressureCenter) {
    let color: Color = center.kind == .low ? .red : .blue
    let outer = CGRect(x: center.point.x - 15, y: center.point.y - 15, width: 30, height: 30)
    let inner = CGRect(x: center.point.x - 12, y: center.point.y - 12, width: 24, height: 24)
    context.fill(Path(ellipseIn: outer), with: .color(.black.opacity(0.24)))
    context.fill(Path(ellipseIn: inner), with: .color(color.opacity(0.72)))
    context.stroke(Path(ellipseIn: inner), with: .color(.white.opacity(0.86)), lineWidth: 1.1)

    let symbol = Text(center.kind == .low ? "L" : "H")
      .font(.system(size: 14, weight: .heavy))
      .foregroundStyle(.white)
    context.draw(symbol, at: CGPoint(x: center.point.x, y: center.point.y - 1))

    let pressureText = Text("\(Int(center.pressure.rounded()))")
      .font(.system(size: 8, weight: .bold))
      .foregroundStyle(.white.opacity(0.92))
    context.draw(pressureText, at: CGPoint(x: center.point.x, y: center.point.y + 21))
  }

  private func particleVector(for wind: WindVectorPoint) -> (dx: Double, dy: Double) {
    let radians = wind.flowToDegrees * .pi / 180
    return (dx: sin(radians), dy: -cos(radians))
  }

  private func advectedPoint(
    from point: CGPoint,
    wind: WindVectorPoint,
    step: Double,
    grid: WindRenderGrid,
    usesSimplifiedIntegration: Bool = false
  ) -> CGPoint {
    let k1 = particleVector(for: wind)
    let probe = CGPoint(x: point.x + k1.dx * step * 0.5, y: point.y + k1.dy * step * 0.5)
    let probeWind = grid.smoothWind(at: probe)
    let probeVector = particleVector(for: probeWind)
    let turnCosine = min(max(k1.dx * probeVector.dx + k1.dy * probeVector.dy, -1), 1)
    let turn = acos(turnCosine) * 180 / .pi
    let adaptiveStep = step * max(0.30, 1.0 - min(turn, 120) / 120 * 0.70)

    if usesSimplifiedIntegration {
      return CGPoint(
        x: point.x + probeVector.dx * adaptiveStep,
        y: point.y + probeVector.dy * adaptiveStep
      )
    }

    let p2 = CGPoint(x: point.x + k1.dx * adaptiveStep * 0.5, y: point.y + k1.dy * adaptiveStep * 0.5)
    let k2 = particleVector(for: grid.smoothWind(at: p2))
    let p3 = CGPoint(x: point.x + k2.dx * adaptiveStep * 0.5, y: point.y + k2.dy * adaptiveStep * 0.5)
    let k3 = particleVector(for: grid.smoothWind(at: p3))
    let p4 = CGPoint(x: point.x + k3.dx * adaptiveStep, y: point.y + k3.dy * adaptiveStep)
    let k4 = particleVector(for: grid.smoothWind(at: p4))
    var dx = (k1.dx + 2 * k2.dx + 2 * k3.dx + k4.dx) / 6
    var dy = (k1.dy + 2 * k2.dy + 2 * k3.dy + k4.dy) / 6
    let length = hypot(dx, dy)
    guard length > 0.08 else {
      return CGPoint(x: point.x + k1.dx * adaptiveStep * 0.30, y: point.y + k1.dy * adaptiveStep * 0.30)
    }
    dx /= length
    dy /= length
    return CGPoint(
      x: point.x + dx * adaptiveStep,
      y: point.y + dy * adaptiveStep
    )
  }

  private func windyColor(for speedMS: Double) -> Color {
    WindLayerPalette.wind(speedMS: speedMS)
  }

  private func pressureColor(for pressureHPa: Double?) -> Color {
    WindLayerPalette.pressure(hPa: pressureHPa)
  }

  private func rainColor(for precipitationMMH: Double) -> Color {
    WindLayerPalette.rain(mmPerHour: precipitationMMH)
  }

	  private func speedFillOpacity(for speedMS: Double) -> Double {
	    let speedKt = speedMS * 1.94384
	    switch speedKt {
	    case ..<5:
	      return 0.13
	    case ..<10:
	      return 0.21
	    case ..<20:
	      return 0.34
	    case ..<30:
	      return 0.47
	    case ..<40:
	      return 0.59
	    default:
	      return 0.70
	    }
	  }

  private func fractional(_ value: Double) -> Double {
    value - floor(value)
  }

  private func smoothstep(_ edge0: Double, _ edge1: Double, _ value: Double) -> Double {
    guard edge1 > edge0 else { return value < edge0 ? 0 : 1 }
    let ratio = min(max((value - edge0) / (edge1 - edge0), 0), 1)
    return ratio * ratio * (3 - 2 * ratio)
  }

  private func distanceSquared(_ lhs: CGPoint, _ rhs: CGPoint) -> CGFloat {
    let dx = lhs.x - rhs.x
    let dy = lhs.y - rhs.y
    return dx * dx + dy * dy
  }
}

private struct WindRenderGrid {
  let columns: Int
  let rows: Int
  let size: CGSize
  private let values: [WindVectorPoint]

  var isEmpty: Bool {
    values.isEmpty
  }

  var cellWidth: CGFloat {
    size.width / CGFloat(max(columns, 1))
  }

  var cellHeight: CGFloat {
    size.height / CGFloat(max(rows, 1))
  }

  var pressureRange: (min: Double, max: Double)? {
    let pressures = values.compactMap(\.pressureHPa)
    guard let minPressure = pressures.min(),
          let maxPressure = pressures.max() else {
      return nil
    }
    return (minPressure, maxPressure)
  }

  init(
    size: CGSize,
    mapRect: MKMapRect,
    index: WindSpatialIndex,
    fallback: [WindVectorPoint],
    usesReducedDetail: Bool = false
  ) {
    self.size = size
    let horizontalSpacing: CGFloat = usesReducedDetail ? 11.5 : 7.0
    let verticalSpacing: CGFloat = usesReducedDetail ? 13.5 : 8.5
    columns = max(usesReducedDetail ? 34 : 54, Int(size.width / horizontalSpacing))
    rows = max(usesReducedDetail ? 56 : 86, Int(size.height / verticalSpacing))

    guard !fallback.isEmpty else {
      values = []
      return
    }

    var builtValues: [WindVectorPoint] = []
    builtValues.reserveCapacity(columns * rows)
    for row in 0..<rows {
      for column in 0..<columns {
        let center = CGPoint(
          x: (CGFloat(column) + 0.5) * (size.width / CGFloat(columns)),
          y: (CGFloat(row) + 0.5) * (size.height / CGFloat(rows))
        )
        let coordinate = WindMapDrawing.coordinate(at: center, size: size, mapRect: mapRect)
        builtValues.append(
          WindFieldInterpolator.wind(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            index: index,
            fallback: fallback
          )
        )
      }
    }
    values = builtValues
  }

  func wind(row: Int, column: Int) -> WindVectorPoint {
    values[clamped(row: row, column: column)]
  }

  func wind(at point: CGPoint) -> WindVectorPoint {
    let column = Int((point.x / max(size.width, 1)) * CGFloat(columns))
    let row = Int((point.y / max(size.height, 1)) * CGFloat(rows))
    return values[clamped(row: row, column: column)]
  }

  func smoothWind(at point: CGPoint) -> WindVectorPoint {
    guard !values.isEmpty else {
      return WindVectorPoint(latitude: 0, longitude: 0, speedMS: 0, directionDegrees: 0)
    }

    let gridX = Double(point.x / max(size.width, 1)) * Double(columns) - 0.5
    let gridY = Double(point.y / max(size.height, 1)) * Double(rows) - 0.5
    let left = Int(floor(gridX))
    let top = Int(floor(gridY))
    let xRatio = min(max(gridX - Double(left), 0), 1)
    let yRatio = min(max(gridY - Double(top), 0), 1)

    let topLeft = wind(row: top, column: left)
    let topRight = wind(row: top, column: left + 1)
    let bottomLeft = wind(row: top + 1, column: left)
    let bottomRight = wind(row: top + 1, column: left + 1)
    return bilinearWind(
      topLeft: topLeft,
      topRight: topRight,
      bottomLeft: bottomLeft,
      bottomRight: bottomRight,
      xRatio: xRatio,
      yRatio: yRatio
    )
  }

  func metalField(maxSpeed: Double) -> WindMetalField {
    guard !values.isEmpty else {
      return WindMetalField(
        columns: 1,
        rows: 1,
        vectors: [SIMD4<Float>(0, -1, 0, 0)]
      )
    }
    let scale = max(maxSpeed, 1)
    let vectors = values.map { wind -> SIMD4<Float> in
      let radians = wind.flowToDegrees * .pi / 180
      return SIMD4<Float>(
        Float(sin(radians)),
        Float(-cos(radians)),
        Float(min(max(wind.speedMS / scale, 0), 1)),
        Float(max(wind.speedMS, 0))
      )
    }
    return WindMetalField(columns: columns, rows: rows, vectors: vectors)
  }

  func curvatureScore(row: Int, column: Int) -> Double {
    let center = wind(row: row, column: column)
    let left = wind(row: row, column: column - 1)
    let right = wind(row: row, column: column + 1)
    let top = wind(row: row - 1, column: column)
    let bottom = wind(row: row + 1, column: column)
    let horizontalTurn = abs(angleDeltaDegrees(left.flowToDegrees, right.flowToDegrees))
    let verticalTurn = abs(angleDeltaDegrees(top.flowToDegrees, bottom.flowToDegrees))
    let localTurn = abs(angleDeltaDegrees(center.flowToDegrees, left.flowToDegrees))
      + abs(angleDeltaDegrees(center.flowToDegrees, right.flowToDegrees))
      + abs(angleDeltaDegrees(center.flowToDegrees, top.flowToDegrees))
      + abs(angleDeltaDegrees(center.flowToDegrees, bottom.flowToDegrees))
    return min(1.0, (horizontalTurn + verticalTurn + localTurn * 0.35) / 300.0)
  }

  func contourSegments(row: Int, column: Int, level: Double) -> [PressureContourSegment] {
    let topLeft = wind(row: row, column: column)
    let topRight = wind(row: row, column: column + 1)
    let bottomRight = wind(row: row + 1, column: column + 1)
    let bottomLeft = wind(row: row + 1, column: column)

    guard let p0 = topLeft.pressureHPa,
          let p1 = topRight.pressureHPa,
          let p2 = bottomRight.pressureHPa,
          let p3 = bottomLeft.pressureHPa else {
      return []
    }

    let x0 = CGFloat(column) * cellWidth
    let x1 = CGFloat(column + 1) * cellWidth
    let y0 = CGFloat(row) * cellHeight
    let y1 = CGFloat(row + 1) * cellHeight

    var crossings: [CGPoint] = []
    appendCrossing(
      from: CGPoint(x: x0, y: y0),
      value: p0,
      to: CGPoint(x: x1, y: y0),
      otherValue: p1,
      level: level,
      into: &crossings
    )
    appendCrossing(
      from: CGPoint(x: x1, y: y0),
      value: p1,
      to: CGPoint(x: x1, y: y1),
      otherValue: p2,
      level: level,
      into: &crossings
    )
    appendCrossing(
      from: CGPoint(x: x1, y: y1),
      value: p2,
      to: CGPoint(x: x0, y: y1),
      otherValue: p3,
      level: level,
      into: &crossings
    )
    appendCrossing(
      from: CGPoint(x: x0, y: y1),
      value: p3,
      to: CGPoint(x: x0, y: y0),
      otherValue: p0,
      level: level,
      into: &crossings
    )

    switch crossings.count {
    case 0, 1:
      return []
    case 2, 3:
      return [PressureContourSegment(start: crossings[0], end: crossings[1])]
    default:
      return [
        PressureContourSegment(start: crossings[0], end: crossings[1]),
        PressureContourSegment(start: crossings[2], end: crossings[3])
      ]
    }
  }

  func pressureExtremeCenters() -> [PressureCenter] {
    var minCandidate: (index: Int, pressure: Double)?
    var maxCandidate: (index: Int, pressure: Double)?

    for (index, value) in values.enumerated() {
      guard let pressure = value.pressureHPa else {
        continue
      }
      if minCandidate == nil || pressure < (minCandidate?.pressure ?? pressure) {
        minCandidate = (index, pressure)
      }
      if maxCandidate == nil || pressure > (maxCandidate?.pressure ?? pressure) {
        maxCandidate = (index, pressure)
      }
    }

    var centers: [PressureCenter] = []
    if let minCandidate {
      centers.append(center(kind: .low, index: minCandidate.index, pressure: minCandidate.pressure))
    }
    if let maxCandidate,
       maxCandidate.index != minCandidate?.index {
      centers.append(center(kind: .high, index: maxCandidate.index, pressure: maxCandidate.pressure))
    }
    return centers
  }

  func pressureCenterCandidate(row: Int, column: Int) -> PressureCenter? {
    let centerWind = wind(row: row, column: column)
    guard let pressure = centerWind.pressureHPa else {
      return nil
    }

    let neighbors = [
      wind(row: row - 1, column: column).pressureHPa,
      wind(row: row + 1, column: column).pressureHPa,
      wind(row: row, column: column - 1).pressureHPa,
      wind(row: row, column: column + 1).pressureHPa,
      wind(row: row - 1, column: column - 1).pressureHPa,
      wind(row: row - 1, column: column + 1).pressureHPa,
      wind(row: row + 1, column: column - 1).pressureHPa,
      wind(row: row + 1, column: column + 1).pressureHPa
    ].compactMap { $0 }

    guard neighbors.count >= 5 else {
      return nil
    }

    let isLow = neighbors.allSatisfy { pressure <= $0 - 0.35 }
    let isHigh = neighbors.allSatisfy { pressure >= $0 + 0.35 }
    guard isLow || isHigh else {
      return nil
    }

    return PressureCenter(
      kind: isLow ? .low : .high,
      point: CGPoint(
        x: (CGFloat(column) + 0.5) * cellWidth,
        y: (CGFloat(row) + 0.5) * cellHeight
      ),
      pressure: pressure
    )
  }

  func vortexFocusCenters() -> [VortexFocusCenter] {
    var candidates: [VortexFocusCenter] = []
    let pressureLows = pressureExtremeCenters().filter { $0.kind == .low }
    for low in pressureLows {
      let row = min(max(Int(low.point.y / max(cellHeight, 1)), 1), max(rows - 2, 1))
      let column = min(max(Int(low.point.x / max(cellWidth, 1)), 1), max(columns - 2, 1))
      let curvature = curvatureScore(row: row, column: column)
      let wind = self.wind(row: row, column: column)
      let speedStrength = min(1.0, wind.speedMS / 18.0)
      candidates.append(
        VortexFocusCenter(
          point: low.point,
          strength: min(1.0, 0.42 + curvature * 0.42 + speedStrength * 0.28)
        )
      )
    }

    let rowStep = max(3, rows / 18)
    let columnStep = max(3, columns / 14)
    for row in stride(from: 2, to: max(rows - 2, 2), by: rowStep) {
      for column in stride(from: 2, to: max(columns - 2, 2), by: columnStep) {
        let curvature = curvatureScore(row: row, column: column)
        let wind = self.wind(row: row, column: column)
        guard curvature > 0.52,
              wind.speedMS >= 5.0 else {
          continue
        }
        let point = CGPoint(
          x: (CGFloat(column) + 0.5) * cellWidth,
          y: (CGFloat(row) + 0.5) * cellHeight
        )
        guard !candidates.contains(where: { distanceSquared($0.point, point) < 8_100 }) else {
          continue
        }
        candidates.append(VortexFocusCenter(point: point, strength: min(1.0, curvature * 0.82)))
      }
    }

    return candidates
      .sorted { lhs, rhs in
        lhs.strength > rhs.strength
      }
  }

  private func clamped(row: Int, column: Int) -> Int {
    let safeRow = min(max(row, 0), max(rows - 1, 0))
    let safeColumn = min(max(column, 0), max(columns - 1, 0))
    return safeRow * columns + safeColumn
  }

  private func bilinearWind(
    topLeft: WindVectorPoint,
    topRight: WindVectorPoint,
    bottomLeft: WindVectorPoint,
    bottomRight: WindVectorPoint,
    xRatio: Double,
    yRatio: Double
  ) -> WindVectorPoint {
    let weights = [
      (point: topLeft, weight: (1 - xRatio) * (1 - yRatio)),
      (point: topRight, weight: xRatio * (1 - yRatio)),
      (point: bottomLeft, weight: (1 - xRatio) * yRatio),
      (point: bottomRight, weight: xRatio * yRatio)
    ]
    let totalWeight = max(weights.reduce(0.0) { $0 + $1.weight }, 0.0001)
    var latitude = 0.0
    var longitude = 0.0
    var speed = 0.0
    var sinSum = 0.0
    var cosSum = 0.0
    var pressure = 0.0
    var pressureWeight = 0.0
    var precipitation = 0.0
    var precipitationWeight = 0.0

    for item in weights {
      latitude += item.point.latitude * item.weight
      longitude += item.point.longitude * item.weight
      speed += item.point.speedMS * item.weight
      let radians = item.point.flowToDegrees * .pi / 180
      sinSum += sin(radians) * item.weight
      cosSum += cos(radians) * item.weight
      if let value = item.point.pressureHPa {
        pressure += value * item.weight
        pressureWeight += item.weight
      }
      if let value = item.point.precipitationMMH {
        precipitation += value * item.weight
        precipitationWeight += item.weight
      }
    }

    let flowDegrees = atan2(sinSum / totalWeight, cosSum / totalWeight) * 180 / .pi
    return WindVectorPoint(
      latitude: latitude / totalWeight,
      longitude: longitude / totalWeight,
      speedMS: speed / totalWeight,
      directionDegrees: flowDegrees + 180,
      pressureHPa: pressureWeight > 0 ? pressure / pressureWeight : nil,
      precipitationMMH: precipitationWeight > 0 ? precipitation / precipitationWeight : nil
    )
  }

  private func angleDeltaDegrees(_ lhs: Double, _ rhs: Double) -> Double {
    var delta = lhs - rhs
    while delta > 180 {
      delta -= 360
    }
    while delta < -180 {
      delta += 360
    }
    return delta
  }

  private func distanceSquared(_ lhs: CGPoint, _ rhs: CGPoint) -> CGFloat {
    let dx = lhs.x - rhs.x
    let dy = lhs.y - rhs.y
    return dx * dx + dy * dy
  }

  private func center(kind: PressureCenter.Kind, index: Int, pressure: Double) -> PressureCenter {
    let row = index / max(columns, 1)
    let column = index % max(columns, 1)
    return PressureCenter(
      kind: kind,
      point: CGPoint(
        x: (CGFloat(column) + 0.5) * cellWidth,
        y: (CGFloat(row) + 0.5) * cellHeight
      ),
      pressure: pressure
    )
  }

  private func appendCrossing(
    from start: CGPoint,
    value: Double,
    to end: CGPoint,
    otherValue: Double,
    level: Double,
    into crossings: inout [CGPoint]
  ) {
    guard value != otherValue,
          (value <= level && otherValue >= level) || (value >= level && otherValue <= level) else {
      return
    }
    let ratio = CGFloat((level - value) / (otherValue - value))
    crossings.append(
      CGPoint(
        x: start.x + (end.x - start.x) * ratio,
        y: start.y + (end.y - start.y) * ratio
      )
    )
  }
}

private struct PressureContourSegment {
  var start: CGPoint
  var end: CGPoint
}

private struct PressureCenter {
  enum Kind {
    case low
    case high
  }

  var kind: Kind
  var point: CGPoint
  var pressure: Double
}

private struct VortexFocusCenter {
  var point: CGPoint
  var strength: Double
}

private enum WindFieldInterpolator {
  static func wind(latitude: Double, longitude: Double, index: WindSpatialIndex, fallback: [WindVectorPoint]) -> WindVectorPoint {
    let points = index.near(latitude: latitude, longitude: longitude, fallback: fallback)

    var speedSum = 0.0
    var sinSum = 0.0
    var cosSum = 0.0
    var weightSum = 0.0
    var pressureSum = 0.0
    var pressureWeightSum = 0.0
    var precipitationSum = 0.0
    var precipitationWeightSum = 0.0

    for point in points {
      let distance = distanceSquared(latitude: latitude, longitude: longitude, point: point)
      if distance < 0.000001 {
        return point
      }
      let weight = 1 / pow(distance + 0.58, 1.18)
      let radians = point.flowToDegrees * .pi / 180
      speedSum += point.speedMS * weight
      sinSum += sin(radians) * weight
      cosSum += cos(radians) * weight
      if let pressure = point.pressureHPa {
        pressureSum += pressure * weight
        pressureWeightSum += weight
      }
      if let precipitation = point.precipitationMMH {
        precipitationSum += precipitation * weight
        precipitationWeightSum += weight
      }
      weightSum += weight
    }

    guard weightSum > 0 else {
      return points[0]
    }

    let flowDegrees = atan2(sinSum / weightSum, cosSum / weightSum) * 180 / .pi
    return WindVectorPoint(
      latitude: latitude,
      longitude: longitude,
      speedMS: speedSum / weightSum,
      directionDegrees: flowDegrees + 180,
      pressureHPa: pressureWeightSum > 0 ? pressureSum / pressureWeightSum : nil,
      precipitationMMH: precipitationWeightSum > 0 ? precipitationSum / precipitationWeightSum : nil
    )
  }

  private static func distanceSquared(latitude: Double, longitude: Double, point: WindVectorPoint) -> Double {
    let dLat = latitude - point.latitude
    let longitudeScale = max(0.35, cos(latitude * .pi / 180))
    let dLon = (longitude - point.longitude) * longitudeScale
    return dLat * dLat + dLon * dLon
  }
}

private struct WindSpatialIndex {
  private var cells: [Cell: [WindVectorPoint]] = [:]
  private let cellSize = 4.0

  init(points: [WindVectorPoint]) {
    for point in points {
      cells[cell(forLatitude: point.latitude, longitude: point.longitude), default: []].append(point)
    }
  }

  func near(latitude: Double, longitude: Double, fallback: [WindVectorPoint]) -> [WindVectorPoint] {
    let center = cell(forLatitude: latitude, longitude: longitude)
    var output: [WindVectorPoint] = []
    output.reserveCapacity(36)
    for y in (center.y - 1)...(center.y + 1) {
      for x in (center.x - 1)...(center.x + 1) {
        if let points = cells[Cell(x: x, y: y)] {
          output.append(contentsOf: points)
        }
      }
    }
    guard !output.isEmpty else {
      return fallback
    }
    return Array(
      output
        .sorted {
          Self.distanceSquared(latitude: latitude, longitude: longitude, point: $0)
            < Self.distanceSquared(latitude: latitude, longitude: longitude, point: $1)
        }
        .prefix(16)
    )
  }

  private static func distanceSquared(latitude: Double, longitude: Double, point: WindVectorPoint) -> Double {
    let dLat = latitude - point.latitude
    let longitudeScale = max(0.35, cos(latitude * .pi / 180))
    let dLon = (longitude - point.longitude) * longitudeScale
    return dLat * dLat + dLon * dLon
  }

  private func cell(forLatitude latitude: Double, longitude: Double) -> Cell {
    Cell(x: Int(floor(longitude / cellSize)), y: Int(floor(latitude / cellSize)))
  }

  private struct Cell: Hashable {
    var x: Int
    var y: Int
  }
}

private enum WindMapDrawing {
  static func drawGrid(context: inout GraphicsContext, size: CGSize, mapRect: MKMapRect) {
    let bounds = visibleBounds(for: mapRect)
    var path = Path()
    for latitude in stride(from: roundedDown(bounds.minLatitude, step: 5), through: roundedUp(bounds.maxLatitude, step: 5), by: 5.0) {
      var first = true
      for longitude in stride(from: bounds.minLongitude, through: bounds.maxLongitude, by: max((bounds.maxLongitude - bounds.minLongitude) / 24, 1)) {
        guard let p = point(latitude: latitude, longitude: longitude, size: size, mapRect: mapRect) else {
          continue
        }
        if first {
          path.move(to: p)
          first = false
        } else {
          path.addLine(to: p)
        }
      }
    }
    for longitude in stride(from: roundedDown(bounds.minLongitude, step: 5), through: roundedUp(bounds.maxLongitude, step: 5), by: 5.0) {
      var first = true
      for latitude in stride(from: bounds.minLatitude, through: bounds.maxLatitude, by: max((bounds.maxLatitude - bounds.minLatitude) / 24, 1)) {
        guard let p = point(latitude: latitude, longitude: longitude, size: size, mapRect: mapRect) else {
          continue
        }
        if first {
          path.move(to: p)
          first = false
        } else {
          path.addLine(to: p)
        }
      }
    }
    context.stroke(path, with: .color(.white.opacity(0.08)), lineWidth: 0.8)
  }

  static func drawCoastlines(context: inout GraphicsContext, size: CGSize, mapRect: MKMapRect) {
    for line in coastlinePolylines {
      var path = Path()
      var didStart = false
      for (index, coordinate) in line.enumerated() {
        guard let p = point(latitude: coordinate.latitude, longitude: coordinate.longitude, size: size, mapRect: mapRect, margin: 0.35) else {
          continue
        }
        if index == 0 || !didStart {
          path.move(to: p)
          didStart = true
        } else {
          path.addLine(to: p)
        }
      }
      if didStart {
        context.stroke(path, with: .color(.black.opacity(0.42)), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(.white.opacity(0.22)), style: StrokeStyle(lineWidth: 0.55, lineCap: .round, lineJoin: .round))
      }
    }
  }

  static func point(latitude: Double, longitude: Double, size: CGSize, mapRect: MKMapRect, margin: Double = 0.05) -> CGPoint? {
    guard mapRect.width > 0, mapRect.height > 0 else {
      return nil
    }
    let mapPoint = MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    let x = (mapPoint.x - mapRect.minX) / mapRect.width
    let y = (mapPoint.y - mapRect.minY) / mapRect.height
    guard x >= -margin, x <= 1 + margin, y >= -margin, y <= 1 + margin else {
      return nil
    }
    return CGPoint(x: CGFloat(x) * size.width, y: CGFloat(y) * size.height)
  }

  static func coordinate(at canvasPoint: CGPoint, size: CGSize, mapRect: MKMapRect) -> CLLocationCoordinate2D {
    let x = mapRect.minX + Double(canvasPoint.x / max(size.width, 1)) * mapRect.width
    let y = mapRect.minY + Double(canvasPoint.y / max(size.height, 1)) * mapRect.height
    return MKMapPoint(x: x, y: y).coordinate
  }

  private static func visibleBounds(for mapRect: MKMapRect) -> (minLatitude: Double, maxLatitude: Double, minLongitude: Double, maxLongitude: Double) {
    let topLeft = MKMapPoint(x: mapRect.minX, y: mapRect.minY).coordinate
    let bottomRight = MKMapPoint(x: mapRect.maxX, y: mapRect.maxY).coordinate
    return (
      minLatitude: min(topLeft.latitude, bottomRight.latitude),
      maxLatitude: max(topLeft.latitude, bottomRight.latitude),
      minLongitude: min(topLeft.longitude, bottomRight.longitude),
      maxLongitude: max(topLeft.longitude, bottomRight.longitude)
    )
  }

  private static func roundedDown(_ value: Double, step: Double) -> Double {
    floor(value / step) * step
  }

  private static func roundedUp(_ value: Double, step: Double) -> Double {
    ceil(value / step) * step
  }

  private struct Coordinate {
    var latitude: Double
    var longitude: Double
  }

  private static let coastlinePolylines: [[Coordinate]] = [
    [
      Coordinate(latitude: 34.2, longitude: 130.8),
      Coordinate(latitude: 35.0, longitude: 132.5),
      Coordinate(latitude: 35.4, longitude: 134.5),
      Coordinate(latitude: 35.2, longitude: 136.4),
      Coordinate(latitude: 36.0, longitude: 138.5),
      Coordinate(latitude: 37.6, longitude: 140.7),
      Coordinate(latitude: 39.8, longitude: 141.8),
      Coordinate(latitude: 41.2, longitude: 140.8),
      Coordinate(latitude: 40.1, longitude: 140.0),
      Coordinate(latitude: 38.5, longitude: 139.5),
      Coordinate(latitude: 36.7, longitude: 137.5),
      Coordinate(latitude: 35.4, longitude: 135.9),
      Coordinate(latitude: 34.4, longitude: 133.0),
      Coordinate(latitude: 33.7, longitude: 131.3),
      Coordinate(latitude: 34.2, longitude: 130.8)
    ],
    [
      Coordinate(latitude: 32.0, longitude: 130.0),
      Coordinate(latitude: 33.5, longitude: 130.4),
      Coordinate(latitude: 33.8, longitude: 131.8),
      Coordinate(latitude: 32.8, longitude: 132.1),
      Coordinate(latitude: 31.4, longitude: 131.0),
      Coordinate(latitude: 31.2, longitude: 130.2),
      Coordinate(latitude: 32.0, longitude: 130.0)
    ],
    [
      Coordinate(latitude: 33.2, longitude: 132.0),
      Coordinate(latitude: 34.2, longitude: 133.1),
      Coordinate(latitude: 34.2, longitude: 134.8),
      Coordinate(latitude: 33.4, longitude: 134.4),
      Coordinate(latitude: 33.0, longitude: 133.1),
      Coordinate(latitude: 33.2, longitude: 132.0)
    ],
    [
      Coordinate(latitude: 41.5, longitude: 140.8),
      Coordinate(latitude: 42.6, longitude: 141.0),
      Coordinate(latitude: 44.0, longitude: 141.7),
      Coordinate(latitude: 45.4, longitude: 142.8),
      Coordinate(latitude: 44.2, longitude: 145.5),
      Coordinate(latitude: 42.8, longitude: 145.2),
      Coordinate(latitude: 41.8, longitude: 143.3),
      Coordinate(latitude: 41.5, longitude: 140.8)
    ],
    [
      Coordinate(latitude: 24.8, longitude: 121.8),
      Coordinate(latitude: 23.8, longitude: 121.4),
      Coordinate(latitude: 22.6, longitude: 120.8),
      Coordinate(latitude: 21.9, longitude: 120.3),
      Coordinate(latitude: 23.2, longitude: 120.0),
      Coordinate(latitude: 24.4, longitude: 120.5),
      Coordinate(latitude: 25.2, longitude: 121.3),
      Coordinate(latitude: 24.8, longitude: 121.8)
    ],
    [
      Coordinate(latitude: 38.8, longitude: 124.0),
      Coordinate(latitude: 37.2, longitude: 126.0),
      Coordinate(latitude: 35.4, longitude: 126.3),
      Coordinate(latitude: 34.4, longitude: 128.1),
      Coordinate(latitude: 35.5, longitude: 129.4),
      Coordinate(latitude: 37.4, longitude: 129.2),
      Coordinate(latitude: 39.7, longitude: 127.8),
      Coordinate(latitude: 41.8, longitude: 129.7)
    ],
    [
      Coordinate(latitude: 22.2, longitude: 114.0),
      Coordinate(latitude: 24.0, longitude: 118.0),
      Coordinate(latitude: 26.0, longitude: 119.8),
      Coordinate(latitude: 29.5, longitude: 121.8),
      Coordinate(latitude: 31.5, longitude: 121.2),
      Coordinate(latitude: 34.0, longitude: 120.2),
      Coordinate(latitude: 36.7, longitude: 122.5),
      Coordinate(latitude: 38.8, longitude: 121.3),
      Coordinate(latitude: 40.8, longitude: 121.0)
    ],
    [
      Coordinate(latitude: 14.5, longitude: 120.5),
      Coordinate(latitude: 16.0, longitude: 121.2),
      Coordinate(latitude: 18.4, longitude: 122.2),
      Coordinate(latitude: 19.2, longitude: 121.3)
    ],
    [
      Coordinate(latitude: 26.5, longitude: 127.6),
      Coordinate(latitude: 27.0, longitude: 128.2),
      Coordinate(latitude: 28.3, longitude: 129.4),
      Coordinate(latitude: 30.5, longitude: 130.6),
      Coordinate(latitude: 31.6, longitude: 131.0)
    ],
    [
      Coordinate(latitude: 46.0, longitude: 142.0),
      Coordinate(latitude: 48.0, longitude: 142.5),
      Coordinate(latitude: 50.0, longitude: 143.2)
    ]
  ]
}

#Preview {
  NavigationStack {
    WindFlowView(client: .preview)
  }
}
