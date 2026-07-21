import SwiftUI

struct ExtremeWeatherDashboardView: View {
  @Binding var selectedTab: AppTab
  @StateObject private var locationStore = MonitoringLocationStore.shared
  @State private var snapshot: ExtremeWeatherDashboardSnapshot?
  @State private var phase: LoadingPhase = .loading

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header

      if locationStore.snapshot == nil {
        if #available(iOS 17.0, *) {
          ContentUnavailableView {
            Label("監視地点が未設定です", systemImage: "location.slash")
          } description: {
            Text("GPS現在地または手動地点を設定すると、今後24時間の危険現象を表示します。")
          } actions: {
            monitoringLocationButton
          }
        } else {
          VStack(spacing: 12) {
            Label("監視地点が未設定です", systemImage: "location.slash")
              .font(.headline)
            Text("GPS現在地または手動地点を設定すると、今後24時間の危険現象を表示します。")
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
            monitoringLocationButton
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 24)
        }
      } else {
        dashboardContent
      }
    }
    .task(id: refreshTaskID) {
      await runRefreshLoop()
    }
  }

  private var monitoringLocationButton: some View {
    Button("監視地点を設定") {
      selectedTab = .settings
    }
    .buttonStyle(.borderedProminent)
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        if locationStore.savedLocations.count > 1 {
          Menu {
            ForEach(locationStore.savedLocations) { location in
              Button {
                locationStore.selectLocation(id: location.id)
              } label: {
                Label(
                  location.name,
                  systemImage: locationStore.snapshot?.id == location.id ? "checkmark.circle.fill" : "mappin"
                )
              }
            }
          } label: {
            Label(
              "\(locationStore.snapshot?.name ?? "監視地点") ▾",
              systemImage: "mappin.and.ellipse"
            )
            .font(.headline)
          }
          .accessibilityLabel("監視地点を切り替え")
        } else {
          Label(locationStore.snapshot?.name ?? "監視地点", systemImage: "mappin.and.ellipse")
            .font(.headline)
        }
        Text("今後24時間")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      if let snapshot {
        VStack(alignment: .trailing, spacing: 3) {
          Text("更新 \(snapshot.generatedAt.formatted(date: .omitted, time: .shortened))")
            .font(.caption2)
            .foregroundStyle(.secondary)
          if let time = snapshot.mostImportantTime {
            Text("要注意 \(time.formatted(date: .omitted, time: .shortened))")
              .font(.caption.weight(.bold))
              .foregroundStyle(.orange)
          }
        }
      }
      Button {
        Task { await load() }
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.borderless)
      .disabled(phase == .loading || locationStore.snapshot == nil)
      .accessibilityLabel("24時間ダッシュボードを更新")
    }
  }

  @ViewBuilder
  private var dashboardContent: some View {
    switch phase {
    case .loading:
      HStack(spacing: 10) {
        ProgressView()
        Text("24時間の危険現象を確認中")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 16)

    case .failed(let message):
      VStack(alignment: .leading, spacing: 8) {
        Label("データ不足・判定保留", systemImage: "exclamationmark.triangle.fill")
          .font(.headline)
          .foregroundStyle(.orange)
        Text(message)
          .font(.caption)
          .foregroundStyle(.secondary)
        Text("取得失敗時は『安全』として表示しません。")
          .font(.caption.weight(.semibold))
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))

    case .loaded:
      if let snapshot {
        if snapshot.metadata.missingState == .missing {
          missingDataCard(snapshot.metadata)
        } else if snapshot.hazards.isEmpty {
          noSignificantHazardCard(metadata: snapshot.metadata)
        } else {
          ForEach(snapshot.hazards) { hazard in
            hazardCard(hazard, metadata: snapshot.metadata)
          }
        }

        ForEach(snapshot.clearedHazards) { hazard in
          clearedCard(hazard, metadata: snapshot.metadata)
        }

        metadataFooter(snapshot.metadata)
      }
    }
  }

  private func hazardCard(
    _ hazard: ExtremeHazardEvent,
    metadata: WeatherDatasetMetadata
  ) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 9) {
        Image(systemName: hazard.kind.systemImage)
          .font(.title3.weight(.bold))
          .foregroundStyle(color(for: hazard.severity))
          .frame(width: 28)
        VStack(alignment: .leading, spacing: 2) {
          Text(hazard.kind.title)
            .font(.headline)
          Text(hazard.affectedLocation)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        severityBadge(hazard.severity)
      }

      HStack(spacing: 8) {
        Label("確信度 \(hazard.confidence.title)", systemImage: "checkmark.shield")
        Text(hazard.change.title)
      }
      .font(.caption.weight(.semibold))
      .foregroundStyle(.secondary)

      HStack(spacing: 8) {
        Label(metadata.kind.title, systemImage: datasetIcon(for: metadata.kind))
        Text("更新 \(time(metadata.fetchedAt))")
      }
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary)

      if let start = hazard.startsAt, let peak = hazard.peaksAt, let end = hazard.endsAt {
        Text("開始 \(time(start))　最盛 \(time(peak))　終了 \(time(end))")
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
      }

      Text(hazard.evidence)
        .font(.subheadline)

      Button {
        selectedTab = detailTab(for: hazard.kind)
      } label: {
        Label("詳細画面へ", systemImage: "arrow.right.circle.fill")
      }
      .font(.caption.weight(.bold))
      .buttonStyle(.bordered)
    }
    .padding(12)
    .background(color(for: hazard.severity).opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
    .overlay(
      RoundedRectangle(cornerRadius: 12)
        .stroke(color(for: hazard.severity).opacity(0.22), lineWidth: 0.8)
    )
  }

  private func noSignificantHazardCard(metadata: WeatherDatasetMetadata) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Label("顕著な危険現象は検出されていません", systemImage: "checkmark.circle.fill")
        .font(.headline)
        .foregroundStyle(.green)
      Text("数値予報の24時間範囲を確認した結果です。公式警報・注意報の代わりにはなりません。")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text("鮮度: \(metadata.freshness.title) / \(metadata.missingState.title)")
        .font(.caption2.weight(.semibold))
      Text("\(metadata.kind.title)　更新 \(time(metadata.fetchedAt))")
        .font(.caption2.weight(.semibold))
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
  }

  private func missingDataCard(_ metadata: WeatherDatasetMetadata) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Label("データ不足・判定保留", systemImage: "questionmark.diamond.fill")
        .font(.headline)
        .foregroundStyle(.orange)
      Text(metadata.failureReason ?? "24時間を評価できる時間別データがありません。")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text("\(metadata.kind.title)　更新 \(time(metadata.fetchedAt))")
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
  }

  private func clearedCard(
    _ hazard: ExtremeHazardEvent,
    metadata: WeatherDatasetMetadata
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Image(systemName: hazard.change == .cleared ? "checkmark.circle" : "questionmark.circle")
        Text("\(hazard.kind.title): \(hazard.change.title)")
        Spacer()
      }
      Text("\(metadata.kind.title)　更新 \(time(metadata.fetchedAt))")
        .font(.caption2)
    }
    .font(.caption.weight(.semibold))
    .foregroundStyle(.secondary)
    .padding(9)
    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
  }

  private func metadataFooter(_ metadata: WeatherDatasetMetadata) -> some View {
    DisclosureGroup {
      VStack(alignment: .leading, spacing: 5) {
        LabeledContent("取得元", value: metadata.sourceName)
        LabeledContent("種別", value: metadata.kind.title)
        LabeledContent("取得", value: metadata.cacheState.title)
        LabeledContent("鮮度", value: metadata.freshness.title)
        LabeledContent("欠損", value: metadata.missingState.title)
        if let validFrom = metadata.validFrom, let validUntil = metadata.validUntil {
          LabeledContent("対象期間", value: "\(time(validFrom))〜\(time(validUntil))")
        }
        if let failure = metadata.failureReason {
          Text("取得失敗理由: \(failure)")
            .foregroundStyle(.orange)
        }
        if let termsURL = metadata.termsURL {
          Link("出典・利用条件", destination: termsURL)
        }
        Text(metadata.attribution)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .padding(.top, 6)
    } label: {
      Label("データの出典と状態", systemImage: "info.circle")
        .font(.caption.weight(.semibold))
    }
  }

  private func severityBadge(_ severity: HazardSeverity) -> some View {
    Text(severity.title)
      .font(.caption.weight(.heavy))
      .foregroundStyle(.white)
      .padding(.horizontal, 9)
      .padding(.vertical, 5)
      .background(color(for: severity), in: Capsule())
  }

  private func datasetIcon(for kind: WeatherDatasetKind) -> String {
    switch kind {
    case .official: "checkmark.seal.fill"
    case .observation: "sensor.fill"
    case .analysis: "waveform.path.ecg"
    case .numericalForecast: "chart.xyaxis.line"
    case .aiForecast: "brain.head.profile"
    case .appEstimate: "app.badge"
    case .aiSummary: "text.bubble"
    }
  }

  private func color(for severity: HazardSeverity) -> Color {
    switch severity {
    case .none: .green
    case .attention: .yellow
    case .caution: .orange
    case .warning: .red
    case .severe: .purple
    }
  }

  private func detailTab(for kind: ExtremeHazardKind) -> AppTab {
    switch kind {
    case .heavyRain, .thunder: .radar
    case .gust, .strongWind: .wind
    case .extremeHeat, .coldWave, .snowfall, .snowCover: .coldWave
    case .typhoon, .tropicalDepression, .tropicalDisturbance, .highWaves, .stormSurge: .home
    }
  }

  private func time(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.dateFormat = "M/d H:mm"
    return formatter.string(from: date)
  }

  private var refreshTaskID: String? {
    guard let location = locationStore.snapshot else { return nil }
    return "\(location.id)|\(location.updateIntervalMinutes)"
  }

  private func runRefreshLoop() async {
    await load()

    while !Task.isCancelled {
      let intervalMinutes = max(locationStore.snapshot?.updateIntervalMinutes ?? 60, 1)
      do {
        try await Task.sleep(
          nanoseconds: UInt64(intervalMinutes) * 60 * 1_000_000_000
        )
      } catch {
        return
      }

      guard !Task.isCancelled else { return }
      await load(showsLoadingState: false)
    }
  }

  private func load(showsLoadingState: Bool = true) async {
    guard let location = locationStore.snapshot else {
      snapshot = nil
      phase = .loaded
      return
    }
    if showsLoadingState {
      phase = .loading
    }
    do {
      snapshot = try await ExtremeWeatherDashboardService.load(for: location)
      phase = .loaded
    } catch {
      snapshot = nil
      phase = .failed(error.localizedDescription)
    }
  }
}
