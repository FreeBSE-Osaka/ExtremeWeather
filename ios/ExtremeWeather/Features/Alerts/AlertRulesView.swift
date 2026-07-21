import SwiftUI
import UserNotifications

struct AlertRulesView: View {
  @Environment(\.weatherAPIClient) private var api
  @AppStorage("alertRule.officialActive") private var officialActiveRule = true
  @AppStorage("alertRule.investHigh") private var investHighRule = true
  @AppStorage("alertRule.intensityChange") private var intensityChangeRule = true
  @AppStorage("alertRule.marineWatch") private var marineWatchRule = false
  @AppStorage("alertRule.genesisProbability") private var genesisProbabilityRule = true
  @AppStorage("alertRule.extremeHeat") private var extremeHeatRule = true
  @AppStorage("alertRule.suddenRain") private var suddenRainRule = true
  @AppStorage("alertRule.coldWaveSnow") private var coldWaveSnowRule = true
  @StateObject private var locationStore = MonitoringLocationStore.shared
  @State private var storms: [StormSummary] = []
  @State private var locationForecast: LocationHazardForecast?
  @State private var genesisAssessment: TropicalGenesisAssessment?
  @State private var phase: LoadingPhase = .loading
  @State private var notificationState = NotificationPermissionState.unknown
  @State private var notificationMessage: String?
  @State private var notificationHistory: [ExtremeWeatherNotificationEvent] = []
  @State private var monitoringStatus = ExtremeWeatherNotificationMonitoringStatus.initial

  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Label("監視シグナル", systemImage: "bell.badge")
            .font(.headline)
          Text("現在取得できる公式・公開情報から、通知候補になる変化を整理します。ローカル通知は端末内で許可した場合だけ使います。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
      }

      Section("ローカル通知") {
        NotificationPermissionPanel(
          state: notificationState,
          message: notificationMessage,
          requestPermission: {
            requestNotificationPermission()
          },
          sendTest: {
            sendTestNotification()
          }
        )
      }

      Section("監視運用") {
        LabeledContent("判定方式", value: "端末内評価")
        LabeledContent("サーバー監視", value: monitoringStatus.serverConnected ? "接続中" : "未接続")
        if let date = monitoringStatus.lastCompleteEvaluationAt {
          LabeledContent("最終成功", value: date.formatted(date: .abbreviated, time: .shortened))
        }
        if let date = monitoringStatus.lastDeliveredAt {
          LabeledContent("最終通知", value: date.formatted(date: .abbreviated, time: .shortened))
        }
        Text("アプリ起動時と画面更新時に再評価します。サーバー常時監視・APNs・Live Activityは次の段階です。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Section("判定履歴") {
        if notificationHistory.isEmpty {
          Text("まだ判定履歴はありません。")
            .foregroundStyle(.secondary)
        } else {
          ForEach(notificationHistory.prefix(8)) { event in
            NotificationHistoryRow(event: event) { feedback in
              updateFeedback(for: event, feedback: feedback)
            }
          }
        }
      }

      Section("現在の対象") {
        switch phase {
        case .loading:
          ProgressView()
        case .failed(let message):
          if #available(iOS 17.0, *) {
            ContentUnavailableView(
              "監視対象を読み込めません",
              systemImage: "exclamationmark.triangle",
              description: Text(message)
            )
          } else {
            Label(message, systemImage: "exclamationmark.triangle")
              .foregroundStyle(.secondary)
          }
        case .loaded:
          ForEach(storms) { storm in
            AlertStormRow(storm: storm)
          }
        }
      }

      Section("監視地点") {
        if let location = locationStore.snapshot {
          LabeledContent("地点", value: location.name)
          LabeledContent("座標", value: location.coordinateText)
          if let locationForecast {
            if let temperature = locationForecast.currentTemperatureC {
              LabeledContent("現在気温", value: String(format: "%.1f℃", temperature))
            }
            if let precipitation = locationForecast.currentPrecipitationMM {
              LabeledContent("現在降水", value: String(format: "%.1fmm", precipitation))
            }
          }
        } else {
          Text("設定画面でGPSまたは手動の監視地点を設定してください。")
            .foregroundStyle(.secondary)
        }
      }

      Section("通知候補") {
        ForEach(AlertSignal.build(from: storms, locationForecast: locationForecast, compositeGenesisAssessment: genesisAssessment, rules: alertRules)) { signal in
          AlertSignalRow(signal: signal, isEnabled: alertRules.isEnabled(signal.rule))
        }
      }

      Section("通知対象ルール") {
        Toggle(isOn: $officialActiveRule) {
          AlertRuleLabel(title: "番号付き警報・台風/熱低の発生", systemImage: "tropicalstorm", priority: .high)
        }
        Toggle(isOn: $investHighRule) {
          AlertRuleLabel(title: "24時間発達可能性: 高", systemImage: "bolt", priority: .high)
        }
        Toggle(isOn: $intensityChangeRule) {
          AlertRuleLabel(title: "中心気圧または最大風速の急変", systemImage: "arrow.triangle.2.circlepath", priority: .medium)
        }
        Toggle(isOn: $marineWatchRule) {
          AlertRuleLabel(title: "海況リスク上昇", systemImage: "water.waves", priority: .medium)
        }
        Toggle(isOn: $genesisProbabilityRule) {
          AlertRuleLabel(title: "熱帯低気圧・台風発生兆候", systemImage: "hurricane", priority: .high)
        }
        Toggle(isOn: $extremeHeatRule) {
          AlertRuleLabel(title: "猛暑日 35℃以上", systemImage: "thermometer.high", priority: .high)
        }
        Toggle(isOn: $suddenRainRule) {
          AlertRuleLabel(title: "豪雨・雷雨 10分前", systemImage: "cloud.bolt.rain", priority: .high)
        }
        Toggle(isOn: $coldWaveSnowRule) {
          AlertRuleLabel(title: "降雪・積雪・大雪", systemImage: "snowflake", priority: .high)
        }
      }
    }
    .navigationTitle("通知")
    .task {
      await restoreStoredNotificationState()
      async let stormLoading: Void = loadStorms()
      async let permissionLoading: Void = refreshNotificationState()
      _ = await (stormLoading, permissionLoading)
    }
    .refreshable {
      await loadStorms()
      await refreshNotificationState()
    }
  }

  private func loadStorms() async {
    phase = .loading
    do {
      async let stormsRequest = api.fetchStorms()
      let forecast: LocationHazardForecast?
      if let location = locationStore.snapshot {
        forecast = try? await LocationHazardForecastService.fetch(for: location)
      } else {
        forecast = nil
      }
      storms = try await stormsRequest
      locationForecast = forecast
      let satellite: RegionalHimawariObservation?
      if let cached = RegionalHimawariObservationStore.cachedObservation() {
        satellite = cached
      } else {
        satellite = try? await RegionalHimawariObservationStore.fetchLatest()
      }
      let assessmentStorms = storms
      genesisAssessment = await Task.detached(priority: .utility) {
        TropicalGenesisAssessmentService.assess(
          storms: assessmentStorms,
          satellite: satellite,
          modelSeries: NOMADSGFSCloudStore.cachedSeries()
        )
      }.value
      guard !Task.isCancelled else { return }
      phase = .loaded
      await evaluateEnabledNotifications(inputComplete: !containsPreviewStorms)
    } catch {
      phase = .failed(error.localizedDescription)
    }
  }

  private var alertRules: AlertRuleSettings {
    AlertRuleSettings(
      officialActive: officialActiveRule,
      investHigh: investHighRule,
      intensityChange: intensityChangeRule,
      marineWatch: marineWatchRule,
      genesisProbability: genesisProbabilityRule,
      extremeHeat: extremeHeatRule,
      suddenRain: suddenRainRule,
      coldWaveSnow: coldWaveSnowRule
    )
  }

  private func restoreStoredNotificationState() async {
    async let history = ExtremeWeatherNotificationStore.shared.currentHistory()
    async let status = ExtremeWeatherNotificationStore.shared.currentStatus()
    let stored = await (history, status)
    notificationHistory = stored.0
    monitoringStatus = stored.1
  }

  private func refreshNotificationState() async {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    await MainActor.run {
      notificationState = NotificationPermissionState(settings.authorizationStatus)
    }
  }

  private func requestNotificationPermission() {
    Task {
      do {
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await MainActor.run {
          notificationState = granted ? .authorized : .denied
          notificationMessage = granted ? "通知が許可されました。" : "通知は許可されませんでした。"
        }
      } catch {
        await MainActor.run {
          notificationState = .denied
          notificationMessage = error.localizedDescription
        }
      }
    }
  }

  private func sendTestNotification() {
    Task {
      let content = UNMutableNotificationContent()
      content.title = "ExtremeWeather 通知テスト"
      content.body = AlertSignal.build(
        from: storms,
        locationForecast: locationForecast,
        compositeGenesisAssessment: genesisAssessment,
        rules: alertRules
      ).first?.title ?? "監視シグナルを確認しました。"
      content.sound = .default

      let request = UNNotificationRequest(
        identifier: "extremeweather-test-\(Date().timeIntervalSince1970)",
        content: content,
        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)
      )

      do {
        try await UNUserNotificationCenter.current().add(request)
        await MainActor.run {
          notificationMessage = "3秒後にテスト通知を送ります。"
        }
      } catch {
        await MainActor.run {
          notificationMessage = error.localizedDescription
        }
      }
    }
  }

  private var containsPreviewStorms: Bool {
    let previewIDs = Set(StormSummary.previewCases.map(\.id))
    return storms.contains { previewIDs.contains($0.id) }
  }

  private func evaluateEnabledNotifications(inputComplete: Bool) async {
    let signals = AlertSignal.build(
      from: storms,
      locationForecast: locationForecast,
      compositeGenesisAssessment: genesisAssessment,
      rules: alertRules
    )
    let batch = await ExtremeWeatherNotificationCoordinator.evaluate(
      signals: signals,
      rules: alertRules,
      inputComplete: inputComplete,
      monitoringLocation: locationStore.snapshot?.name
    )
    await MainActor.run {
      notificationHistory = batch.history
      monitoringStatus = batch.status
    }
  }

  private func updateFeedback(
    for event: ExtremeWeatherNotificationEvent,
    feedback: ExtremeWeatherNotificationFeedback
  ) {
    Task {
      let history = await ExtremeWeatherNotificationCoordinator.updateFeedback(
        eventID: event.id,
        feedback: feedback
      )
      await MainActor.run {
        notificationHistory = history
      }
    }
  }
}

private struct NotificationHistoryRow: View {
  var event: ExtremeWeatherNotificationEvent
  var updateFeedback: (ExtremeWeatherNotificationFeedback) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(event.title)
          .font(.subheadline.weight(.semibold))
        Spacer()
        Menu {
          ForEach(ExtremeWeatherNotificationFeedback.allCases, id: \.rawValue) { feedback in
            Button {
              updateFeedback(feedback)
            } label: {
              Label(feedback.rawValue, systemImage: feedback.systemImage)
            }
          }
        } label: {
          Image(systemName: event.feedback?.systemImage ?? "ellipsis.circle")
            .accessibilityLabel("判定を評価")
        }
        Text(event.occurredAt, style: .relative)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Text(event.evidence)
        .font(.caption)
        .foregroundStyle(.secondary)
      if let location = event.monitoringLocation {
        Label(location, systemImage: "mappin.and.ellipse")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      if let feedback = event.feedback {
        Label("利用者評価: \(feedback.rawValue)", systemImage: feedback.systemImage)
          .font(.caption2.weight(.semibold))
          .foregroundStyle(feedback == .falseAlarm ? .orange : .secondary)
      }
      Text(event.deliveryState.rawValue)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(event.deliveryState == .scheduled ? .green : .secondary)
    }
    .padding(.vertical, 2)
  }
}

private struct NotificationPermissionPanel: View {
  var state: NotificationPermissionState
  var message: String?
  var requestPermission: () -> Void
  var sendTest: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(state.title, systemImage: state.systemImage)
          .font(.headline)
          .foregroundStyle(state.tint)
        Spacer()
      }
      Text(state.detail)
        .font(.subheadline)
        .foregroundStyle(.secondary)

      HStack(spacing: 8) {
        Button {
          requestPermission()
        } label: {
          Label(state.requestButtonTitle, systemImage: "bell.badge")
        }
        .buttonStyle(.borderedProminent)
        .disabled(state == .authorized || state == .provisional)

        Button {
          sendTest()
        } label: {
          Label("テスト", systemImage: "paperplane")
        }
        .buttonStyle(.bordered)
        .disabled(!(state == .authorized || state == .provisional))
      }
      .font(.caption.weight(.semibold))

      if let message {
        Text(message)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
  }
}

private enum NotificationPermissionState: Equatable {
  case unknown
  case notDetermined
  case denied
  case authorized
  case provisional
  case ephemeral

  init(_ status: UNAuthorizationStatus) {
    switch status {
    case .notDetermined:
      self = .notDetermined
    case .denied:
      self = .denied
    case .authorized:
      self = .authorized
    case .provisional:
      self = .provisional
    case .ephemeral:
      self = .ephemeral
    @unknown default:
      self = .unknown
    }
  }

  var title: String {
    switch self {
    case .unknown: "通知状態を確認中"
    case .notDetermined: "通知は未設定"
    case .denied: "通知はオフ"
    case .authorized: "通知はオン"
    case .provisional: "通知は仮許可"
    case .ephemeral: "通知は一時許可"
    }
  }

  var detail: String {
    switch self {
    case .unknown:
      "端末の通知設定を確認しています。"
    case .notDetermined:
      "台風発生や公式警報の変化を受け取るには通知を許可してください。"
    case .denied:
      "通知が拒否されています。必要な場合はiOS設定から許可してください。"
    case .authorized, .provisional, .ephemeral:
      "通知候補を端末内で扱えます。アプリを開いたままでもテスト通知で動作確認できます。"
    }
  }

  var requestButtonTitle: String {
    switch self {
    case .denied:
      "設定で許可"
    default:
      "許可"
    }
  }

  var systemImage: String {
    switch self {
    case .authorized, .provisional, .ephemeral:
      "bell.badge.fill"
    case .denied:
      "bell.slash"
    case .unknown, .notDetermined:
      "bell"
    }
  }

  var tint: Color {
    switch self {
    case .authorized, .provisional, .ephemeral:
      .green
    case .denied:
      .orange
    case .unknown, .notDetermined:
      .secondary
    }
  }
}

private struct AlertStormRow: View {
  var storm: StormSummary

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(storm.displayName)
          .font(.headline)
        Spacer()
        Text(storm.officialStatus.title)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
      }
      HStack(spacing: 12) {
        if let pressure = storm.centralPressureHPa {
          Label("\(pressure) hPa", systemImage: "gauge.with.dots.needle.67percent")
        }
        if let wind = storm.maximumWindMS {
          Label("\(wind) m/s", systemImage: "wind")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      Text(storm.publicHeadline)
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
    .padding(.vertical, 4)
  }
}

private struct AlertSignalRow: View {
  var signal: AlertSignal
  var isEnabled: Bool

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: signal.systemImage)
        .foregroundStyle(isEnabled ? signal.priority.tint : .secondary)
        .frame(width: 24)
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(signal.title)
            .font(.headline)
          Spacer()
          Text(isEnabled ? signal.priority.title : "オフ")
            .font(.caption.weight(.semibold))
            .foregroundStyle(isEnabled ? signal.priority.tint : .secondary)
        }
        Text(signal.detail)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
  }
}

private struct AlertRuleLabel: View {
  var title: String
  var systemImage: String
  var priority: AlertPriority

  var body: some View {
    HStack {
      Label(title, systemImage: systemImage)
      Spacer()
      Text(priority.title)
        .font(.caption.weight(.semibold))
        .foregroundStyle(priority.tint)
    }
  }
}


private extension AlertPriority {
  var tint: Color {
    switch self {
    case .high: .red
    case .medium: .orange
    case .low: .green
    }
  }
}

#Preview {
  NavigationStack {
    AlertRulesView()
      .environment(\.weatherAPIClient, .preview)
  }
}
