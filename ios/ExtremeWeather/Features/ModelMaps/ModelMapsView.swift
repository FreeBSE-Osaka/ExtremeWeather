import MapKit
import SwiftUI

struct ModelMapsView: View {
  @Environment(\.weatherAPIClient) private var api
  @AppStorage("selectedStormID") private var selectedStormID = ""
  @State private var sources: [WeatherDataSource] = []
  @State private var tracks: [ForecastTrack] = []
  @State private var hiddenPresetIDs: Set<String> = []
  @State private var fetchPhases: [String: ModelFetchPhase] = [:]
  @State private var selectedTrackPoint: SelectedTrackPoint?
  @State private var phase: LoadingPhase = .loading
  @State private var mapPosition = MapCameraPosition.region(
    MKCoordinateRegion(
      center: CLLocationCoordinate2D(latitude: 22.0, longitude: 140.0),
      span: MKCoordinateSpan(latitudeDelta: 36.0, longitudeDelta: 82.0)
    )
  )

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          SectionBlock {
            VStack(alignment: .leading, spacing: 10) {
              Label("モデル進路", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.headline)
              Text("公式情報、各種モデル、衛星画像をアプリが直接取得して表示します。")
                .font(.subheadline)
                .foregroundStyle(.secondary)

              HStack(spacing: 8) {
                Button {
                  jump(to: ModelMapsAnchor.map, proxy: proxy)
                } label: {
                  Label("マップへ", systemImage: "map")
                }
                .buttonStyle(.borderedProminent)

                Button {
                  jump(to: ModelMapsAnchor.models, proxy: proxy)
                } label: {
                  Label("モデル一覧", systemImage: "list.bullet")
                }
                .buttonStyle(.bordered)
              }
              .font(.caption.weight(.semibold))
            }
          }

          Color.clear
            .frame(height: 1)
            .id(ModelMapsAnchor.models.rawValue)

          SectionBlock(title: "モデル自動取得・参照") {
            VStack(spacing: 10) {
              ForEach(ModelGuidancePreset.corePresets) { preset in
                ModelGuidancePresetRow(
                  preset: preset,
                  trackCount: trackCount(for: preset),
                  isVisible: !hiddenPresetIDs.contains(preset.id),
                  isInitialLoading: phase == .loading,
                  fetchPhase: fetchPhases[preset.id] ?? .idle,
                  fetchTracks: {
                    fetchPreset(preset)
                  },
                  toggleVisibility: {
                    togglePresetVisibility(preset)
                  }
                )
                .padding(10)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
              }
            }
          }

          Color.clear
            .frame(height: 1)
            .id(ModelMapsAnchor.map.rawValue)

          SectionBlock(title: "進路マップ") {
            VStack(alignment: .leading, spacing: 10) {
              HStack(spacing: 8) {
                Button {
                  jump(to: ModelMapsAnchor.models, proxy: proxy)
                } label: {
                  Label("モデル一覧へ", systemImage: "list.bullet")
                }
                .buttonStyle(.bordered)

                Spacer()
              }
              .font(.caption.weight(.semibold))

              ForecastTrackMap(
                position: $mapPosition,
                tracks: visibleTracks,
                selectedStormID: $selectedStormID,
                selectedTrackPoint: $selectedTrackPoint
              )
                .frame(height: 360)
                .clipShape(RoundedRectangle(cornerRadius: 8))
              TrackLegend(
                tracks: visibleTracks,
                selectedStormID: $selectedStormID,
                selectedTrackPoint: $selectedTrackPoint
              )
            }
          }

          switch phase {
          case .loading:
            SectionBlock {
              ProgressView()
                .frame(maxWidth: .infinity, alignment: .center)
            }
          case .failed(let message):
            SectionBlock {
              ContentUnavailableView("Unable to Load Sources", systemImage: "exclamationmark.triangle", description: Text(message))
            }
          case .loaded:
            ForEach(SourceFamily.allCases, id: \.self) { family in
              let familySources = sources.filter { $0.family == family }
              if !familySources.isEmpty {
                SectionBlock(title: family.title) {
                  VStack(spacing: 10) {
                    ForEach(familySources) { source in
                      SourceRow(source: source)
                    }
                  }
                }
              }
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
      }
      .background(Color(.systemGroupedBackground))
      .navigationTitle("進路")
      .task {
        await loadSources()
      }
      .onChange(of: selectedStormID) {
        focusSelectedTrackIfAvailable()
      }
    }
  }

  private func jump(to anchor: ModelMapsAnchor, proxy: ScrollViewProxy) {
    withAnimation(.snappy) {
      proxy.scrollTo(anchor.rawValue, anchor: .top)
    }
  }

  private func loadSources() async {
    phase = .loading
    do {
      sources = try await api.fetchDataSources()
      tracks = try await api.fetchForecastTracks()
      focusSelectedTrackIfAvailable()
      phase = .loaded
    } catch {
      phase = .failed(error.localizedDescription)
    }
  }

  private func focusSelectedTrackIfAvailable() {
    guard !selectedStormID.isEmpty,
          let track = visibleTracks.first(where: { $0.matches(stormID: selectedStormID) }),
          let firstPoint = track.points.first else {
      return
    }
    mapPosition = .region(
      MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: firstPoint.latitude, longitude: firstPoint.longitude),
        span: MKCoordinateSpan(latitudeDelta: 18, longitudeDelta: 30)
      )
    )
  }

  private func trackCount(for preset: ModelGuidancePreset) -> Int {
    tracks.filter { track in
      track.matches(preset: preset)
    }.count
  }

  private var visibleTracks: [ForecastTrack] {
    tracks.filter { track in
      guard let preset = ModelGuidancePreset.corePresets.first(where: { track.matches(preset: $0) }) else {
        return true
      }
      return !hiddenPresetIDs.contains(preset.id)
    }
  }

  private func togglePresetVisibility(_ preset: ModelGuidancePreset) {
    guard trackCount(for: preset) > 0 else {
      return
    }

    if hiddenPresetIDs.contains(preset.id) {
      hiddenPresetIDs.remove(preset.id)
    } else {
      hiddenPresetIDs.insert(preset.id)
    }
    selectedTrackPoint = nil
  }

  private func fetchPreset(_ preset: ModelGuidancePreset) {
    guard fetchPhases[preset.id] != .loading else {
      return
    }
    fetchPhases[preset.id] = .loading

    Task {
      do {
        let fetchedTracks = try await api.fetchForecastTracksForPreset(preset.id)
        await MainActor.run {
          tracks.removeAll { $0.matches(preset: preset) }
          tracks.append(contentsOf: fetchedTracks)
          hiddenPresetIDs.remove(preset.id)
          fetchPhases[preset.id] = .success("\(fetchedTracks.count)本取得しました")
          try? ForecastTrackStore.live.saveCachedTracks(tracks)
          focusSelectedTrackIfAvailable()
        }
      } catch {
        await MainActor.run {
          fetchPhases[preset.id] = .failed(error.localizedDescription)
        }
      }
    }
  }
}

private struct SelectedTrackPoint: Identifiable, Equatable {
  var id: String
  var trackName: String
  var modelShortCode: String
  var familyTitle: String
  var guidanceRoleText: String
  var source: String
  var runLabel: String?
  var pointLabel: String
  var latitude: Double
  var longitude: Double
  var updatedAt: Date?

  init(track: ForecastTrack, point: ForecastTrackPoint) {
    id = "\(track.id)-\(point.id)"
    trackName = track.name
    modelShortCode = track.modelShortCode
    familyTitle = track.family.title
    guidanceRoleText = track.guidanceRoleText
    source = track.source
    runLabel = track.runLabel
    pointLabel = point.label
    latitude = point.latitude
    longitude = point.longitude
    updatedAt = track.updatedAt
  }

  var coordinateText: String {
    String(format: "%.1f°N %.1f°E", latitude, longitude)
  }

  var updatedText: String? {
    guard let updatedAt else {
      return nil
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "M/d HH:mm"
    return formatter.string(from: updatedAt)
  }
}

private enum ModelMapsAnchor: String {
  case models
  case map
}

private struct SectionBlock<Content: View>: View {
  var title: String?
  @ViewBuilder var content: Content

  init(title: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let title {
        Text(title)
          .font(.headline)
      }
      content
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
  }
}

private enum ModelFetchPhase: Equatable {
  case idle
  case loading
  case success(String)
  case failed(String)

  var isLoading: Bool {
    self == .loading
  }

  var message: String? {
    switch self {
    case .idle, .loading:
      return nil
    case .success(let message), .failed(let message):
      return message
    }
  }

  var messageColor: Color {
    switch self {
    case .success:
      return .green
    case .failed:
      return .orange
    case .idle, .loading:
      return .secondary
    }
  }
}

private struct ForecastTrackMap: View {
  @Binding var position: MapCameraPosition
  var tracks: [ForecastTrack]
  @Binding var selectedStormID: String
  @Binding var selectedTrackPoint: SelectedTrackPoint?

  var body: some View {
    Map(position: $position) {
      ForEach(tracks) { track in
        if track.coordinates.count >= 2 {
          MapPolyline(coordinates: track.coordinates)
            .stroke(track.color, style: track.mapLineStyle(isSelected: track.matches(stormID: selectedStormID)))
        }

        if let labelCoordinate = track.labelCoordinate {
          Annotation(track.modelShortCode, coordinate: labelCoordinate) {
            Button {
              selectedStormID = track.stormSelectionID
              if let point = track.points[safe: track.points.count / 2] ?? track.points.first {
                selectedTrackPoint = SelectedTrackPoint(track: track, point: point)
              }
            } label: {
              TrackMapLabel(track: track, isSelected: track.matches(stormID: selectedStormID))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(track.modelDisplayName) \(track.guidanceRoleText)")
          }
        }

        ForEach(track.points) { point in
          Annotation(point.label, coordinate: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)) {
            Button {
              selectedStormID = track.stormSelectionID
              selectedTrackPoint = SelectedTrackPoint(track: track, point: point)
            } label: {
              Circle()
                .fill(track.color)
                .stroke(.white, lineWidth: track.matches(stormID: selectedStormID) ? 3 : 2)
                .frame(width: track.matches(stormID: selectedStormID) ? 16 : 12, height: track.matches(stormID: selectedStormID) ? 16 : 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(track.name) \(point.label)")
          }
          .annotationTitles(.hidden)
        }
      }
    }
    .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
    .overlay(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 5) {
        Text("日本周辺モデル進路")
          .font(.caption.weight(.semibold))
        HStack(spacing: 8) {
          TrackLineSample(color: .black, isOfficial: true)
          Text("公式")
          TrackLineSample(color: .red, isOfficial: false)
          Text("補助モデル")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
      .padding(8)
    }
    .overlay(alignment: .bottom) {
      if let selectedTrackPoint {
        SelectedTrackPointCard(selection: selectedTrackPoint) {
          self.selectedTrackPoint = nil
        }
        .padding(8)
      }
    }
  }
}

private struct TrackMapLabel: View {
  var track: ForecastTrack
  var isSelected: Bool

  var body: some View {
    HStack(spacing: 4) {
      Circle()
        .fill(track.color)
        .frame(width: 7, height: 7)
      Text(track.modelShortCode)
        .font(.caption2.weight(.heavy))
        .monospaced()
    }
    .foregroundStyle(isSelected ? .white : .primary)
    .padding(.horizontal, 7)
    .padding(.vertical, 4)
    .background(isSelected ? track.color : Color(.systemBackground).opacity(0.88), in: Capsule())
    .overlay(
      Capsule()
        .stroke(track.color.opacity(0.75), lineWidth: 1)
    )
    .shadow(radius: 3, y: 1)
  }
}

private struct TrackLineSample: View {
  var color: Color
  var isOfficial: Bool

  var body: some View {
    Canvas { context, size in
      var path = Path()
      path.move(to: CGPoint(x: 0, y: size.height / 2))
      path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
      context.stroke(
        path,
        with: .color(color),
        style: StrokeStyle(lineWidth: isOfficial ? 4 : 3, lineCap: .round, dash: isOfficial ? [] : [5, 4])
      )
    }
    .frame(width: 28, height: 8)
  }
}

private struct SelectedTrackPointCard: View {
  var selection: SelectedTrackPoint
  var close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 3) {
          Text(selection.trackName)
            .font(.caption.weight(.bold))
            .lineLimit(2)
          Text("\(selection.modelShortCode) · \(selection.guidanceRoleText) · \(selection.pointLabel)")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        Button(action: close) {
          Image(systemName: "xmark.circle.fill")
            .imageScale(.medium)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("閉じる")
      }

      HStack(spacing: 10) {
        Label(selection.coordinateText, systemImage: "location")
        if let updatedText = selection.updatedText {
          Label(updatedText, systemImage: "clock")
        }
      }
      .font(.caption2)
      .foregroundStyle(.secondary)

      Text(selection.source)
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .lineLimit(2)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    .shadow(radius: 6, y: 2)
  }
}

private struct TrackLegend: View {
  var tracks: [ForecastTrack]
  @Binding var selectedStormID: String
  @Binding var selectedTrackPoint: SelectedTrackPoint?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(tracks) { track in
        Button {
          selectedStormID = track.stormSelectionID
          if let firstPoint = track.points.first {
            selectedTrackPoint = SelectedTrackPoint(track: track, point: firstPoint)
          }
        } label: {
          HStack(spacing: 8) {
            Capsule()
              .fill(track.color)
              .frame(width: 28, height: 5)
              .overlay {
                if !track.isDirectOfficialTrack {
                  Capsule()
                    .stroke(.background, style: StrokeStyle(lineWidth: 1.4, dash: [3, 2]))
                }
              }
            VStack(alignment: .leading, spacing: 1) {
              Text(track.modelDisplayName)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
              Text("\(track.modelShortCode) · \(track.guidanceRoleText)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text(track.runLabel ?? track.family.title)
              .font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
          }
        }
        .buttonStyle(.plain)
        if track.matches(stormID: selectedStormID) {
          Label("選択中: 衛星・進路で連動", systemImage: "scope")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.blue)
            .padding(.leading, 36)
        }
        Text(track.source)
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .padding(.leading, 36)
      }
    }
  }
}

private extension ForecastTrack {
  func mapLineStyle(isSelected: Bool) -> StrokeStyle {
    if isDirectOfficialTrack {
      return StrokeStyle(lineWidth: isSelected ? 7 : 5, lineCap: .round, lineJoin: .round)
    }
    return StrokeStyle(lineWidth: isSelected ? 6 : 4, lineCap: .round, lineJoin: .round, dash: [8, 5])
  }
}

private extension Array {
  subscript(safe index: Int) -> Element? {
    guard indices.contains(index) else {
      return nil
    }
    return self[index]
  }
}

private struct SourceRow: View {
  var source: WeatherDataSource

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(source.name)
          .font(.headline)
        Spacer()
        Text(source.access.title)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
      }
      Text(source.notes)
        .font(.subheadline)
        .foregroundStyle(.secondary)
      if let url = source.url {
        Link(url.host() ?? url.absoluteString, destination: url)
          .font(.caption)
      }
    }
    .padding(.vertical, 4)
  }
}

private struct ModelGuidancePresetRow: View {
  var preset: ModelGuidancePreset
  var trackCount: Int
  var isVisible: Bool
  var isInitialLoading: Bool
  var fetchPhase: ModelFetchPhase
  var fetchTracks: () -> Void
  var toggleVisibility: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 2) {
          Text(preset.title)
            .font(.headline)
          Text(preset.subtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        VStack(alignment: .trailing, spacing: 3) {
          Text(preset.status.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(statusColor)
          Text(trackCountText)
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }

      Text(preset.note)
        .font(.caption)
        .foregroundStyle(.secondary)

      VStack(alignment: .leading, spacing: 3) {
        Label(preset.acquisitionPath, systemImage: "arrow.triangle.pull")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
        if trackCount == 0 && !isInitialLoading {
          Label(preset.missingReason, systemImage: "exclamationmark.triangle")
            .font(.caption2)
            .foregroundStyle(.orange)
        }
      }

      HStack(spacing: 8) {
        Button {
          fetchTracks()
        } label: {
          if fetchPhase.isLoading {
            HStack(spacing: 6) {
              ProgressView()
                .controlSize(.mini)
              Text("取得中")
            }
            .font(.caption.weight(.semibold))
          } else {
            Label("取得", systemImage: "arrow.clockwise")
              .font(.caption.weight(.semibold))
          }
        }
        .buttonStyle(.borderedProminent)
        .disabled(fetchPhase.isLoading)

        Button {
          toggleVisibility()
        } label: {
          Label(layerButtonTitle, systemImage: layerButtonImage)
            .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .disabled(trackCount == 0)

        if let url = preset.url {
          Link(destination: url) {
            Label("資料", systemImage: "safari")
              .font(.caption.weight(.semibold))
          }
          .buttonStyle(.bordered)
        }

        Spacer()
      }

      if let message = fetchPhase.message {
        Label(message, systemImage: fetchPhase == .success(message) ? "checkmark.circle" : "exclamationmark.triangle")
          .font(.caption2)
          .foregroundStyle(fetchPhase.messageColor)
      }
    }
    .padding(.vertical, 5)
  }

  private var statusColor: Color {
    switch preset.status {
    case .directOfficial: .blue
    case .automaticBundle: .green
    case .chartReference: .orange
    case .planned: .secondary
    }
  }

  private var trackCountText: String {
    if trackCount > 0 {
      return "\(trackCount)本取得"
    }
    return isInitialLoading ? "確認中" : "未取得"
  }

  private var layerButtonTitle: String {
    if trackCount == 0 && isInitialLoading {
      return "確認中"
    }
    if trackCount == 0 {
      return "進路未取得"
    }
    return isVisible ? "地図に表示中" : "非表示"
  }

  private var layerButtonImage: String {
    if trackCount == 0 && isInitialLoading {
      return "hourglass"
    }
    if trackCount == 0 {
      return "clock.badge.exclamationmark"
    }
    return isVisible ? "checkmark.circle.fill" : "circle"
  }
}

#Preview {
  NavigationStack {
    ModelMapsView()
  }
}
