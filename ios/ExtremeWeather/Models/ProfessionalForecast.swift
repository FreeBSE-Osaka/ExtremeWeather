import Foundation

enum ProfessionalForecastMode: String, CaseIterable, Codable, Identifiable, Sendable {
  case flash
  case standard
  case expert
  case typhoon
  case heavyRain
  case coldAndSnow
  case regional3D

  var id: String { rawValue }

  var title: String {
    switch self {
    case .flash: "30秒速報"
    case .standard: "2分解説"
    case .expert: "5分専門解説"
    case .typhoon: "台風特別解説"
    case .heavyRain: "豪雨特別解説"
    case .coldAndSnow: "寒波・大雪解説"
    case .regional3D: "3D遊覧付き解説"
    }
  }

  var systemImage: String {
    switch self {
    case .flash: "bolt.fill"
    case .standard: "text.bubble"
    case .expert: "doc.text.magnifyingglass"
    case .typhoon: "tropicalstorm"
    case .heavyRain: "cloud.heavyrain.fill"
    case .coldAndSnow: "snowflake"
    case .regional3D: "cube.transparent"
    }
  }
}

enum ForecastFactKind: String, Codable, Sendable {
  case observation = "現在観測"
  case official = "公式情報"
  case numericalForecast = "数値予報"
  case aiModel = "AIモデル"
  case ensemble = "アンサンブル"
}

struct ProfessionalForecastFact: Identifiable, Codable, Equatable, Sendable {
  var id: String
  var kind: ForecastFactKind
  var label: String
  var value: String
  var sourceName: String
  var dataTime: Date?
  var confidence: String
  var isAvailable: Bool
}

struct ProfessionalForecastEvidence: Identifiable, Codable, Equatable, Sendable {
  var id: String
  var dataName: String
  var sourceName: String
  var dataTime: Date?
  var reason: String
  var confidence: String
  var uncertainty: String
  var change: String
}

enum ForecastTourCue: String, Codable, Sendable {
  case overview
  case cyclone
  case monitoringLocation
  case clouds
  case precipitation
  case forecastTime
}

struct ProfessionalForecastSection: Identifiable, Codable, Equatable, Sendable {
  var id: String
  var title: String
  var text: String
  var evidence: [ProfessionalForecastEvidence]
  var tourCue: ForecastTourCue?
  var forecastHour: Int?
}

struct ProfessionalForecastBriefing: Identifiable, Codable, Equatable, Sendable {
  var id: String
  var mode: ProfessionalForecastMode
  var locationName: String
  var latitude: Double
  var longitude: Double
  var generatedAt: Date
  var validUntil: Date
  var isStale: Bool
  var generatorLabel: String
  var facts: [ProfessionalForecastFact]
  var sections: [ProfessionalForecastSection]

  var narrationText: String {
    sections.map { "\($0.title)。\($0.text)" }.joined(separator: "\n")
  }
}
