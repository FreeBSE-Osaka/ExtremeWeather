import CoreLocation
import ImageIO
import MapKit
import SwiftUI
import UIKit
import UserNotifications
import UniformTypeIdentifiers

struct XBandRadarView: View {
  @Environment(\.openURL) private var openURL
  @StateObject private var locationStore = RadarLocationStore()
  @StateObject private var monitoringLocationStore = MonitoringLocationStore.shared
  @State private var frames: [RadarFrame] = []
  @State private var selectedFrameIndex = 0
  @State private var phase: LoadingPhase = .loading
  @State private var isPlaying = false
  @State private var risk: RainApproachRisk = .waiting
  @State private var riskTask: Task<Void, Never>?
  @State private var lastNotificationDate: Date?
  @State private var lastRadarRefreshDate: Date?

  private let timelineTimer = Timer.publish(every: 0.85, on: .main, in: .common).autoconnect()
  private let autoRefreshTimer = Timer.publish(every: 5 * 60, on: .main, in: .common).autoconnect()

  var body: some View {
    ZStack(alignment: .top) {
      NativeRadarMap(
        frame: selectedFrame,
        userCoordinate: effectiveLocation?.coordinate,
        centerRequestID: locationStore.centerRequestID
      )
        .ignoresSafeArea(edges: .top)

      VStack(spacing: 0) {
        RadarHeader(
          frame: selectedFrame,
          phase: phase,
          isPlaying: isPlaying,
          locationState: locationStore.state,
          risk: risk,
          lastRefreshDate: lastRadarRefreshDate,
          onReload: {
            Task {
              await loadRadarTimes()
              await refreshApproachRisk()
            }
          },
          onLocate: {
            locationStore.requestLocation()
          },
          onOpenJMA: {
            openURL(RadarLinks.jmaNowcast)
          }
        )
        Spacer()
        RadarTimeline(
          frames: frames,
          selectedFrameIndex: $selectedFrameIndex,
          isPlaying: $isPlaying
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
      }
    }
    .navigationTitle("雨雲")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .navigationBar)
    .task {
      await loadRadarTimes()
      await refreshApproachRisk()
    }
    .refreshable {
      await loadRadarTimes()
      await refreshApproachRisk()
    }
    .onReceive(timelineTimer) { _ in
      guard isPlaying, !frames.isEmpty else {
        return
      }
      selectedFrameIndex = (selectedFrameIndex + 1) % frames.count
    }
    .onReceive(autoRefreshTimer) { _ in
      guard phase != .loading else {
        return
      }
      Task {
        await loadRadarTimes()
        await refreshApproachRisk()
      }
    }
    .onChange(of: locationStore.currentLocation?.timestamp) { _, _ in
      scheduleApproachRiskRefresh()
    }
    .onChange(of: monitoringLocationStore.snapshot) { _, _ in
      scheduleApproachRiskRefresh()
    }
    .onChange(of: frames) { _, _ in
      scheduleApproachRiskRefresh()
    }
  }

  private var selectedFrame: RadarFrame? {
    guard frames.indices.contains(selectedFrameIndex) else {
      return nil
    }
    return frames[selectedFrameIndex]
  }

  private var effectiveLocation: CLLocation? {
    if let current = locationStore.currentLocation {
      return current
    }
    guard let snapshot = monitoringLocationStore.snapshot else { return nil }
    return CLLocation(latitude: snapshot.latitude, longitude: snapshot.longitude)
  }

  @MainActor
  private func loadRadarTimes() async {
    phase = .loading
    do {
      let loadedFrames = try await JMANowcastTileClient.live.fetchFrames()
      frames = loadedFrames
      selectedFrameIndex = loadedFrames.latestObservationIndex
      lastRadarRefreshDate = Date()
      phase = .loaded
    } catch {
      phase = .failed(error.localizedDescription)
    }
  }

  private func scheduleApproachRiskRefresh() {
    riskTask?.cancel()
    riskTask = Task {
      try? await Task.sleep(nanoseconds: 350_000_000)
      await refreshApproachRisk()
    }
  }

  @MainActor
  private func refreshApproachRisk() async {
    guard let location = effectiveLocation else {
      risk = .needsLocation
      return
    }
    guard let frame = frames.frameClosest(toLeadMinutes: 10) else {
      risk = .waiting
      return
    }
    risk = .checking
    do {
      let nextRisk = try await RainApproachAnalyzer.live.evaluate(frame, location)
      risk = nextRisk
      await notifyIfNeeded(nextRisk)
    } catch {
      risk = .failed(error.localizedDescription)
    }
  }

  private func notifyIfNeeded(_ risk: RainApproachRisk) async {
    guard risk.shouldNotify else {
      return
    }
    if let lastNotificationDate,
       Date().timeIntervalSince(lastNotificationDate) < 10 * 60 {
      return
    }
    var settings = await UNUserNotificationCenter.current().notificationSettings()
    if settings.authorizationStatus == .notDetermined {
      _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
      settings = await UNUserNotificationCenter.current().notificationSettings()
    }
    guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
      return
    }
    let content = UNMutableNotificationContent()
    content.title = risk.notificationTitle
    content.body = risk.notificationBody
    content.sound = .default
    let request = UNNotificationRequest(
      identifier: "extremeweather-rain-approach-\(Int(Date().timeIntervalSince1970))",
      content: content,
      trigger: nil
    )
    do {
      try await UNUserNotificationCenter.current().add(request)
      await MainActor.run {
        lastNotificationDate = Date()
      }
    } catch {
      await MainActor.run {
        self.risk = .failed(error.localizedDescription)
      }
    }
  }
}

private struct RadarHeader: View {
  var frame: RadarFrame?
  var phase: LoadingPhase
  var isPlaying: Bool
  var locationState: RadarLocationState
  var risk: RainApproachRisk
  var lastRefreshDate: Date?
  var onReload: () -> Void
  var onLocate: () -> Void
  var onOpenJMA: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Label("気象庁 高解像度降水ナウキャスト", systemImage: "cloud.bolt.rain")
          .font(.headline)
        Spacer()
        Button(action: onLocate) {
          Image(systemName: locationState.systemImage)
            .font(.headline.weight(.semibold))
            .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .foregroundStyle(locationState.tint)
        .accessibilityLabel(locationState.title)
        RadarStatusPill(phase: phase)
        Button(action: onReload) {
          Image(systemName: "arrow.clockwise")
            .font(.headline.weight(.semibold))
            .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("再読み込み")
      }

      HStack(spacing: 8) {
        if let frame {
          VStack(alignment: .leading, spacing: 2) {
            Text(frame.displayTime)
              .font(.title3.weight(.heavy))
              .monospacedDigit()
            Text(frame.leadText)
              .font(.caption.weight(.bold))
              .foregroundStyle(frame.isForecast ? .orange : .secondary)
          }
        } else {
          Text("降水タイル未取得")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
          }
        Spacer()
        RadarFreshnessPill(frame: frame, lastRefreshDate: lastRefreshDate)
        Button(action: onOpenJMA) {
          Label("気象庁公式", systemImage: "safari")
            .labelStyle(.iconOnly)
            .frame(width: 32, height: 32)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("気象庁公式を開く")
      }

      HStack(spacing: 8) {
        Label(risk.title, systemImage: risk.systemImage)
          .font(.subheadline.weight(.bold))
          .foregroundStyle(risk.tint)
        Spacer()
        Text(risk.detail)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .minimumScaleFactor(0.75)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(risk.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          RainRateChip(title: "20", subtitle: "強雨", color: .yellow)
          RainRateChip(title: "30", subtitle: "激雨", color: .orange)
          RainRateChip(title: "50", subtitle: "非常", color: .pink)
          RainRateChip(title: "80", subtitle: "猛烈", color: .purple)
          RainRateChip(title: "帯状", subtitle: "停滞", color: .cyan, accessibilityText: "帯状停滞")
        }
        .padding(.vertical, 1)
      }
    }
    .padding(.horizontal, 12)
    .padding(.top, 10)
    .padding(.bottom, 10)
    .background(.thinMaterial)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(.black.opacity(0.08))
        .frame(height: 0.6)
    }
  }
}

private struct RadarStatusPill: View {
  var phase: LoadingPhase

  var body: some View {
    Label(title, systemImage: symbolName)
      .font(.caption.weight(.semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 9)
      .padding(.vertical, 5)
      .background(color.opacity(0.12), in: Capsule())
  }

  private var title: String {
    switch phase {
    case .loading: "取得中"
    case .loaded: "表示中"
    case .failed: "要確認"
    }
  }

  private var symbolName: String {
    switch phase {
    case .loading: "arrow.triangle.2.circlepath"
    case .loaded: "checkmark.circle"
    case .failed: "exclamationmark.triangle"
    }
  }

  private var color: Color {
    switch phase {
    case .loading: .orange
    case .loaded: .green
    case .failed: .red
    }
  }
}

private struct RadarFreshnessPill: View {
  var frame: RadarFrame?
  var lastRefreshDate: Date?

  var body: some View {
    Label(title, systemImage: systemImage)
      .font(.caption.weight(.semibold))
      .foregroundStyle(tint)
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(tint.opacity(0.12), in: Capsule())
      .accessibilityLabel("観測データ鮮度 \(title)")
  }

  private var title: String {
    guard let ageMinutes else {
      return lastRefreshDate == nil ? "未更新" : "時刻確認"
    }
    if ageMinutes <= 1 {
      return "観測 最新"
    }
    return "観測 \(ageMinutes)分前"
  }

  private var systemImage: String {
    guard let ageMinutes else {
      return "clock.badge.questionmark"
    }
    if ageMinutes >= 20 {
      return "exclamationmark.triangle"
    }
    if ageMinutes >= 10 {
      return "clock.badge.exclamationmark"
    }
    return "clock"
  }

  private var tint: Color {
    guard let ageMinutes else {
      return .secondary
    }
    if ageMinutes >= 20 {
      return .red
    }
    if ageMinutes >= 10 {
      return .orange
    }
    return .green
  }

  private var ageMinutes: Int? {
    guard let date = frame?.latestObservationDate else {
      return nil
    }
    return max(0, Int(Date().timeIntervalSince(date).rounded() / 60))
  }
}

private struct RainRateChip: View {
  var title: String
  var subtitle: String
  var color: Color
  var accessibilityText: String?

  var body: some View {
    HStack(spacing: 4) {
      Text(title)
        .font(.caption.weight(.heavy))
        .monospacedDigit()
      Text(subtitle)
        .font(.caption2.weight(.bold))
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(color.gradient, in: Capsule())
    .accessibilityLabel(accessibilityText ?? "\(title)ミリ毎時 \(subtitle)")
  }
}

private struct RadarTimeline: View {
  var frames: [RadarFrame]
  @Binding var selectedFrameIndex: Int
  @Binding var isPlaying: Bool

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 10) {
        Button {
          isPlaying.toggle()
        } label: {
          Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .font(.title3.weight(.bold))
            .frame(width: 46, height: 40)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isPlaying ? .black : .white)
        .background(isPlaying ? Color.orange : .white.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))

        Button {
          isPlaying = false
          selectedFrameIndex = max(selectedFrameIndex - 1, 0)
        } label: {
          Image(systemName: "chevron.left")
            .font(.subheadline.weight(.bold))
            .frame(width: 30, height: 34)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)

        Spacer()
        VStack(spacing: 1) {
          Text(currentFrame?.displayTime ?? "--:--")
            .font(.system(size: 18, weight: .heavy))
            .monospacedDigit()
          Text(currentFrame?.leadText ?? "+--")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white.opacity(0.86))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .background(Color.orange, in: Capsule())
        Spacer()

        Button {
          isPlaying = false
          selectedFrameIndex = min(selectedFrameIndex + 1, max(frames.count - 1, 0))
        } label: {
          Image(systemName: "chevron.right")
            .font(.subheadline.weight(.bold))
            .frame(width: 30, height: 34)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
      }

      if frames.count > 1 {
        Slider(
          value: Binding(
            get: {
              Double(selectedFrameIndex)
            },
            set: { value in
              isPlaying = false
              selectedFrameIndex = min(max(Int(value.rounded()), 0), frames.count - 1)
            }
          ),
          in: 0...Double(frames.count - 1),
          step: 1
        )
        .tint(.orange)

        HStack {
          Text(frames.first?.displayTime ?? "--")
          Spacer()
          Text("5分刻み")
          Spacer()
          Text(frames.last?.displayTime ?? "--")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white.opacity(0.78))
      }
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

  private var currentFrame: RadarFrame? {
    guard frames.indices.contains(selectedFrameIndex) else {
      return nil
    }
    return frames[selectedFrameIndex]
  }
}

private struct NativeRadarMap: UIViewRepresentable {
  var frame: RadarFrame?
  var userCoordinate: CLLocationCoordinate2D?
  var centerRequestID: Int

  func makeUIView(context: Context) -> MKMapView {
    let mapView = MKMapView()
    mapView.delegate = context.coordinator
    mapView.mapType = .standard
    mapView.pointOfInterestFilter = .includingAll
    mapView.showsCompass = true
    mapView.showsScale = true
    mapView.showsUserLocation = true
    mapView.setRegion(RadarViewport.initialRegion, animated: false)
    return mapView
  }

  func updateUIView(_ mapView: MKMapView, context: Context) {
    if context.coordinator.centerRequestID != centerRequestID,
       let userCoordinate {
      context.coordinator.centerRequestID = centerRequestID
      mapView.setRegion(
        MKCoordinateRegion(
          center: userCoordinate,
          span: MKCoordinateSpan(latitudeDelta: 0.9, longitudeDelta: 0.9)
        ),
        animated: true
      )
    }

    let nextTileID = frame?.tileID
    guard context.coordinator.tileID != nextTileID else {
      return
    }
    context.coordinator.tileID = nextTileID
    guard let frame else {
      context.coordinator.removeAllRadarOverlays(from: mapView)
      context.coordinator.overlay = nil
      return
    }
    if let current = context.coordinator.overlay {
      context.coordinator.previousOverlays.append(current)
      context.coordinator.trimPreviousOverlays(from: mapView)
    }
    let overlay = JMANowcastTileOverlay(frame: frame)
    overlay.canReplaceMapContent = false
    overlay.onTilesReady = { [weak mapView, weak coordinator = context.coordinator, weak overlay] in
      guard let mapView, let coordinator, let overlay else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
        guard coordinator.overlay === overlay else { return }
        coordinator.removePreviousOverlays(from: mapView)
      }
    }
    context.coordinator.overlay = overlay
    mapView.addOverlay(overlay, level: .aboveLabels)
  }

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  final class Coordinator: NSObject, MKMapViewDelegate {
    var overlay: JMANowcastTileOverlay?
    var previousOverlays: [JMANowcastTileOverlay] = []
    var tileID: String?
    var centerRequestID = 0

    func trimPreviousOverlays(from mapView: MKMapView) {
      guard previousOverlays.count > 2 else { return }
      let staleCount = previousOverlays.count - 2
      let stale = Array(previousOverlays.prefix(staleCount))
      previousOverlays.removeFirst(staleCount)
      mapView.removeOverlays(stale)
    }

    func removePreviousOverlays(from mapView: MKMapView) {
      guard !previousOverlays.isEmpty else { return }
      mapView.removeOverlays(previousOverlays)
      previousOverlays.removeAll()
    }

    func removeAllRadarOverlays(from mapView: MKMapView) {
      var overlays = previousOverlays
      if let overlay { overlays.append(overlay) }
      if !overlays.isEmpty {
        mapView.removeOverlays(overlays)
      }
      previousOverlays.removeAll()
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
      guard let tileOverlay = overlay as? MKTileOverlay else {
        return MKOverlayRenderer(overlay: overlay)
      }
      let renderer = MKTileOverlayRenderer(tileOverlay: tileOverlay)
      renderer.alpha = (tileOverlay as? JMANowcastTileOverlay)?.displayAlpha ?? 0.72
      return renderer
    }
  }
}

final class JMANowcastTileOverlay: MKTileOverlay {
  private static let sourceMinimumZoom = 4
  private static let sourceMaximumZoom = 10
  // Apple Maps can keep zooming well past the JMA source pyramid (z10).
  // Advertising only z15 makes MKTileOverlayRenderer remove the layer once
  // the user crosses that level. Keep a derived pyramid through the normal
  // MapKit maximum and repeat the final source pixel where necessary.
  // MKMapView can reach z21-z22 on a Retina device. Stopping at z20 makes
  // MKTileOverlayRenderer remove the radar exactly when the final pinch or
  // double-tap settles, even though the parent JMA tile is still valid.
  private static let renderedMaximumZoom = 22
  private static let memoryCache: NSCache<NSString, NSData> = {
    let cache = NSCache<NSString, NSData>()
    cache.countLimit = 640
    cache.totalCostLimit = 64 * 1_024 * 1_024
    return cache
  }()

  private static let tileSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.requestCachePolicy = .returnCacheDataElseLoad
    configuration.timeoutIntervalForRequest = 12
    configuration.urlCache = URLCache(
      memoryCapacity: 32 * 1_024 * 1_024,
      diskCapacity: 96 * 1_024 * 1_024
    )
    return URLSession(configuration: configuration)
  }()

  /// Higher MapKit zoom levels can request many children backed by the same
  /// JMA z10 parent. Coalesce those requests so a pinch gesture does not start
  /// dozens of identical downloads and PNG decodes at once.
  private static let sourceLoader = RadarSourceTileLoader(session: tileSession)
  private static let derivedTileLoader = RadarDerivedTileLoader()

  private let frame: RadarFrame
  let displayAlpha: CGFloat
  private let callbackLock = NSLock()
  private var loadedTileKeys = Set<String>()
  private var didScheduleReadinessFallback = false
  private var didReportTilesReady = false
  private var readinessDebounceWorkItem: DispatchWorkItem?
  private var readinessFallbackWorkItem: DispatchWorkItem?
  var onTilesReady: (() -> Void)?

  init(frame: RadarFrame, displayAlpha: CGFloat = 0.72) {
    self.frame = frame
    self.displayAlpha = displayAlpha
    super.init(urlTemplate: nil)
    // JMA's hrpns pyramid publishes real precipitation tiles only at the
    // even zoom levels z4/z6/z8/z10. The odd levels are valid 256 px PNGs but
    // intentionally transparent. Advertising z3 or requesting z5/z7/z9
    // directly therefore made the radar disappear as MapKit crossed a zoom
    // boundary. Build every intermediate level from the nearest real parent.
    minimumZ = Self.sourceMinimumZoom
    // MapKit does not consistently retain a z10 overlay while the base map is
    // transitioning through higher zoom levels. Advertise a small derived
    // pyramid and crop each child from the real JMA z10 parent instead.
    maximumZ = Self.renderedMaximumZoom
    tileSize = CGSize(width: 256, height: 256)
  }

  override func url(forTilePath path: MKTileOverlayPath) -> URL {
    let source = sourcePath(for: path)
    return frame.tileURL(z: source.z, x: source.x, y: source.y)
  }

  override func loadTile(
    at path: MKTileOverlayPath,
    result: @escaping (Data?, (any Error)?) -> Void
  ) {
    let resultKey = "\(frame.tileID)/\(path.z)/\(path.x)/\(path.y)" as NSString
    if let data = Self.memoryCache.object(forKey: resultKey) {
      reportLoadedTileIfNeeded(key: resultKey as String)
      result(data as Data, nil)
      return
    }
    loadTile(
      at: path,
      resultKey: resultKey,
      candidates: sourcePaths(for: path),
      candidateIndex: 0,
      lastError: nil,
      result: result
    )
  }

  /// The high-resolution JMA pyramid is sparse: a z10 tile can temporarily be
  /// unavailable even while its z8/z6 parent contains precipitation. Returning
  /// an error for that one child leaves a conspicuous rectangular hole in
  /// MapKit. Fall back through the real even-zoom parents and derive the same
  /// requested child from the first available image instead.
  private func loadTile(
    at path: MKTileOverlayPath,
    resultKey: NSString,
    candidates: [MKTileOverlayPath],
    candidateIndex: Int,
    lastError: Error?,
    result: @escaping (Data?, (any Error)?) -> Void
  ) {
    guard candidates.indices.contains(candidateIndex) else {
      result(nil, lastError ?? RadarTileLoadError.derivedTileFailed)
      return
    }
    let sourcePath = candidates[candidateIndex]
    let url = frame.tileURL(z: sourcePath.z, x: sourcePath.x, y: sourcePath.y)
    let sourceKey = url.absoluteString as NSString
    if let data = Self.memoryCache.object(forKey: sourceKey) {
      finishTile(
        sourceData: data as Data,
        sourceKey: sourceKey,
        sourcePath: sourcePath,
        path: path,
        resultKey: resultKey,
        result: result
      )
      return
    }

    Self.sourceLoader.load(url: url) { [weak self] loadResult in
      guard let self else {
        result(nil, CancellationError())
        return
      }
      switch loadResult {
      case .success(let data):
        Self.memoryCache.setObject(data as NSData, forKey: sourceKey, cost: data.count)
        self.finishTile(
          sourceData: data,
          sourceKey: sourceKey,
          sourcePath: sourcePath,
          path: path,
          resultKey: resultKey,
          result: result
        )
      case .failure(let error):
        self.loadTile(
          at: path,
          resultKey: resultKey,
          candidates: candidates,
          candidateIndex: candidateIndex + 1,
          lastError: error,
          result: result
        )
      }
    }
  }

  private func finishTile(
    sourceData: Data,
    sourceKey: NSString,
    sourcePath: MKTileOverlayPath,
    path: MKTileOverlayPath,
    resultKey: NSString,
    result: @escaping (Data?, (any Error)?) -> Void
  ) {
    guard sourcePath.z != path.z else {
      Self.memoryCache.setObject(sourceData as NSData, forKey: resultKey, cost: sourceData.count)
      reportLoadedTileIfNeeded(key: resultKey as String)
      result(sourceData, nil)
      return
    }

    Self.derivedTileLoader.load(
      sourceData: sourceData,
      sourceKey: sourceKey as String,
      path: path,
      sourceZoom: sourcePath.z,
      resultKey: resultKey as String
    ) { [weak self] derivedResult in
      guard let self else {
        result(nil, CancellationError())
        return
      }
      switch derivedResult {
      case .success(let data):
        Self.memoryCache.setObject(data as NSData, forKey: resultKey, cost: data.count)
        self.reportLoadedTileIfNeeded(key: resultKey as String)
        result(data, nil)
      case .failure(let error):
        result(nil, error)
      }
    }
  }

  private func sourcePath(for path: MKTileOverlayPath) -> MKTileOverlayPath {
    let cappedZoom = min(max(path.z, Self.sourceMinimumZoom), Self.sourceMaximumZoom)
    let sourceZoom = cappedZoom.isMultiple(of: 2) ? cappedZoom : cappedZoom - 1
    guard sourceZoom != path.z else { return path }
    let shift = path.z - sourceZoom
    return MKTileOverlayPath(
      x: path.x >> shift,
      y: path.y >> shift,
      z: sourceZoom,
      contentScaleFactor: path.contentScaleFactor
    )
  }

  private func sourcePaths(for path: MKTileOverlayPath) -> [MKTileOverlayPath] {
    let primary = sourcePath(for: path)
    guard primary.z > Self.sourceMinimumZoom else { return [primary] }
    return stride(
      from: primary.z,
      through: Self.sourceMinimumZoom,
      by: -2
    ).map { zoom in
      let shift = path.z - zoom
      return MKTileOverlayPath(
        x: path.x >> shift,
        y: path.y >> shift,
        z: zoom,
        contentScaleFactor: path.contentScaleFactor
      )
    }
  }

  private func reportLoadedTileIfNeeded(key: String) {
    var debounce: DispatchWorkItem?
    var debounceDelay: TimeInterval = 0.72
    var fallback: DispatchWorkItem?
    callbackLock.lock()
    if !didReportTilesReady {
      loadedTileKeys.insert(key)
      readinessDebounceWorkItem?.cancel()
      readinessDebounceWorkItem = nil
      if loadedTileKeys.count >= 8 {
        debounceDelay = 0.32
        let work = DispatchWorkItem { [weak self] in
          self?.reportTilesReady()
        }
        readinessDebounceWorkItem = work
        debounce = work
      }
      if !didScheduleReadinessFallback {
        didScheduleReadinessFallback = true
        let work = DispatchWorkItem { [weak self] in
          self?.reportTilesReady()
        }
        readinessFallbackWorkItem = work
        fallback = work
      }
    }
    callbackLock.unlock()

    if let debounce {
      DispatchQueue.global(qos: .utility).asyncAfter(
        deadline: .now() + debounceDelay,
        execute: debounce
      )
    }
    if let fallback {
      // MapKit does not expose the number of visible tiles it intends to
      // request. Keep the previous timestamp underneath until tile requests
      // have been quiet for a short interval, with this deadline only as a
      // network-failure escape hatch. Removing it after an arbitrary eight
      // tiles left rectangular holes during a pan or zoom.
      DispatchQueue.global(qos: .utility).asyncAfter(
        deadline: .now() + 3.0,
        execute: fallback
      )
    }
  }

  private func reportTilesReady() {
    callbackLock.lock()
    guard !didReportTilesReady, !loadedTileKeys.isEmpty else {
      callbackLock.unlock()
      return
    }
    didReportTilesReady = true
    readinessDebounceWorkItem?.cancel()
    readinessFallbackWorkItem?.cancel()
    readinessDebounceWorkItem = nil
    readinessFallbackWorkItem = nil
    let callback = onTilesReady
    onTilesReady = nil
    callbackLock.unlock()
    guard let callback else { return }
    DispatchQueue.main.async(execute: callback)
  }
}

/// Produces high-zoom radar children from the real z10 parent. MapKit is not
/// guaranteed to stretch a compact 8x8 PNG to its advertised 256-point tile;
/// on some zoom transitions it treats that payload as an incomplete tile and
/// briefly removes the rain layer. Always return a standards-sized tile while
/// keeping decoding and scaling on the bounded utility queue.
private final class RadarDerivedTileLoader: @unchecked Sendable {
  typealias Completion = (Result<Data, Error>) -> Void

  private final class ImageBox {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
  }

  private let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "ExtremeWeather.RadarDerivedTiles"
    queue.qualityOfService = .utility
    queue.maxConcurrentOperationCount = 2
    return queue
  }()
  private let decodedCache: NSCache<NSString, ImageBox> = {
    let cache = NSCache<NSString, ImageBox>()
    cache.countLimit = 48
    cache.totalCostLimit = 24 * 1_024 * 1_024
    return cache
  }()
  private let lock = NSLock()
  private var inFlight: [String: [Completion]] = [:]

  func load(
    sourceData: Data,
    sourceKey: String,
    path: MKTileOverlayPath,
    sourceZoom: Int,
    resultKey: String,
    completion: @escaping Completion
  ) {
    lock.lock()
    if inFlight[resultKey] != nil {
      inFlight[resultKey, default: []].append(completion)
      lock.unlock()
      return
    }
    inFlight[resultKey] = [completion]
    lock.unlock()

    queue.addOperation { [weak self] in
      guard let self else { return }
      let derived = Result {
        try self.makeTile(
          sourceData: sourceData,
          sourceKey: sourceKey,
          path: path,
          sourceZoom: sourceZoom
        )
      }
      self.finish(resultKey: resultKey, result: derived)
    }
  }

  private func makeTile(
    sourceData: Data,
    sourceKey: String,
    path: MKTileOverlayPath,
    sourceZoom: Int
  ) throws -> Data {
    let cacheKey = sourceKey as NSString
    let sourceImage: CGImage
    if let cached = decodedCache.object(forKey: cacheKey) {
      sourceImage = cached.image
    } else {
      guard let source = CGImageSourceCreateWithData(sourceData as CFData, nil),
            let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw RadarTileLoadError.invalidPNG
      }
      sourceImage = decoded
      decodedCache.setObject(
        ImageBox(decoded),
        forKey: cacheKey,
        cost: decoded.bytesPerRow * decoded.height
      )
    }

    let delta = path.z - sourceZoom
    guard delta > 0, delta <= 18 else {
      throw RadarTileLoadError.derivedTileFailed
    }
    let factor = 1 << delta
    let childX = ((path.x % factor) + factor) % factor
    let childY = ((path.y % factor) + factor) % factor
    // Up to z18 each child owns one or more real source pixels. At z19+
    // several MapKit children necessarily represent the same final JMA
    // source pixel; repeating that pixel is preferable to dropping the whole
    // radar layer at close range.
    let cropWidth = max(1, sourceImage.width / factor)
    let cropHeight = max(1, sourceImage.height / factor)
    let cropX = min(sourceImage.width - cropWidth, childX * sourceImage.width / factor)
    let cropY = min(sourceImage.height - cropHeight, childY * sourceImage.height / factor)
    // Include one neighbouring source pixel on every available edge. The
    // extra sample is drawn just outside the child tile and gives Core
    // Graphics a matching interpolation sample on both sides of a derived
    // boundary. It does not join separate meteorological cells; it only
    // removes hairline seams introduced while magnifying the JMA pyramid.
    let sampleX = max(cropX - 1, 0)
    let sampleY = max(cropY - 1, 0)
    let sampleMaxX = min(cropX + cropWidth + 1, sourceImage.width)
    let sampleMaxY = min(cropY + cropHeight + 1, sourceImage.height)
    let sampleWidth = sampleMaxX - sampleX
    let sampleHeight = sampleMaxY - sampleY
    guard cropWidth > 0, cropHeight > 0,
          let cropped = sourceImage.cropping(to: CGRect(
            x: sampleX,
            y: sampleY,
            width: sampleWidth,
            height: sampleHeight
          )) else {
      throw RadarTileLoadError.derivedTileFailed
    }

    let outputSize = 256
    guard let context = CGContext(
      data: nil,
      width: outputSize,
      height: outputSize,
      bitsPerComponent: 8,
      bytesPerRow: outputSize * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      throw RadarTileLoadError.derivedTileFailed
    }
    context.interpolationQuality = .low
    // `CGImage.cropping(to:)` and this bitmap context already preserve the
    // PNG's top-to-bottom row order. Flipping the context here inverted every
    // odd/high-zoom child relative to the real even-zoom JMA pyramid, making
    // the rain field jump north/south as the user pinched the map.
    let scaleX = CGFloat(outputSize) / CGFloat(cropWidth)
    let scaleY = CGFloat(outputSize) / CGFloat(cropHeight)
    context.draw(cropped, in: CGRect(
      x: -CGFloat(cropX - sampleX) * scaleX,
      y: -CGFloat(cropY - sampleY) * scaleY,
      width: CGFloat(sampleWidth) * scaleX,
      height: CGFloat(sampleHeight) * scaleY
    ))
    guard let scaled = context.makeImage() else {
      throw RadarTileLoadError.derivedTileFailed
    }

    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      output,
      UTType.png.identifier as CFString,
      1,
      nil
    ) else {
      throw RadarTileLoadError.derivedTileFailed
    }
    CGImageDestinationAddImage(destination, scaled, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw RadarTileLoadError.derivedTileFailed
    }
    return output as Data
  }

  private func finish(resultKey: String, result: Result<Data, Error>) {
    lock.lock()
    let completions = inFlight.removeValue(forKey: resultKey) ?? []
    lock.unlock()
    for completion in completions {
      completion(result)
    }
  }
}

private final class RadarSourceTileLoader: @unchecked Sendable {
  typealias Completion = (Result<Data, Error>) -> Void

  private let session: URLSession
  private let lock = NSLock()
  private var inFlight: [URL: [Completion]] = [:]

  init(session: URLSession) {
    self.session = session
  }

  func load(url: URL, completion: @escaping Completion) {
    lock.lock()
    if inFlight[url] != nil {
      inFlight[url, default: []].append(completion)
      lock.unlock()
      return
    }
    inFlight[url] = [completion]
    lock.unlock()
    request(url: url, attempt: 0)
  }

  private func request(url: URL, attempt: Int) {
    var request = URLRequest(url: url)
    request.timeoutInterval = 12
    request.cachePolicy = .returnCacheDataElseLoad
    request.setValue("image/png", forHTTPHeaderField: "Accept")
    request.setValue("ExtremeWeather-iOS/1.0", forHTTPHeaderField: "User-Agent")

    session.dataTask(with: request) { [weak self] data, response, error in
      guard let self else { return }
      let status = (response as? HTTPURLResponse)?.statusCode
      let shouldRetry = attempt < 2 && Self.isRetryable(error: error, status: status)
      if shouldRetry {
        let delay = 0.25 * pow(2, Double(attempt))
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
          self?.request(url: url, attempt: attempt + 1)
        }
        return
      }

      let tileResult: Result<Data, Error>
      if let error {
        tileResult = .failure(error)
      } else if let status, !(200..<300).contains(status) {
        tileResult = .failure(RadarTileLoadError.httpStatus(status))
      } else if let data, Self.isPNG(data) {
        tileResult = .success(data)
      } else {
        tileResult = .failure(RadarTileLoadError.invalidPNG)
      }
      self.finish(url: url, result: tileResult)
    }.resume()
  }

  private func finish(url: URL, result: Result<Data, Error>) {
    lock.lock()
    let callbacks = inFlight.removeValue(forKey: url) ?? []
    lock.unlock()
    for callback in callbacks {
      callback(result)
    }
  }

  private static func isRetryable(error: Error?, status: Int?) -> Bool {
    if let status {
      return status == 408 || status == 429 || (500...599).contains(status)
    }
    guard let urlError = error as? URLError else { return error != nil }
    return switch urlError.code {
    case .timedOut, .networkConnectionLost, .cannotConnectToHost,
         .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet:
      true
    default:
      false
    }
  }

  private static func isPNG(_ data: Data) -> Bool {
    data.count >= 8
      && data[0] == 0x89
      && data[1] == 0x50
      && data[2] == 0x4E
      && data[3] == 0x47
      && data[4] == 0x0D
      && data[5] == 0x0A
      && data[6] == 0x1A
      && data[7] == 0x0A
  }
}

private enum RadarTileLoadError: LocalizedError {
  case httpStatus(Int)
  case invalidPNG
  case derivedTileFailed

  var errorDescription: String? {
    switch self {
    case .httpStatus(let status):
      "気象庁降水タイルの取得に失敗しました。HTTP \(status)"
    case .invalidPNG:
      "気象庁降水タイルがPNG画像ではありません。"
    case .derivedTileFailed:
      "気象庁降水タイルの高倍率表示を作成できませんでした。"
    }
  }
}

struct RadarFrame: Identifiable, Hashable, Sendable {
  var basetime: String
  var validtime: String
  var latestObservationTime: String

  var id: String { tileID }
  var tileID: String { "\(basetime)-\(validtime)" }

  var isForecast: Bool {
    validtime > latestObservationTime
  }

  var displayTime: String {
    guard let date = Self.parseDate(from: validtime) else {
      return "--:--"
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "H:mm"
    return formatter.string(from: date)
  }

  var leadText: String {
    guard let valid = Self.parseDate(from: validtime),
          let latest = Self.parseDate(from: latestObservationTime) else {
      return "+--"
    }
    let minutes = Int(valid.timeIntervalSince(latest).rounded() / 60)
    if minutes == 0 {
      return "実況"
    }
    return minutes > 0 ? "+\(minutes)分" : "\(minutes)分"
  }

  func tileURL(z: Int, x: Int, y: Int) -> URL {
    URL(string: "https://www.jma.go.jp/bosai/jmatile/data/nowc/\(basetime)/none/\(validtime)/surf/hrpns/\(z)/\(x)/\(y).png")!
  }

  static func parseDate(from value: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMddHHmmss"
    return formatter.date(from: value)
  }

  var date: Date? {
    Self.parseDate(from: validtime)
  }

  var latestObservationDate: Date? {
    Self.parseDate(from: latestObservationTime)
  }
}

private struct JMANowcastTileClient {
  var fetchFrames: @Sendable () async throws -> [RadarFrame]

  static let live = JMANowcastTileClient {
    async let observedRows = fetchTargetTimes(fileName: "targetTimes_N1.json")
    async let forecastRows = fetchTargetTimes(fileName: "targetTimes_N2.json")
    let observed = try await observedRows
    let forecast = try await forecastRows
    guard let latestObservationTime = observed.first?.basetime ?? forecast.first?.basetime else {
      throw JMANowcastTileError.empty
    }
    var seen = Set<String>()
    return (observed + forecast)
      .filter { $0.elements.contains("hrpns") }
      .filter { row in
        let key = "\(row.basetime)-\(row.validtime)"
        guard !seen.contains(key) else {
          return false
        }
        seen.insert(key)
        return true
      }
      .sorted { $0.validtime < $1.validtime }
      .map {
        RadarFrame(
          basetime: $0.basetime,
          validtime: $0.validtime,
          latestObservationTime: latestObservationTime
        )
      }
  }

  private static func fetchTargetTimes(fileName: String) async throws -> [JMANowcastTargetTime] {
    let request = URLRequest(
      url: URL(string: "https://www.jma.go.jp/bosai/jmatile/data/nowc/\(fileName)")!,
      cachePolicy: .reloadRevalidatingCacheData,
      timeoutInterval: 20
    )
    let (data, response) = try await URLSession.shared.data(for: request)
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw JMANowcastTileError.badStatus(httpResponse.statusCode)
    }
    return try JSONDecoder().decode([JMANowcastTargetTime].self, from: data)
  }
}

private struct JMANowcastTargetTime: Decodable {
  var basetime: String
  var validtime: String
  var elements: [String]
}

private enum JMANowcastTileError: LocalizedError {
  case badStatus(Int)
  case empty

  var errorDescription: String? {
    switch self {
    case .badStatus(let status):
      return "JMA降水タイル時刻の取得に失敗しました。HTTP \(status)"
    case .empty:
      return "JMA降水タイル時刻が空でした。"
    }
  }
}

struct RegionalJMANowcastObservation: Equatable, Sendable {
  let validTime: Date
  let width: Int
  let height: Int
  let latitudeFirst: Double
  let longitudeFirst: Double
  let latitudeIncrement: Double
  let longitudeIncrement: Double
  let rainSignal: [Float]
  let sourceURL: URL
  let sourceFrame: RadarFrame

  func latitude(forRow row: Int) -> Double {
    latitudeFirst - latitudeIncrement * Double(row)
  }

  func longitude(forColumn column: Int) -> Double {
    longitudeFirst + longitudeIncrement * Double(column)
  }

  func signal(latitude: Double, longitude: Double) -> Float? {
    guard width > 1,
          height > 1,
          rainSignal.count == width * height,
          latitudeIncrement > 0,
          longitudeIncrement > 0 else {
      return nil
    }
    let rowPosition = (latitudeFirst - latitude) / latitudeIncrement
    let columnPosition = (longitude - longitudeFirst) / longitudeIncrement
    guard rowPosition >= 0,
          rowPosition <= Double(height - 1),
          columnPosition >= 0,
          columnPosition <= Double(width - 1) else {
      return nil
    }
    let row = min(max(Int(rowPosition.rounded()), 0), height - 1)
    let column = min(max(Int(columnPosition.rounded()), 0), width - 1)
    return rainSignal[row * width + column]
  }
}

enum RegionalJMANowcastObservationStore {
  private static let zoom = 6
  // The tile source itself contains kilometre-scale pixels even at z6. The old
  // 0.25-degree sampling grid discarded most of that information, so a narrow
  // Kanto rain band visible in the radar could vanish from Apple 3D. Sample the
  // same small set of source tiles at 0.0625 degrees instead; network cost stays
  // effectively unchanged while the shared 3D observation is four times finer
  // in each direction.
  private static let width = 401
  private static let height = 321
  private static let northLatitude = 48.0
  private static let westLongitude = 124.0
  private static let latitudeIncrement = 0.0625
  private static let longitudeIncrement = 0.0625

  private struct SampledTile: Sendable {
    let id: String
    let sampler: TileImageSampler
  }

  static func fetchLatest() async throws -> RegionalJMANowcastObservation {
    let frames = try await JMANowcastTileClient.live.fetchFrames()
    guard let frame = frames.last(where: { !$0.isForecast }),
          let validTime = frame.date else {
      throw JMANowcastTileError.empty
    }

    var requiredTiles: [String: WebMercatorTile] = [:]
    for row in 0..<height {
      let latitude = northLatitude - latitudeIncrement * Double(row)
      for column in 0..<width {
        let longitude = westLongitude + longitudeIncrement * Double(column)
        let tile = WebMercatorTile(
          coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
          zoom: zoom
        )
        requiredTiles["\(tile.x):\(tile.y)"] = tile
      }
    }

    let orderedTiles = requiredTiles.sorted { $0.key < $1.key }
    var samplers: [String: TileImageSampler] = [:]
    for batchStart in stride(from: 0, to: orderedTiles.count, by: 4) {
      try Task.checkCancellation()
      let batchEnd = min(batchStart + 4, orderedTiles.count)
      let batch = Array(orderedTiles[batchStart..<batchEnd])
      let values = await withTaskGroup(of: SampledTile?.self, returning: [SampledTile].self) { group in
        for (id, tile) in batch {
          group.addTask {
            guard !Task.isCancelled,
                  let sampler = try? await TileImageSampler.fetch(frame: frame, tile: tile) else {
              return nil
            }
            return SampledTile(id: id, sampler: sampler)
          }
        }
        var loaded: [SampledTile] = []
        for await value in group {
          if let value { loaded.append(value) }
        }
        return loaded
      }
      for value in values {
        samplers[value.id] = value.sampler
      }
    }
    guard samplers.count >= max(4, requiredTiles.count / 3) else {
      throw JMANowcastTileError.empty
    }

    var signals = [Float](repeating: 0, count: width * height)
    for row in 0..<height {
      let latitude = northLatitude - latitudeIncrement * Double(row)
      for column in 0..<width {
        let longitude = westLongitude + longitudeIncrement * Double(column)
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let tile = WebMercatorTile(coordinate: coordinate, zoom: zoom)
        guard let sampler = samplers["\(tile.x):\(tile.y)"] else { continue }
        let point = tile.pixelPoint(for: coordinate)
        signals[row * width + column] = Float(sampler.rainIntensityAt(
          x: min(max(Int(point.x.rounded()), 0), sampler.width - 1),
          y: min(max(Int(point.y.rounded()), 0), sampler.height - 1)
        ))
      }
    }

    return RegionalJMANowcastObservation(
      validTime: validTime,
      width: width,
      height: height,
      latitudeFirst: northLatitude,
      longitudeFirst: westLongitude,
      latitudeIncrement: latitudeIncrement,
      longitudeIncrement: longitudeIncrement,
      rainSignal: signals,
      sourceURL: URL(string: "https://www.jma.go.jp/bosai/rain/")!,
      sourceFrame: frame
    )
  }
}

private enum RadarViewport {
  static let initialRegion = MKCoordinateRegion(
    center: CLLocationCoordinate2D(latitude: 34.9, longitude: 135.7),
    span: MKCoordinateSpan(latitudeDelta: 4.0, longitudeDelta: 5.0)
  )
}

private enum RadarLinks {
  static let jmaNowcast = URL(string: "https://www.jma.go.jp/bosai/nowc/")!
}

private extension Array where Element == RadarFrame {
  var latestObservationIndex: Int {
    guard let index = lastIndex(where: { !$0.isForecast }) else {
      return Swift.max(count - 1, 0)
    }
    return index
  }

  func frameClosest(toLeadMinutes targetMinutes: Int) -> RadarFrame? {
    guard let latestObservationTime = first?.latestObservationTime,
          let latest = RadarFrame.parseDate(from: latestObservationTime) else {
      return nil
    }
    return self.min { left, right in
      abs(left.leadMinutes(from: latest) - targetMinutes) < abs(right.leadMinutes(from: latest) - targetMinutes)
    }
  }
}

private extension RadarFrame {
  func leadMinutes(from latest: Date) -> Int {
    guard let date else {
      return .max
    }
    return Int(date.timeIntervalSince(latest).rounded() / 60)
  }
}

private final class RadarLocationStore: NSObject, ObservableObject, CLLocationManagerDelegate {
  @Published var currentLocation: CLLocation?
  @Published var state: RadarLocationState = .notRequested
  @Published var centerRequestID = 0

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
    guard let location = locations.last else {
      return
    }
    currentLocation = location
    centerRequestID += 1
    state = .available(accuracy: location.horizontalAccuracy)
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    state = .failed(error.localizedDescription)
  }
}

private enum RadarLocationState: Equatable {
  case notRequested
  case requesting
  case locating
  case available(accuracy: CLLocationAccuracy)
  case denied
  case failed(String)

  var title: String {
    switch self {
    case .notRequested: "現在地"
    case .requesting: "許可確認"
    case .locating: "測位中"
    case .available: "現在地表示中"
    case .denied: "位置情報オフ"
    case .failed: "測位失敗"
    }
  }

  var systemImage: String {
    switch self {
    case .available: "location.fill"
    case .requesting, .locating: "location.circle"
    case .denied, .failed: "location.slash"
    case .notRequested: "location"
    }
  }

  var tint: Color {
    switch self {
    case .available: .blue
    case .requesting, .locating: .orange
    case .denied, .failed: .red
    case .notRequested: .primary
    }
  }
}

private enum RainApproachRisk: Equatable {
  case waiting
  case needsLocation
  case checking
  case low(probability: Int)
  case moderate(probability: Int, distanceKilometers: Double, kind: RainThreatKind)
  case high(probability: Int, distanceKilometers: Double, kind: RainThreatKind)
  case failed(String)

  var title: String {
    switch self {
    case .waiting: "10分先 推定待ち"
    case .needsLocation: "現在地未取得"
    case .checking: "10分先 確認中"
    case .low(let probability): "接近確率 低 \(probability)%"
    case .moderate(let probability, _, _): "接近確率 中 \(probability)%"
    case .high(let probability, _, _): "接近確率 高 \(probability)%"
    case .failed: "推定要確認"
    }
  }

  var detail: String {
    switch self {
    case .waiting: "JMA更新待ち"
    case .needsLocation: "照準ボタンで測位"
    case .checking: "周辺タイル解析"
    case .low: "10分先 低"
    case .moderate(_, let distance, let kind): String(format: "10分先 %@ %.0fkm圏内", kind.shortLabel, distance)
    case .high(_, let distance, let kind): String(format: "10分先 %@ %.0fkm圏内", kind.shortLabel, distance)
    case .failed: "取得失敗"
    }
  }

  var systemImage: String {
    switch self {
    case .waiting, .checking: "clock"
    case .needsLocation: "location"
    case .low: "checkmark.circle"
    case .moderate: "cloud.heavyrain"
    case .high: "cloud.bolt.rain.fill"
    case .failed: "exclamationmark.triangle"
    }
  }

  var tint: Color {
    switch self {
    case .waiting, .needsLocation, .checking: .secondary
    case .low: .green
    case .moderate: .orange
    case .high: .red
    case .failed: .red
    }
  }

  var shouldNotify: Bool {
    switch self {
    case .moderate(let probability, _, _):
      return probability >= 55
    case .high(let probability, _, _):
      return probability >= 70
    default:
      return false
    }
  }

  var notificationTitle: String {
    switch self {
    case .high(_, _, let kind): "\(kind.notificationLabel)接近の可能性"
    case .moderate(_, _, let kind): "\(kind.notificationLabel)接近の可能性"
    default: "雨雲接近"
    }
  }

  var notificationBody: String {
    switch self {
    case .moderate(let probability, let distance, let kind):
      return String(format: "JMAナウキャスト10分先で現在地 %.0fkm圏内に%@。接近確率 中 %d%%。", distance, kind.bodyLabel, probability)
    case .high(let probability, let distance, let kind):
      return String(format: "JMAナウキャスト10分先で現在地 %.0fkm圏内に%@。接近確率 高 %d%%。", distance, kind.bodyLabel, probability)
    default:
      return "JMAナウキャストで現在地周辺の雨雲接近を検知しました。"
    }
  }
}

private enum RainThreatKind: Equatable {
  case strongRain
  case heavyRain
  case thunderstormLikeRain

  init(intensity: Double) {
    if intensity >= 0.9 {
      self = .thunderstormLikeRain
    } else if intensity >= 0.68 {
      self = .heavyRain
    } else {
      self = .strongRain
    }
  }

  var shortLabel: String {
    switch self {
    case .strongRain: "強雨"
    case .heavyRain: "豪雨"
    case .thunderstormLikeRain: "雷雨相当"
    }
  }

  var notificationLabel: String {
    switch self {
    case .strongRain: "強雨"
    case .heavyRain: "豪雨"
    case .thunderstormLikeRain: "雷雨相当の強雨"
    }
  }

  var bodyLabel: String {
    switch self {
    case .strongRain: "強い雨域"
    case .heavyRain: "豪雨級の雨域"
    case .thunderstormLikeRain: "雷雨相当の強い雨域"
    }
  }
}

private struct RainApproachAnalyzer {
  var evaluate: @Sendable (RadarFrame, CLLocation) async throws -> RainApproachRisk

  static let live = RainApproachAnalyzer { frame, location in
    let zoom = 10
    let coordinate = location.coordinate
    let centerTile = WebMercatorTile(coordinate: coordinate, zoom: zoom)
    let radiusKilometers = 25.0
    let radiusPixels = WebMercatorTile.pixelDistance(kilometers: radiusKilometers, latitude: coordinate.latitude, zoom: zoom)
    let sample = try await strongestSample(
      frame: frame,
      centerTile: centerTile,
      coordinate: coordinate,
      radiusPixels: radiusPixels
    )
    let distance = WebMercatorTile.distanceKilometers(
      pixelDistance: sample.distancePixels,
      latitude: coordinate.latitude,
      zoom: zoom
    )
    let probability = RainApproachAnalyzer.probability(for: sample.intensity, distanceKilometers: distance)
    let kind = RainThreatKind(intensity: sample.intensity)
    if sample.intensity >= 0.68 && probability >= 70 {
      return .high(probability: probability, distanceKilometers: distance, kind: kind)
    }
    if sample.intensity >= 0.48 && probability >= 45 {
      return .moderate(probability: probability, distanceKilometers: distance, kind: kind)
    }
    return .low(probability: probability)
  }

  private static func strongestSample(
    frame: RadarFrame,
    centerTile: WebMercatorTile,
    coordinate: CLLocationCoordinate2D,
    radiusPixels: Int
  ) async throws -> RainPixelSample {
    var best = RainPixelSample(intensity: 0, distancePixels: Double(radiusPixels))
    var firstError: Error?
    for dy in -1...1 {
      for dx in -1...1 {
        let tile = centerTile.offsetBy(dx: dx, dy: dy)
        do {
          let tileData = try await TileImageSampler.fetch(frame: frame, tile: tile)
          let centerPixel = tile.pixelPoint(for: coordinate)
          let sample = tileData.strongestSample(near: centerPixel, radiusPixels: radiusPixels)
          if sample.score(radiusPixels: radiusPixels) > best.score(radiusPixels: radiusPixels) {
            best = sample
          }
        } catch {
          firstError = firstError ?? error
        }
      }
    }
    if best.intensity == 0, let firstError {
      throw firstError
    }
    return best
  }

  private static func probability(for intensity: Double, distanceKilometers: Double) -> Int {
    let distanceFactor = max(0.0, 1.0 - distanceKilometers / 25.0)
    let probability = (intensity * 0.72 + distanceFactor * 0.28) * 100.0
    return min(max(Int(probability.rounded()), 0), 95)
  }
}

private struct TileImageSampler: Sendable {
  var width: Int
  var height: Int
  var pixels: [UInt8]

  static func fetch(frame: RadarFrame, tile: WebMercatorTile) async throws -> TileImageSampler {
    var request = URLRequest(
      url: frame.tileURL(z: tile.zoom, x: tile.x, y: tile.y),
      cachePolicy: .returnCacheDataElseLoad,
      timeoutInterval: 12
    )
    request.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw JMANowcastTileError.badStatus(httpResponse.statusCode)
    }
    guard let image = UIImage(data: data),
          let cgImage = image.cgImage else {
      throw JMANowcastTileError.empty
    }
    let width = cgImage.width
    let height = cgImage.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
      data: &pixels,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      throw JMANowcastTileError.empty
    }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return TileImageSampler(width: width, height: height, pixels: pixels)
  }

  func strongestSample(near center: CGPoint, radiusPixels: Int) -> RainPixelSample {
    let centerX = Int(center.x.rounded())
    let centerY = Int(center.y.rounded())
    let minX = max(centerX - radiusPixels, 0)
    let maxX = min(centerX + radiusPixels, width - 1)
    let minY = max(centerY - radiusPixels, 0)
    let maxY = min(centerY + radiusPixels, height - 1)
    guard minX <= maxX, minY <= maxY else {
      return RainPixelSample(intensity: 0, distancePixels: Double(radiusPixels))
    }
    var best = RainPixelSample(intensity: 0, distancePixels: Double(radiusPixels))

    var y = minY
    while y <= maxY {
      var x = minX
      while x <= maxX {
        let distance = hypot(Double(x - centerX), Double(y - centerY))
        if distance <= Double(radiusPixels) {
          let intensity = rainIntensityAt(x: x, y: y)
          let candidate = RainPixelSample(intensity: intensity, distancePixels: distance)
          if candidate.score(radiusPixels: radiusPixels) > best.score(radiusPixels: radiusPixels) {
            best = candidate
          }
        }
        x += 2
      }
      y += 2
    }
    return best
  }

  func rainIntensityAt(x: Int, y: Int) -> Double {
    let index = (y * width + x) * 4
    guard pixels.indices.contains(index + 3), pixels[index + 3] > 12 else {
      return 0
    }
    let red = Double(pixels[index]) / 255.0
    let green = Double(pixels[index + 1]) / 255.0
    let blue = Double(pixels[index + 2]) / 255.0
    let brightness = max(red, green, blue)
    let saturation = brightness - min(red, green, blue)
    if saturation < 0.08 || brightness < 0.18 {
      return 0
    }
    if red > 0.55 && blue > 0.45 && green < 0.55 {
      return 0.95
    }
    if red > 0.78 && green < 0.62 {
      return 0.82
    }
    if red > 0.68 && green > 0.45 {
      return 0.66
    }
    if green > 0.55 && red < 0.72 {
      return 0.46
    }
    if blue > 0.55 && red < 0.45 {
      return 0.22
    }
    return min(max(brightness * saturation, 0), 0.55)
  }
}

private struct RainPixelSample {
  var intensity: Double
  var distancePixels: Double

  func score(radiusPixels: Int) -> Double {
    intensity * (1.0 - min(distancePixels / Double(radiusPixels), 0.92) * 0.38)
  }
}

private struct WebMercatorTile: Sendable {
  var zoom: Int
  var x: Int
  var y: Int

  init(coordinate: CLLocationCoordinate2D, zoom: Int) {
    self.zoom = zoom
    let scale = pow(2.0, Double(zoom))
    let latRadians = coordinate.latitude * .pi / 180
    let tileX = (coordinate.longitude + 180.0) / 360.0 * scale
    let tileY = (1.0 - log(tan(latRadians) + 1.0 / cos(latRadians)) / .pi) / 2.0 * scale
    x = Int(floor(tileX))
    y = Int(floor(tileY))
  }

  private init(zoom: Int, x: Int, y: Int) {
    self.zoom = zoom
    self.x = x
    self.y = y
  }

  func offsetBy(dx: Int, dy: Int) -> WebMercatorTile {
    WebMercatorTile(zoom: zoom, x: x + dx, y: y + dy)
  }

  func pixelPoint(for coordinate: CLLocationCoordinate2D) -> CGPoint {
    let scale = pow(2.0, Double(zoom))
    let latRadians = coordinate.latitude * .pi / 180
    let worldX = (coordinate.longitude + 180.0) / 360.0 * scale * 256.0
    let worldY = (1.0 - log(tan(latRadians) + 1.0 / cos(latRadians)) / .pi) / 2.0 * scale * 256.0
    return CGPoint(x: worldX - Double(x * 256), y: worldY - Double(y * 256))
  }

  static func distanceKilometers(pixelDistance: Double, latitude: CLLocationDegrees, zoom: Int) -> Double {
    let metersPerPixel = 156543.03392 * cos(latitude * .pi / 180.0) / pow(2.0, Double(zoom))
    return pixelDistance * metersPerPixel / 1_000.0
  }

  static func pixelDistance(kilometers: Double, latitude: CLLocationDegrees, zoom: Int) -> Int {
    let metersPerPixel = 156543.03392 * cos(latitude * .pi / 180.0) / pow(2.0, Double(zoom))
    return max(1, Int((kilometers * 1_000.0 / metersPerPixel).rounded()))
  }
}

#Preview {
  NavigationStack {
    XBandRadarView()
  }
}
