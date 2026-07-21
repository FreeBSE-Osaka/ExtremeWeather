import Foundation

struct AlertSignal: Identifiable, Sendable {
  var id: String
  var rule: AlertRuleKind
  var title: String
  var detail: String
  var systemImage: String
  var priority: AlertPriority
  var confidence: Double = 0.7
  var isObserved: Bool = false
  var validUntil: Date? = nil

  static func build(
    from storms: [StormSummary],
    locationForecast: LocationHazardForecast?,
    compositeGenesisAssessment: TropicalGenesisAssessment?,
    rules: AlertRuleSettings
  ) -> [AlertSignal] {
    var signals: [AlertSignal] = []

    let officialStorms = storms.filter {
      [.tropicalDepression, .tropicalStorm, .typhoon].contains($0.officialStatus)
    }
    if !officialStorms.isEmpty {
      signals.append(AlertSignal(
        id: "official-active",
        rule: .officialActive,
        title: "番号付き警報あり",
        detail: rules.officialActive
          ? officialStorms.map(\.displayName).joined(separator: " / ")
          : "通知対象から外しています。",
        systemImage: "tropicalstorm",
        priority: .high,
        confidence: 1,
        isObserved: true
      ))
    }

    let highInvests = storms.filter {
      $0.officialStatus == .invest && $0.publicHeadline.uppercased().contains("HIGH")
    }
    if !highInvests.isEmpty {
      signals.append(AlertSignal(
        id: "invest-high",
        rule: .investHigh,
        title: "発達可能性: 高",
        detail: rules.investHigh
          ? highInvests.map(\.displayName).joined(separator: " / ")
          : "通知対象から外しています。",
        systemImage: "bolt",
        priority: .high,
        confidence: 1,
        isObserved: true
      ))
    }

    let intensityNames = storms.filter { storm in
      (storm.maximumWindMS ?? 0) >= 25 || (storm.centralPressureHPa ?? 1_010) <= 990
    }.map(\.displayName)
    if !intensityNames.isEmpty {
      signals.append(AlertSignal(
        id: "intensity-watch",
        rule: .intensityChange,
        title: "勢力変化監視",
        detail: rules.intensityChange
          ? intensityNames.joined(separator: " / ")
          : "通知対象から外しています。",
        systemImage: "arrow.triangle.2.circlepath",
        priority: .medium,
        confidence: 0.85,
        isObserved: true
      ))
    }

    let marineNames = storms.filter { $0.riskTags.contains(.marine) }.map(\.displayName)
    if !marineNames.isEmpty {
      signals.append(AlertSignal(
        id: "marine-watch",
        rule: .marineWatch,
        title: "海況監視",
        detail: rules.marineWatch
          ? marineNames.joined(separator: " / ")
          : "通知対象から外しています。",
        systemImage: "water.waves",
        priority: .medium,
        confidence: 0.75,
        isObserved: true
      ))
    }

    if let genesis = compositeGenesisAssessment ?? genesisAssessment(from: storms) {
      signals.append(AlertSignal(
        id: "genesis-probability",
        rule: .genesisProbability,
        title: "発生兆候 \(genesis.probability)%（\(genesis.level)）",
        detail: rules.genesisProbability ? genesis.detail : "通知対象から外しています。",
        systemImage: "hurricane",
        priority: genesis.probability >= 60 ? .high : .medium,
        confidence: Double(genesis.probability) / 100
      ))
    }

    if let hottest = locationForecast?.hottestDay, hottest.maximumTemperatureC >= 35 {
      signals.append(AlertSignal(
        id: "extreme-heat-\(hottest.id.timeIntervalSince1970)",
        rule: .extremeHeat,
        title: String(format: "猛暑日予想 %.1f℃", hottest.maximumTemperatureC),
        detail: rules.extremeHeat
          ? "\(hottest.date.formatted(date: .abbreviated, time: .omitted))に35℃以上となる可能性があります。"
          : "通知対象から外しています。",
        systemImage: "thermometer.high",
        priority: .high,
        confidence: 0.8,
        validUntil: hottest.date.addingTimeInterval(24 * 3_600)
      ))
    }

    if let snowiest = locationForecast?.snowiestDay, snowiest.snowfallCM >= 1 {
      signals.append(AlertSignal(
        id: "snow-\(snowiest.id.timeIntervalSince1970)",
        rule: .coldWaveSnow,
        title: snowiest.snowfallCM >= 10 ? "大雪候補" : "降雪候補",
        detail: rules.coldWaveSnow
          ? String(
              format: "%@に降雪 %.1fcm予想。積雪・路面影響を監視します。",
              snowiest.date.formatted(date: .abbreviated, time: .omitted),
              snowiest.snowfallCM
            )
          : "通知対象から外しています。",
        systemImage: "snowflake",
        priority: snowiest.snowfallCM >= 10 ? .high : .medium,
        confidence: snowiest.snowfallCM >= 10 ? 0.85 : 0.65,
        validUntil: snowiest.date.addingTimeInterval(24 * 3_600)
      ))
    }

    if rules.suddenRain {
      signals.append(AlertSignal(
        id: "sudden-rain-ready",
        rule: .suddenRain,
        title: "豪雨10分前監視 有効",
        detail: "JMA高解像度降水ナウキャストの10分先雨域を使い、接近確率を低・中・高と百分率で判定します。",
        systemImage: "cloud.bolt.rain",
        priority: .low,
        confidence: 0
      ))
    }

    if signals.isEmpty {
      signals.append(AlertSignal(
        id: "quiet",
        rule: .none,
        title: "強い通知候補なし",
        detail: "現在の取得範囲では、即時通知候補はありません。",
        systemImage: "checkmark.circle",
        priority: .low,
        confidence: 1,
        isObserved: true
      ))
    }
    return signals
  }

  private static func genesisAssessment(from storms: [StormSummary]) -> TropicalGenesisAssessment? {
    let candidates = storms.filter { [.watch, .invest].contains($0.officialStatus) }
    guard !candidates.isEmpty else { return nil }
    let scored = candidates.map { storm -> (StormSummary, Int) in
      let headline = storm.publicHeadline.uppercased()
      if headline.contains("HIGH") { return (storm, 80) }
      if headline.contains("MEDIUM") { return (storm, 50) }
      if headline.contains("LOW") { return (storm, 25) }
      return (storm, storm.officialStatus == .invest ? 35 : 20)
    }
    guard let strongest = scored.max(by: { $0.1 < $1.1 }) else { return nil }
    let level = strongest.1 >= 60 ? "高" : strongest.1 >= 35 ? "中" : "低"
    return TropicalGenesisAssessment(
      probability: strongest.1,
      level: level,
      detail: "\(strongest.0.displayName)。公式擾乱情報を基準にした暫定値で、衛星・モデル複合確率は解析更新時に上書きします。",
      latitude: strongest.0.latitude,
      longitude: strongest.0.longitude
    )
  }
}

struct AlertRuleSettings: Sendable {
  var officialActive: Bool
  var investHigh: Bool
  var intensityChange: Bool
  var marineWatch: Bool
  var genesisProbability: Bool
  var extremeHeat: Bool
  var suddenRain: Bool
  var coldWaveSnow: Bool

  static func current(defaults: UserDefaults = .standard) -> AlertRuleSettings {
    func enabled(_ key: String, default fallback: Bool) -> Bool {
      defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }
    return AlertRuleSettings(
      officialActive: enabled("alertRule.officialActive", default: true),
      investHigh: enabled("alertRule.investHigh", default: true),
      intensityChange: enabled("alertRule.intensityChange", default: true),
      marineWatch: enabled("alertRule.marineWatch", default: false),
      genesisProbability: enabled("alertRule.genesisProbability", default: true),
      extremeHeat: enabled("alertRule.extremeHeat", default: true),
      suddenRain: enabled("alertRule.suddenRain", default: true),
      coldWaveSnow: enabled("alertRule.coldWaveSnow", default: true)
    )
  }

  func isEnabled(_ rule: AlertRuleKind) -> Bool {
    switch rule {
    case .officialActive: officialActive
    case .investHigh: investHigh
    case .intensityChange: intensityChange
    case .marineWatch: marineWatch
    case .genesisProbability: genesisProbability
    case .extremeHeat: extremeHeat
    case .suddenRain: suddenRain
    case .coldWaveSnow: coldWaveSnow
    case .none: true
    }
  }
}

enum AlertRuleKind: String, Codable, Sendable {
  case officialActive
  case investHigh
  case intensityChange
  case marineWatch
  case genesisProbability
  case extremeHeat
  case suddenRain
  case coldWaveSnow
  case none

  var title: String {
    switch self {
    case .officialActive: "番号付き警報・台風/熱低"
    case .investHigh: "24時間発達可能性"
    case .intensityChange: "勢力変化"
    case .marineWatch: "海況"
    case .genesisProbability: "発生兆候"
    case .extremeHeat: "猛暑"
    case .suddenRain: "豪雨・雷雨"
    case .coldWaveSnow: "降雪・大雪"
    case .none: "状態確認"
    }
  }
}

enum AlertPriority: Int, Codable, Comparable, Sendable {
  case low = 1
  case medium = 2
  case high = 3

  static func < (lhs: AlertPriority, rhs: AlertPriority) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  var title: String {
    switch self {
    case .high: "高"
    case .medium: "中"
    case .low: "低"
    }
  }
}
