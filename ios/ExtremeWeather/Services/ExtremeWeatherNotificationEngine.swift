import Foundation

struct ExtremeWeatherNotificationSnapshot: Codable, Equatable, Sendable {
  var id: String
  var rule: AlertRuleKind
  var title: String
  var detail: String
  var priority: AlertPriority
  var confidence: Double
  var isObserved: Bool
  var evaluatedAt: Date
  var validUntil: Date?
}

enum ExtremeWeatherNotificationChange: String, Codable, Sendable {
  case new = "新規"
  case escalated = "悪化"
  case deescalated = "軽快"
  case resolved = "解消"
  case updated = "更新"
  case dataMissing = "データ不足"
}

enum ExtremeWeatherNotificationDeliveryState: String, Codable, Sendable {
  case scheduled = "通知予約済み"
  case historyOnly = "履歴のみ"
  case suppressed = "重複抑制"
  case unavailable = "通知権限なし"
  case failed = "通知失敗"
}

enum ExtremeWeatherNotificationFeedback: String, Codable, CaseIterable, Sendable {
  case confirmed = "妥当"
  case falseAlarm = "誤通知"
  case uncertain = "判断保留"

  var systemImage: String {
    switch self {
    case .confirmed: "checkmark.circle"
    case .falseAlarm: "xmark.circle"
    case .uncertain: "questionmark.circle"
    }
  }
}

struct ExtremeWeatherNotificationEvent: Identifiable, Codable, Sendable {
  var id: UUID
  var candidateID: String
  var rule: AlertRuleKind
  var change: ExtremeWeatherNotificationChange
  var priority: AlertPriority
  var title: String
  var body: String
  var evidence: String
  var occurredAt: Date
  var shouldDeliver: Bool
  var deliveryState: ExtremeWeatherNotificationDeliveryState
  var monitoringLocation: String? = nil
  var feedback: ExtremeWeatherNotificationFeedback? = nil
}

struct ExtremeWeatherNotificationMonitoringStatus: Codable, Sendable {
  var lastEvaluationAt: Date?
  var lastCompleteEvaluationAt: Date?
  var lastDeliveredAt: Date?
  var serverConnected: Bool

  static let initial = ExtremeWeatherNotificationMonitoringStatus(
    lastEvaluationAt: nil,
    lastCompleteEvaluationAt: nil,
    lastDeliveredAt: nil,
    serverConnected: false
  )
}

struct ExtremeWeatherNotificationEvaluationBatch: Sendable {
  var events: [ExtremeWeatherNotificationEvent]
  var history: [ExtremeWeatherNotificationEvent]
  var status: ExtremeWeatherNotificationMonitoringStatus
}

private struct ExtremeWeatherNotificationArchive: Codable {
  var snapshots: [String: ExtremeWeatherNotificationSnapshot] = [:]
  var history: [ExtremeWeatherNotificationEvent] = []
  var lastDeliveredByCandidate: [String: Date] = [:]
  var status = ExtremeWeatherNotificationMonitoringStatus.initial
}

actor ExtremeWeatherNotificationStore {
  static let shared = ExtremeWeatherNotificationStore()

  private var archive: ExtremeWeatherNotificationArchive
  private let archiveURL: URL

  private init() {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let directory = base.appendingPathComponent("ExtremeWeather", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    archiveURL = directory.appendingPathComponent("notification-monitoring.json")
    if let data = try? Data(contentsOf: archiveURL),
       let decoded = try? JSONDecoder().decode(ExtremeWeatherNotificationArchive.self, from: data) {
      archive = decoded
    } else {
      archive = ExtremeWeatherNotificationArchive()
    }
  }

  func evaluate(
    signals: [AlertSignal],
    rules: AlertRuleSettings,
    inputComplete: Bool,
    monitoringLocation: String? = nil,
    now: Date = Date()
  ) -> ExtremeWeatherNotificationEvaluationBatch {
    archive.status.lastEvaluationAt = now
    if inputComplete { archive.status.lastCompleteEvaluationAt = now }

    let active = signals
      .filter { $0.rule != .none && $0.id != "sudden-rain-ready" && rules.isEnabled($0.rule) }
      .map {
        ExtremeWeatherNotificationSnapshot(
          id: $0.id,
          rule: $0.rule,
          title: $0.title,
          detail: $0.detail,
          priority: $0.priority,
          confidence: $0.confidence,
          isObserved: $0.isObserved,
          evaluatedAt: now,
          validUntil: $0.validUntil
        )
      }
    let current = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0) })
    var events: [ExtremeWeatherNotificationEvent] = []

    for snapshot in active {
      let previous = archive.snapshots[snapshot.id]
      let change: ExtremeWeatherNotificationChange?
      if previous == nil {
        change = .new
      } else if snapshot.priority > previous!.priority {
        change = .escalated
      } else if snapshot.priority < previous!.priority {
        change = .deescalated
      } else if snapshot.title != previous!.title || snapshot.detail != previous!.detail || snapshot.isObserved != previous!.isObserved {
        change = .updated
      } else {
        change = nil
      }
      guard let change else { continue }

      let meetsThreshold = snapshot.priority == .high && snapshot.confidence >= 0.6
      let repeatInterval: TimeInterval = 6 * 3_600
      let lastDelivery = archive.lastDeliveredByCandidate[snapshot.id]
      let inCooldown = lastDelivery.map { now.timeIntervalSince($0) < repeatInterval } ?? false
      let deliver = meetsThreshold && (!inCooldown || change == .escalated)
      events.append(makeEvent(
        snapshot: snapshot,
        change: change,
        shouldDeliver: deliver,
        state: deliver ? .historyOnly : (inCooldown ? .suppressed : .historyOnly),
        monitoringLocation: monitoringLocation,
        now: now
      ))
    }

    if inputComplete {
      for previous in archive.snapshots.values where current[previous.id] == nil {
        events.append(makeEvent(
          snapshot: previous,
          change: .resolved,
          shouldDeliver: previous.priority == .high,
          state: .historyOnly,
          monitoringLocation: monitoringLocation,
          now: now
        ))
      }
      archive.snapshots = current
    } else {
      events.append(ExtremeWeatherNotificationEvent(
        id: UUID(),
        candidateID: "monitoring-data",
        rule: .none,
        change: .dataMissing,
        priority: .low,
        title: "監視データを確認できません",
        body: "取得失敗中は警報の解消判定を保留します。",
        evidence: "一部または全部の公式データ取得に失敗",
        occurredAt: now,
        shouldDeliver: false,
        deliveryState: .historyOnly
      ))
    }

    archive.history.insert(contentsOf: events, at: 0)
    archive.history = Array(archive.history.prefix(200))
    persist()
    return ExtremeWeatherNotificationEvaluationBatch(events: events, history: archive.history, status: archive.status)
  }

  func applyDeliveryStates(_ states: [UUID: ExtremeWeatherNotificationDeliveryState], now: Date = Date()) {
    guard !states.isEmpty else { return }
    for index in archive.history.indices {
      guard let state = states[archive.history[index].id] else { continue }
      archive.history[index].deliveryState = state
      if state == .scheduled {
        archive.lastDeliveredByCandidate[archive.history[index].candidateID] = now
        archive.status.lastDeliveredAt = now
      }
    }
    persist()
  }

  func currentHistory() -> [ExtremeWeatherNotificationEvent] { archive.history }
  func currentStatus() -> ExtremeWeatherNotificationMonitoringStatus { archive.status }

  func updateFeedback(
    eventID: UUID,
    feedback: ExtremeWeatherNotificationFeedback
  ) -> [ExtremeWeatherNotificationEvent] {
    guard let index = archive.history.firstIndex(where: { $0.id == eventID }) else {
      return archive.history
    }
    archive.history[index].feedback = feedback
    persist()
    return archive.history
  }

  private func makeEvent(
    snapshot: ExtremeWeatherNotificationSnapshot,
    change: ExtremeWeatherNotificationChange,
    shouldDeliver: Bool,
    state: ExtremeWeatherNotificationDeliveryState,
    monitoringLocation: String?,
    now: Date
  ) -> ExtremeWeatherNotificationEvent {
    let title = change == .resolved ? "解消: \(snapshot.title)" : "\(change.rawValue): \(snapshot.title)"
    return ExtremeWeatherNotificationEvent(
      id: UUID(),
      candidateID: snapshot.id,
      rule: snapshot.rule,
      change: change,
      priority: snapshot.priority,
      title: title,
      body: snapshot.detail,
      evidence: "\(snapshot.rule.title) / 確度 \(Int(snapshot.confidence * 100))% / \(snapshot.isObserved ? "実況" : "予想")",
      occurredAt: now,
      shouldDeliver: shouldDeliver,
      deliveryState: state,
      monitoringLocation: monitoringLocation
    )
  }

  private func persist() {
    guard let data = try? JSONEncoder().encode(archive) else { return }
    try? data.write(to: archiveURL, options: .atomic)
  }
}

enum ExtremeWeatherNotificationCoordinator {
  static func evaluate(
    signals: [AlertSignal],
    rules: AlertRuleSettings,
    inputComplete: Bool,
    monitoringLocation: String? = nil
  ) async -> ExtremeWeatherNotificationEvaluationBatch {
    var batch = await ExtremeWeatherNotificationStore.shared.evaluate(
      signals: signals,
      rules: rules,
      inputComplete: inputComplete,
      monitoringLocation: monitoringLocation
    )
    let states = await ExtremeWeatherNotificationScheduler.schedule(batch.events)
    await ExtremeWeatherNotificationStore.shared.applyDeliveryStates(states)
    batch.history = await ExtremeWeatherNotificationStore.shared.currentHistory()
    batch.status = await ExtremeWeatherNotificationStore.shared.currentStatus()
    return batch
  }

  static func updateFeedback(
    eventID: UUID,
    feedback: ExtremeWeatherNotificationFeedback
  ) async -> [ExtremeWeatherNotificationEvent] {
    await ExtremeWeatherNotificationStore.shared.updateFeedback(eventID: eventID, feedback: feedback)
  }

  @discardableResult
  static func reevaluateAtLaunch() async -> Bool {
    async let jtwc = loadOfficial { try await JTWCClient.live.fetchStorms() }
    async let jma = loadOfficial { try await JMAClient.live.fetchStorms() }
    let (jtwcResult, jmaResult) = await (jtwc, jma)
    let storms = StormMonitoringMergeService
      .merged(jtwc: jtwcResult.storms, jma: jmaResult.storms)
      .map(\.summary)
    let settings = AlertRuleSettings.current()
    let signals = AlertSignal.build(
      from: storms,
      locationForecast: nil,
      compositeGenesisAssessment: nil,
      rules: settings
    )
    _ = await evaluate(
      signals: signals,
      rules: settings,
      inputComplete: jtwcResult.succeeded && jmaResult.succeeded
    )
    return jtwcResult.succeeded && jmaResult.succeeded
  }

  private static func loadOfficial(
    _ operation: @escaping @Sendable () async throws -> [StormSummary]
  ) async -> (storms: [StormSummary], succeeded: Bool) {
    do { return (try await operation(), true) }
    catch { return ([], false) }
  }
}
