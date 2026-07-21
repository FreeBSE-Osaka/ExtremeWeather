import Foundation

enum ExtremeWeatherDashboardService {
  private struct CachedForecast: Codable {
    var location: MonitoringLocationSnapshot
    var forecast: LocationHazardForecast
    var savedAt: Date
  }

  private static let forecastCacheKey = "extremeWeather.dashboard.forecast.v1"
  private static let snapshotCachePrefix = "extremeWeather.dashboard.snapshot.v1"

  static func load(for location: MonitoringLocationSnapshot) async throws -> ExtremeWeatherDashboardSnapshot {
    guard !location.isExpired else {
      throw ExtremeWeatherDashboardError.expiredTemporaryLocation
    }
    do {
      let forecast = try await LocationHazardForecastService.fetch(for: location)
      saveForecast(forecast, location: location)
      let snapshot = makeSnapshot(
        forecast: forecast,
        location: location,
        cacheState: .network,
        fetchFailure: nil
      )
      ForecastArchiveStore.record(snapshot)
      return snapshot
    } catch {
      guard let cached = cachedForecast(for: location),
            Date().timeIntervalSince(cached.savedAt) < 12 * 60 * 60 else {
        throw ExtremeWeatherDashboardError.noUsableData(error.localizedDescription)
      }
      let snapshot = makeSnapshot(
        forecast: cached.forecast,
        location: location,
        cacheState: .cachedFallback,
        fetchFailure: error.localizedDescription
      )
      ForecastArchiveStore.record(snapshot)
      return snapshot
    }
  }

  private static func makeSnapshot(
    forecast: LocationHazardForecast,
    location: MonitoringLocationSnapshot,
    cacheState: WeatherCacheState,
    fetchFailure: String?
  ) -> ExtremeWeatherDashboardSnapshot {
    let now = Date()
    let horizon = now.addingTimeInterval(24 * 60 * 60)
    let values = forecast.hourly.filter {
      $0.date >= now.addingTimeInterval(-30 * 60) && $0.date <= horizon
    }
    let missingState: WeatherMissingState = {
      if values.isEmpty { return .missing }
      if values.count < 18 { return .partial }
      return .complete
    }()
    let age = now.timeIntervalSince(forecast.fetchedAt)
    let freshness: WeatherFreshness = {
      if age <= 2 * 60 * 60 { return .fresh }
      if age <= 6 * 60 * 60 { return .aging }
      return .stale
    }()
    let baseConfidence: HazardConfidence = cacheState == .network && missingState == .complete ? .high : .medium
    var hazards = evaluate(values: values, locationName: location.name, confidence: baseConfidence)
    let previous = previousSnapshot(for: location)
    hazards = hazards.map { event in
      var updated = event
      updated.change = change(for: event, previous: previous?.hazards.first(where: { $0.kind == event.kind }))
      return updated
    }
    let currentKinds = Set(hazards.map(\.kind))
    let cleared = (previous?.hazards ?? [])
      .filter { !currentKinds.contains($0.kind) }
      .map { event in
        var clearedEvent = event
        clearedEvent.change = missingState == .missing ? .pendingInsufficientData : .cleared
        return clearedEvent
      }
    let metadata = WeatherDatasetMetadata(
      sourceName: "Open-Meteo",
      datasetName: "監視地点24時間予報",
      kind: .numericalForecast,
      dataTime: values.first?.date,
      fetchedAt: forecast.fetchedAt,
      modelRunTime: nil,
      validFrom: values.first?.date,
      validUntil: values.last?.date,
      expiresAt: forecast.fetchedAt.addingTimeInterval(3 * 60 * 60),
      cacheState: cacheState,
      freshness: freshness,
      missingState: missingState,
      failureReason: fetchFailure,
      attribution: "Weather data by Open-Meteo.com（数値予報）",
      termsURL: URL(string: "https://open-meteo.com/en/terms")
    )
    let snapshot = ExtremeWeatherDashboardSnapshot(
      location: location,
      generatedAt: now,
      horizonEndsAt: horizon,
      hazards: hazards.sorted { lhs, rhs in
        if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
        return (lhs.peaksAt ?? .distantFuture) < (rhs.peaksAt ?? .distantFuture)
      },
      clearedHazards: cleared,
      metadata: metadata,
      mostImportantTime: hazards.max(by: { $0.severity < $1.severity })?.peaksAt
    )
    saveSnapshot(snapshot)
    return snapshot
  }

  private static func evaluate(
    values: [LocationHazardForecast.HourlyValue],
    locationName: String,
    confidence: HazardConfidence
  ) -> [ExtremeHazardEvent] {
    guard !values.isEmpty else { return [] }
    var events: [ExtremeHazardEvent] = []

    if let event = event(
      kind: .heavyRain,
      values: values,
      locationName: locationName,
      confidence: confidence,
      metric: { $0.precipitationMM },
      severity: rainSeverity,
      evidence: { String(format: "最大1時間降水量 %.1f mm", $0) }
    ) { events.append(event) }

    if let event = event(
      kind: .strongWind,
      values: values,
      locationName: locationName,
      confidence: confidence,
      metric: { $0.windGustMS ?? $0.windSpeedMS },
      severity: windSeverity,
      evidence: { String(format: "最大瞬間風速の目安 %.1f m/s", $0) }
    ) { events.append(event) }

    if let event = event(
      kind: .extremeHeat,
      values: values,
      locationName: locationName,
      confidence: confidence,
      metric: { $0.apparentTemperatureC ?? $0.temperatureC },
      severity: heatSeverity,
      evidence: { String(format: "最高体感気温 %.1f℃", $0) }
    ) { events.append(event) }

    if let event = event(
      kind: .coldWave,
      values: values,
      locationName: locationName,
      confidence: confidence,
      metric: { $0.temperatureC.map { -$0 } },
      severity: coldSeverity,
      evidence: { String(format: "最低気温 %.1f℃", -$0) }
    ) { events.append(event) }

    if let event = event(
      kind: .snowfall,
      values: values,
      locationName: locationName,
      confidence: confidence,
      metric: { $0.snowfallCM },
      severity: snowSeverity,
      evidence: { String(format: "最大1時間降雪量 %.1f cm", $0) }
    ) { events.append(event) }

    let thunderValues = values.filter { value in
      guard let code = value.weatherCode else { return false }
      return code == 95 || code == 96 || code == 99
    }
    if let first = thunderValues.first, let last = thunderValues.last {
      events.append(ExtremeHazardEvent(
        kind: .thunder,
        severity: thunderValues.contains(where: { $0.weatherCode == 96 || $0.weatherCode == 99 }) ? .warning : .caution,
        confidence: confidence,
        startsAt: first.date,
        peaksAt: first.date,
        endsAt: last.date.addingTimeInterval(60 * 60),
        affectedLocation: locationName,
        evidence: "数値予報の天気コードで雷雨を予測",
        change: .unchanged
      ))
    }
    return events
  }

  private static func event(
    kind: ExtremeHazardKind,
    values: [LocationHazardForecast.HourlyValue],
    locationName: String,
    confidence: HazardConfidence,
    metric: (LocationHazardForecast.HourlyValue) -> Double?,
    severity: (Double) -> HazardSeverity,
    evidence: (Double) -> String
  ) -> ExtremeHazardEvent? {
    let candidates = values.compactMap { value -> (LocationHazardForecast.HourlyValue, Double, HazardSeverity)? in
      guard let amount = metric(value) else { return nil }
      let level = severity(amount)
      guard level > .none else { return nil }
      return (value, amount, level)
    }
    guard let peak = candidates.max(by: { lhs, rhs in
      if lhs.2 != rhs.2 { return lhs.2 < rhs.2 }
      return lhs.1 < rhs.1
    }), let first = candidates.first, let last = candidates.last else {
      return nil
    }
    return ExtremeHazardEvent(
      kind: kind,
      severity: peak.2,
      confidence: confidence,
      startsAt: first.0.date,
      peaksAt: peak.0.date,
      endsAt: last.0.date.addingTimeInterval(60 * 60),
      affectedLocation: locationName,
      evidence: evidence(peak.1),
      change: .unchanged
    )
  }

  private static func rainSeverity(_ value: Double) -> HazardSeverity {
    if value >= 50 { return .severe }
    if value >= 30 { return .warning }
    if value >= 10 { return .caution }
    if value >= 5 { return .attention }
    return .none
  }

  private static func windSeverity(_ value: Double) -> HazardSeverity {
    if value >= 35 { return .severe }
    if value >= 25 { return .warning }
    if value >= 17.2 { return .caution }
    if value >= 13.9 { return .attention }
    return .none
  }

  private static func heatSeverity(_ value: Double) -> HazardSeverity {
    if value >= 40 { return .severe }
    if value >= 35 { return .warning }
    if value >= 33 { return .caution }
    if value >= 30 { return .attention }
    return .none
  }

  private static func coldSeverity(_ invertedValue: Double) -> HazardSeverity {
    let value = -invertedValue
    if value <= -20 { return .severe }
    if value <= -10 { return .warning }
    if value <= -5 { return .caution }
    if value <= 0 { return .attention }
    return .none
  }

  private static func snowSeverity(_ value: Double) -> HazardSeverity {
    if value >= 10 { return .severe }
    if value >= 5 { return .warning }
    if value >= 2 { return .caution }
    if value >= 0.5 { return .attention }
    return .none
  }

  private static func change(for event: ExtremeHazardEvent, previous: ExtremeHazardEvent?) -> HazardChange {
    guard let previous else { return .new }
    if event.severity > previous.severity { return .increased }
    if event.severity < previous.severity { return .decreased }
    if event.confidence > previous.confidence { return .agreementIncreased }
    if event.confidence < previous.confidence { return .agreementDecreased }
    if let currentPeak = event.peaksAt, let previousPeak = previous.peaksAt,
       abs(currentPeak.timeIntervalSince(previousPeak)) >= 2 * 60 * 60 {
      return .timingChanged
    }
    return .unchanged
  }

  private static func saveForecast(_ forecast: LocationHazardForecast, location: MonitoringLocationSnapshot) {
    let cached = CachedForecast(location: location, forecast: forecast, savedAt: Date())
    guard let data = try? JSONEncoder().encode(cached) else { return }
    UserDefaults.standard.set(data, forKey: forecastCacheKey)
  }

  private static func cachedForecast(for location: MonitoringLocationSnapshot) -> CachedForecast? {
    guard let data = UserDefaults.standard.data(forKey: forecastCacheKey),
          let cached = try? JSONDecoder().decode(CachedForecast.self, from: data),
          abs(cached.location.latitude - location.latitude) < 0.02,
          abs(cached.location.longitude - location.longitude) < 0.02 else {
      return nil
    }
    return cached
  }

  private static func snapshotKey(for location: MonitoringLocationSnapshot) -> String {
    "\(snapshotCachePrefix).\(String(format: "%.2f", location.latitude)).\(String(format: "%.2f", location.longitude))"
  }

  private static func saveSnapshot(_ snapshot: ExtremeWeatherDashboardSnapshot) {
    guard let data = try? JSONEncoder().encode(snapshot) else { return }
    UserDefaults.standard.set(data, forKey: snapshotKey(for: snapshot.location))
  }

  private static func previousSnapshot(for location: MonitoringLocationSnapshot) -> ExtremeWeatherDashboardSnapshot? {
    guard let data = UserDefaults.standard.data(forKey: snapshotKey(for: location)) else { return nil }
    return try? JSONDecoder().decode(ExtremeWeatherDashboardSnapshot.self, from: data)
  }
}

private enum ExtremeWeatherDashboardError: LocalizedError {
  case noUsableData(String)
  case expiredTemporaryLocation

  var errorDescription: String? {
    switch self {
    case .noUsableData(let detail):
      "24時間予報を取得できず、利用可能な保存データもありません。安全とは判定しません。\n\(detail)"
    case .expiredTemporaryLocation:
      "一時監視地点の有効期限が切れています。地点を選び直してください。"
    }
  }
}
