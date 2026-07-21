import Foundation

struct TyphoonScenarioFactorInput: Codable, Equatable, Hashable {
  var id: String
  var title: String
  var level: String
}

struct TyphoonScenarioInput: Codable, Equatable, Hashable {
  var stormID: String
  var adtVmaxKT: Double?
  var adtPressureHPa: Double?
  var sceneType: String?
  var eyeStatus: String
  var jtwcDiscussionAvailable: Bool
  var factors: [TyphoonScenarioFactorInput]

  var signature: String {
    let factorText = factors.map { "\($0.id):\($0.level)" }.joined(separator: "|")
    return "\(stormID)|\(adtVmaxKT ?? -1)|\(adtPressureHPa ?? -1)|\(sceneType ?? "-")|\(factorText)"
  }
}

enum TyphoonScenarioConfidence: String, Codable {
  case low
  case medium
  case high

  var title: String {
    switch self {
    case .low: "低"
    case .medium: "中"
    case .high: "高"
    }
  }
}

struct TyphoonHorizonOutlook: Identifiable, Equatable {
  var id: Int { hours }
  var hours: Int
  var tendency: String
  var note: String
}

struct TyphoonIntensityScenario: Identifiable, Equatable {
  enum Kind: String {
    case strengthening
    case maintenance
    case weakening

    var title: String {
      switch self {
      case .strengthening: "強化シナリオ"
      case .maintenance: "維持シナリオ"
      case .weakening: "弱化シナリオ"
      }
    }

    var systemImage: String {
      switch self {
      case .strengthening: "arrow.up.right"
      case .maintenance: "arrow.right"
      case .weakening: "arrow.down.right"
      }
    }
  }

  var id: Kind { kind }
  var kind: Kind
  var condition: String
  var support: String
}

struct TyphoonStructureHistoryChange: Identifiable, Equatable {
  var id: Int { hours }
  var hours: Int
  var summary: String
  var hasComparison: Bool
}

struct TyphoonEnvironmentFactorAssessment: Identifiable, Equatable {
  var id: String
  var title: String
  var status: String
  var trend: String
  var detail: String
  var hasData: Bool
}

struct TyphoonScenarioOutlook: Equatable {
  var dataStatus: String
  var confidence: TyphoonScenarioConfidence
  var basis: [String]
  var horizons: [TyphoonHorizonOutlook]
  var scenarios: [TyphoonIntensityScenario]
  var environmentFactors: [TyphoonEnvironmentFactorAssessment]
  var modelAgreement: String
  var previousRunChange: String
  var rapidIntensification: String
  var structureSummary: [String]
  var historyChanges: [TyphoonStructureHistoryChange]
}
