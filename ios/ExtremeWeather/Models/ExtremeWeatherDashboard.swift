import Foundation

enum WeatherDatasetKind: String, Codable, CaseIterable, Sendable {
  case official
  case observation
  case analysis
  case numericalForecast
  case aiForecast
  case appEstimate
  case aiSummary

  var title: String {
    switch self {
    case .official: "公式情報"
    case .observation: "観測"
    case .analysis: "解析"
    case .numericalForecast: "数値予報"
    case .aiForecast: "AI予報"
    case .appEstimate: "アプリ独自推定"
    case .aiSummary: "AI文章整理"
    }
  }
}

enum WeatherCacheState: String, Codable, Sendable {
  case network
  case revalidated
  case cachedFallback
  case unavailable

  var title: String {
    switch self {
    case .network: "オンライン取得"
    case .revalidated: "再検証済みキャッシュ"
    case .cachedFallback: "保存データで代替"
    case .unavailable: "取得不可"
    }
  }
}

enum WeatherFreshness: String, Codable, Sendable {
  case fresh
  case aging
  case stale
  case unknown

  var title: String {
    switch self {
    case .fresh: "最新"
    case .aging: "更新待ち"
    case .stale: "古い"
    case .unknown: "不明"
    }
  }
}

enum WeatherMissingState: String, Codable, Sendable {
  case complete
  case partial
  case missing

  var title: String {
    switch self {
    case .complete: "欠損なし"
    case .partial: "一部欠損"
    case .missing: "データなし"
    }
  }
}

struct WeatherDatasetMetadata: Codable, Equatable, Sendable {
  var sourceName: String
  var datasetName: String
  var kind: WeatherDatasetKind
  var dataTime: Date?
  var fetchedAt: Date
  var modelRunTime: Date?
  var validFrom: Date?
  var validUntil: Date?
  var expiresAt: Date?
  var cacheState: WeatherCacheState
  var freshness: WeatherFreshness
  var missingState: WeatherMissingState
  var failureReason: String?
  var attribution: String
  var termsURL: URL?
}

enum ExtremeHazardKind: String, Codable, Hashable, CaseIterable, Sendable {
  case typhoon
  case tropicalDepression
  case tropicalDisturbance
  case heavyRain
  case thunder
  case gust
  case strongWind
  case extremeHeat
  case coldWave
  case snowfall
  case snowCover
  case highWaves
  case stormSurge

  var title: String {
    switch self {
    case .typhoon: "台風"
    case .tropicalDepression: "熱帯低気圧"
    case .tropicalDisturbance: "熱帯擾乱"
    case .heavyRain: "豪雨"
    case .thunder: "雷"
    case .gust: "突風"
    case .strongWind: "暴風"
    case .extremeHeat: "猛暑"
    case .coldWave: "寒波"
    case .snowfall: "降雪"
    case .snowCover: "積雪"
    case .highWaves: "高波"
    case .stormSurge: "高潮"
    }
  }

  var systemImage: String {
    switch self {
    case .typhoon, .tropicalDepression, .tropicalDisturbance: "hurricane"
    case .heavyRain: "cloud.heavyrain.fill"
    case .thunder: "cloud.bolt.rain.fill"
    case .gust: "tornado"
    case .strongWind: "wind"
    case .extremeHeat: "thermometer.sun.fill"
    case .coldWave: "thermometer.snowflake"
    case .snowfall, .snowCover: "snowflake"
    case .highWaves: "water.waves"
    case .stormSurge: "water.waves.and.arrow.up"
    }
  }
}

enum HazardSeverity: Int, Codable, Comparable, CaseIterable, Sendable {
  case none = 0
  case attention = 1
  case caution = 2
  case warning = 3
  case severe = 4

  static func < (lhs: HazardSeverity, rhs: HazardSeverity) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  var title: String {
    switch self {
    case .none: "顕著なし"
    case .attention: "注意"
    case .caution: "警戒"
    case .warning: "厳重警戒"
    case .severe: "重大"
    }
  }
}

enum HazardConfidence: Int, Codable, Comparable, CaseIterable, Sendable {
  case low = 1
  case medium = 2
  case high = 3

  static func < (lhs: HazardConfidence, rhs: HazardConfidence) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  var title: String {
    switch self {
    case .low: "低"
    case .medium: "中"
    case .high: "高"
    }
  }
}

enum HazardChange: String, Codable, Sendable {
  case new
  case increased
  case decreased
  case timingChanged
  case agreementIncreased
  case agreementDecreased
  case cleared
  case unchanged
  case pendingInsufficientData

  var title: String {
    switch self {
    case .new: "新規発生"
    case .increased: "危険度上昇"
    case .decreased: "危険度低下"
    case .timingChanged: "注意時刻変更"
    case .agreementIncreased: "確信度上昇"
    case .agreementDecreased: "確信度低下"
    case .cleared: "解除"
    case .unchanged: "大きな変化なし"
    case .pendingInsufficientData: "データ不足で保留"
    }
  }
}

struct ExtremeHazardEvent: Identifiable, Codable, Equatable, Sendable {
  var id: String { kind.rawValue }
  var kind: ExtremeHazardKind
  var severity: HazardSeverity
  var confidence: HazardConfidence
  var startsAt: Date?
  var peaksAt: Date?
  var endsAt: Date?
  var affectedLocation: String
  var evidence: String
  var change: HazardChange
}

struct ExtremeWeatherDashboardSnapshot: Codable, Equatable, Sendable {
  var location: MonitoringLocationSnapshot
  var generatedAt: Date
  var horizonEndsAt: Date
  var hazards: [ExtremeHazardEvent]
  var clearedHazards: [ExtremeHazardEvent]
  var metadata: WeatherDatasetMetadata
  var mostImportantTime: Date?
}
