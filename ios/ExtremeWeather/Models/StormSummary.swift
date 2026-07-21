import Foundation

struct StormSummary: Identifiable, Hashable, Codable, Sendable {
  var id: String
  var displayName: String
  var basin: String
  var officialStatus: OfficialStatus
  var latitude: Double?
  var longitude: Double?
  var centralPressureHPa: Int?
  var maximumWindMS: Int?
  var movement: String?
  var publicHeadline: String
  var updatedAt: Date
  var riskTags: [RiskTag]

  var basinTitle: String {
    switch basin.uppercased() {
    case "WPAC":
      return "西太平洋"
    default:
      return basin
    }
  }

  static let previewCases: [StormSummary] = [
    StormSummary(
      id: "wpac-07w-mekkhala",
      displayName: "台風7号 メーカラー",
      basin: "WPAC",
      officialStatus: .typhoon,
      latitude: 18.9,
      longitude: 125.2,
      centralPressureHPa: 925,
      maximumWindMS: 45,
      movement: "北西",
      publicHeadline: "公式進路と海況・交通影響を継続監視。",
      updatedAt: .now,
      riskTags: [.marine, .aviation, .rapidChange]
    ),
    StormSummary(
      id: "wpac-watch-08w",
      displayName: "西太平洋 監視エリア",
      basin: "WPAC",
      officialStatus: .watch,
      latitude: nil,
      longitude: nil,
      centralPressureHPa: nil,
      maximumWindMS: nil,
      movement: nil,
      publicHeadline: "監視中の擾乱。公式には台風扱いしない。",
      updatedAt: .now.addingTimeInterval(-3600),
      riskTags: [.modelSpread]
    )
  ]
}

enum OfficialStatus: String, Hashable, Codable, Sendable {
  case watch
  case invest
  case tropicalDepression
  case tropicalStorm
  case typhoon
  case extratropical

  var title: String {
    switch self {
    case .watch: "監視中"
    case .invest: "熱帯擾乱"
    case .tropicalDepression: "熱帯低気圧"
    case .tropicalStorm: "熱帯暴風"
    case .typhoon: "台風"
    case .extratropical: "温帯低気圧"
    }
  }

  var internationalTitle: String {
    switch self {
    case .watch: "Watch"
    case .invest: "Invest"
    case .tropicalDepression: "Tropical Depression (TD)"
    case .tropicalStorm: "Tropical Storm (TS)"
    case .typhoon: "Typhoon"
    case .extratropical: "Extratropical Cyclone"
    }
  }
}

enum RiskTag: String, Hashable, Codable, CaseIterable, Sendable {
  case marine
  case aviation
  case heavyRain
  case strongWind
  case rapidChange
  case modelSpread

  var title: String {
    switch self {
    case .marine: "海況"
    case .aviation: "航空"
    case .heavyRain: "大雨"
    case .strongWind: "強風"
    case .rapidChange: "急変"
    case .modelSpread: "モデル差"
    }
  }

  var englishTitle: String {
    switch self {
    case .marine: "Marine"
    case .aviation: "Aviation"
    case .heavyRain: "Heavy Rain"
    case .strongWind: "Strong Wind"
    case .rapidChange: "Rapid Change"
    case .modelSpread: "Model Spread"
    }
  }

  var systemImage: String {
    switch self {
    case .marine: "water.waves"
    case .aviation: "airplane"
    case .heavyRain: "cloud.heavyrain"
    case .strongWind: "wind"
    case .rapidChange: "arrow.triangle.2.circlepath"
    case .modelSpread: "point.3.connected.trianglepath.dotted"
    }
  }
}
