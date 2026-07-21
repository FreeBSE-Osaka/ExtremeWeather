import Foundation

enum ProfessionalForecastService {
  static func load(
    mode: ProfessionalForecastMode,
    location: MonitoringLocationSnapshot,
    storms: [StormSummary]
  ) async throws -> ProfessionalForecastBriefing {
    let dashboard = try await ExtremeWeatherDashboardService.load(for: location)
    guard dashboard.metadata.missingState != .missing else {
      throw ProfessionalForecastError.missingRequiredData
    }

    let briefing = compose(mode: mode, dashboard: dashboard, storms: storms)
    save(briefing)
    return briefing
  }

  static func cached(
    mode: ProfessionalForecastMode,
    location: MonitoringLocationSnapshot
  ) -> ProfessionalForecastBriefing? {
    let url = cacheURL(mode: mode, location: location)
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(ProfessionalForecastBriefing.self, from: data)
  }

  private static func compose(
    mode: ProfessionalForecastMode,
    dashboard: ExtremeWeatherDashboardSnapshot,
    storms: [StormSummary]
  ) -> ProfessionalForecastBriefing {
    let metadata = dashboard.metadata
    let activeStorms = storms.filter {
      [.tropicalDepression, .tropicalStorm, .typhoon].contains($0.officialStatus)
    }
    let facts = makeFacts(dashboard: dashboard, activeStorms: activeStorms)
    let sections = makeSections(mode: mode, dashboard: dashboard, activeStorms: activeStorms)
    let validity = min(dashboard.horizonEndsAt, metadata.expiresAt ?? dashboard.horizonEndsAt)
    return ProfessionalForecastBriefing(
      id: "\(dashboard.location.id)-\(mode.rawValue)-\(Int(dashboard.generatedAt.timeIntervalSince1970))",
      mode: mode,
      locationName: dashboard.location.name,
      latitude: dashboard.location.latitude,
      longitude: dashboard.location.longitude,
      generatedAt: dashboard.generatedAt,
      validUntil: validity,
      isStale: metadata.freshness == .stale || Date() > validity,
      generatorLabel: "アプリ内定型整理（外部AI未使用）",
      facts: facts,
      sections: sections
    )
  }

  private static func makeFacts(
    dashboard: ExtremeWeatherDashboardSnapshot,
    activeStorms: [StormSummary]
  ) -> [ProfessionalForecastFact] {
    let metadata = dashboard.metadata
    var facts: [ProfessionalForecastFact] = [
      ProfessionalForecastFact(
        id: "current-observation",
        kind: .observation,
        label: "監視地点の現在観測",
        value: "この解説では未接続",
        sourceName: "観測値未取得",
        dataTime: nil,
        confidence: "判定対象外",
        isAvailable: false
      ),
      ProfessionalForecastFact(
        id: "numerical-source",
        kind: .numericalForecast,
        label: "24時間予報",
        value: dashboard.hazards.isEmpty ? "顕著な危険現象なし" : "危険現象 \(dashboard.hazards.count)件",
        sourceName: metadata.sourceName,
        dataTime: metadata.dataTime ?? metadata.fetchedAt,
        confidence: dashboard.hazards.first?.confidence.title ?? "判定可能",
        isAvailable: true
      ),
      ProfessionalForecastFact(
        id: "official-storms",
        kind: .official,
        label: "西太平洋の公式熱帯擾乱",
        value: activeStorms.isEmpty ? "番号付き台風・熱帯低気圧なし" : activeStorms.map(\.displayName).joined(separator: "、"),
        sourceName: activeStorms.isEmpty ? "JTWC・気象庁取得結果" : "JTWC・気象庁",
        dataTime: activeStorms.map(\.updatedAt).max(),
        confidence: "公式情報",
        isAvailable: true
      ),
      ProfessionalForecastFact(
        id: "ai-model",
        kind: .aiModel,
        label: "AIモデル",
        value: "この解説では未使用",
        sourceName: "未接続",
        dataTime: nil,
        confidence: "対象外",
        isAvailable: false
      ),
      ProfessionalForecastFact(
        id: "ensemble",
        kind: .ensemble,
        label: "アンサンブル",
        value: "この解説では未使用",
        sourceName: "未接続",
        dataTime: nil,
        confidence: "対象外",
        isAvailable: false
      )
    ]
    facts.append(contentsOf: dashboard.hazards.map { hazard in
      ProfessionalForecastFact(
        id: "hazard-\(hazard.id)",
        kind: .numericalForecast,
        label: hazard.kind.title,
        value: hazard.evidence,
        sourceName: metadata.sourceName,
        dataTime: hazard.peaksAt,
        confidence: hazard.confidence.title,
        isAvailable: true
      )
    })
    return facts
  }

  private static func makeSections(
    mode: ProfessionalForecastMode,
    dashboard: ExtremeWeatherDashboardSnapshot,
    activeStorms: [StormSummary]
  ) -> [ProfessionalForecastSection] {
    let hazards = filteredHazards(mode: mode, hazards: dashboard.hazards)
    let metadata = dashboard.metadata
    let opening = openingText(mode: mode, dashboard: dashboard, activeStorms: activeStorms)
    var sections = [ProfessionalForecastSection(
      id: "overview",
      title: "概況",
      text: opening,
      evidence: [evidence(
        dataName: metadata.datasetName,
        metadata: metadata,
        reason: "監視地点の今後24時間と公式熱帯擾乱を機械的に整理",
        confidence: hazards.first?.confidence.title ?? "判定可能",
        change: hazards.first?.change.title ?? "大きな変化なし"
      )],
      tourCue: .overview,
      forecastHour: 0
    )]

    for hazard in hazards.prefix(sectionLimit(for: mode)) {
      sections.append(ProfessionalForecastSection(
        id: "hazard-\(hazard.id)",
        title: hazard.kind.title,
        text: hazardText(hazard),
        evidence: [evidence(
          dataName: metadata.datasetName,
          metadata: metadata,
          reason: hazard.evidence,
          confidence: hazard.confidence.title,
          change: hazard.change.title
        )],
        tourCue: tourCue(for: hazard.kind),
        forecastHour: forecastHour(for: hazard.peaksAt, generatedAt: dashboard.generatedAt)
      ))
    }

    if mode == .typhoon || mode == .expert || mode == .regional3D {
      sections.append(ProfessionalForecastSection(
        id: "official-cyclones",
        title: "公式台風情報",
        text: activeStorms.isEmpty
          ? "取得できた公式情報の範囲では、番号付き台風または熱帯低気圧は確認されていません。"
          : activeStorms.map { stormText($0) }.joined(separator: " "),
        evidence: activeStorms.map { storm in
          ProfessionalForecastEvidence(
            id: "storm-\(storm.id)",
            dataName: storm.displayName,
            sourceName: "JTWC・気象庁統合表示",
            dataTime: storm.updatedAt,
            reason: storm.publicHeadline,
            confidence: "公式情報",
            uncertainty: "進路・強度は今後の公式更新で変わる可能性があります。",
            change: "公式更新を優先"
          )
        },
        tourCue: .cyclone,
        forecastHour: 0
      ))
    }

    if mode != .flash {
      sections.append(ProfessionalForecastSection(
        id: "limitations",
        title: "不確実性と確認事項",
        text: limitationText(metadata: metadata),
        evidence: [evidence(
          dataName: metadata.datasetName,
          metadata: metadata,
          reason: "データ鮮度・欠損状態を確認",
          confidence: metadata.missingState == .complete ? "欠損なし" : "一部欠損",
          change: metadata.cacheState.title
        )],
        tourCue: nil,
        forecastHour: nil
      ))
    }
    return sections
  }

  private static func openingText(
    mode: ProfessionalForecastMode,
    dashboard: ExtremeWeatherDashboardSnapshot,
    activeStorms: [StormSummary]
  ) -> String {
    let hazardText = dashboard.hazards.isEmpty
      ? "今後24時間に顕著な危険現象は検出されていません"
      : "今後24時間の主な対象は、\(dashboard.hazards.map { $0.kind.title }.joined(separator: "、"))です"
    let stormText = activeStorms.isEmpty
      ? "番号付きの台風・熱帯低気圧は確認されていません"
      : "公式情報では、\(activeStorms.map(\.displayName).joined(separator: "、"))を監視中です"
    return "\(dashboard.location.name)の解説です。\(hazardText)。\(stormText)。"
  }

  private static func hazardText(_ hazard: ExtremeHazardEvent) -> String {
    let timing: String
    if let peak = hazard.peaksAt {
      timing = "最も注意する時刻は\(format(peak))です。"
    } else {
      timing = "注意時刻は確定できません。"
    }
    return "\(hazard.affectedLocation)では、危険度は\(hazard.severity.title)、確信度は\(hazard.confidence.title)です。\(hazard.evidence)。\(timing)前回比は\(hazard.change.title)です。"
  }

  private static func stormText(_ storm: StormSummary) -> String {
    var values = ["\(storm.displayName)は\(storm.officialStatus.title)です。"]
    if let pressure = storm.centralPressureHPa { values.append("中心気圧は\(pressure)ヘクトパスカル。") }
    if let wind = storm.maximumWindMS { values.append("最大風速は毎秒\(wind)メートル。") }
    values.append(storm.publicHeadline)
    return values.joined()
  }

  private static func limitationText(metadata: WeatherDatasetMetadata) -> String {
    var text = "この文章はアプリが固定した数値と判定を定型文へ並べたもので、外部AIは使用していません。公式の警報・注意報を置き換えるものではありません。"
    if metadata.freshness == .stale { text += " 使用データが古いため、最新情報を再取得してください。" }
    if metadata.missingState != .complete { text += " データに欠損があり、判断を保留する部分があります。" }
    return text
  }

  private static func filteredHazards(
    mode: ProfessionalForecastMode,
    hazards: [ExtremeHazardEvent]
  ) -> [ExtremeHazardEvent] {
    switch mode {
    case .heavyRain:
      hazards.filter { [.heavyRain, .thunder].contains($0.kind) }
    case .coldAndSnow:
      hazards.filter { [.coldWave, .snowfall, .snowCover].contains($0.kind) }
    case .typhoon:
      hazards.filter { [.typhoon, .tropicalDepression, .tropicalDisturbance, .strongWind, .highWaves, .stormSurge].contains($0.kind) }
    default:
      hazards
    }
  }

  private static func sectionLimit(for mode: ProfessionalForecastMode) -> Int {
    switch mode {
    case .flash: 1
    case .standard: 3
    case .expert, .regional3D: 8
    case .typhoon, .heavyRain, .coldAndSnow: 5
    }
  }

  private static func tourCue(for kind: ExtremeHazardKind) -> ForecastTourCue {
    switch kind {
    case .heavyRain, .thunder: .precipitation
    case .typhoon, .tropicalDepression, .tropicalDisturbance, .highWaves, .stormSurge: .cyclone
    default: .monitoringLocation
    }
  }

  private static func forecastHour(for date: Date?, generatedAt: Date) -> Int? {
    guard let date else { return nil }
    return max(Int((date.timeIntervalSince(generatedAt) / 3_600).rounded()), 0)
  }

  private static func evidence(
    dataName: String,
    metadata: WeatherDatasetMetadata,
    reason: String,
    confidence: String,
    change: String
  ) -> ProfessionalForecastEvidence {
    ProfessionalForecastEvidence(
      id: "\(dataName)-\(reason)",
      dataName: dataName,
      sourceName: metadata.sourceName,
      dataTime: metadata.dataTime ?? metadata.fetchedAt,
      reason: reason,
      confidence: confidence,
      uncertainty: metadata.failureReason ?? (metadata.missingState == .complete ? "数値予報固有の不確実性があります。" : "一部データが欠損しています。"),
      change: change
    )
  }

  private static func save(_ briefing: ProfessionalForecastBriefing) {
    guard let data = try? JSONEncoder().encode(briefing) else { return }
    try? data.write(to: cacheURL(mode: briefing.mode, locationID: briefing.locationName), options: .atomic)
  }

  private static func cacheURL(
    mode: ProfessionalForecastMode,
    location: MonitoringLocationSnapshot
  ) -> URL {
    cacheURL(mode: mode, locationID: location.name)
  }

  private static func cacheURL(mode: ProfessionalForecastMode, locationID: String) -> URL {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let directory = base.appendingPathComponent("ProfessionalForecast", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let safeLocation = locationID.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
    return directory.appendingPathComponent("\(safeLocation)-\(mode.rawValue).json")
  }

  private static func format(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "M月d日H時"
    return formatter.string(from: date)
  }
}

enum ProfessionalForecastError: LocalizedError {
  case missingRequiredData

  var errorDescription: String? {
    switch self {
    case .missingRequiredData:
      "必要な数値予報が欠損しているため、専門解説を生成しません。"
    }
  }
}
