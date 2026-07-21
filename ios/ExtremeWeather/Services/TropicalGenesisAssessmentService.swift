import Foundation

struct TropicalGenesisAssessment: Equatable, Sendable {
  var probability: Int
  var level: String
  var detail: String
  var latitude: Double?
  var longitude: Double?
}

enum TropicalGenesisAssessmentService {
  static func assess(
    storms: [StormSummary],
    satellite: RegionalHimawariObservation?,
    modelSeries: RegionalWeatherSeries?
  ) -> TropicalGenesisAssessment? {
    let official = strongestOfficialSignal(storms)
    let model = strongestModelSignal(modelSeries)
    let focusLatitude = official?.storm.latitude ?? model?.candidate.latitude
    let focusLongitude = official?.storm.longitude ?? model?.candidate.longitude
    let satelliteScore: Int?
    if let satellite, let focusLatitude, let focusLongitude {
      satelliteScore = organizedCloudScore(
        satellite,
        latitude: focusLatitude,
        longitude: focusLongitude
      )
    } else {
      satelliteScore = nil
    }

    var weightedScore = 0.0
    var totalWeight = 0.0
    var components: [String] = []
    if let official {
      weightedScore += Double(official.score) * 0.50
      totalWeight += 0.50
      components.append("公式情報 \(official.score)%")
    }
    if let model {
      let score = Int((model.candidate.confidence * 100).rounded())
      weightedScore += Double(score) * 0.30
      totalWeight += 0.30
      components.append("GFS構造 \(score)% (+\(model.hour)h)")
    }
    if let satelliteScore {
      weightedScore += Double(satelliteScore) * 0.20
      totalWeight += 0.20
      components.append("ひまわり雲組織化 \(satelliteScore)%")
    }
    guard totalWeight > 0 else { return nil }

    // Missing evidence must not be silently promoted by normalizing to 100%.
    let evidenceCoverage = min(totalWeight / 0.80, 1)
    let normalized = weightedScore / totalWeight
    let probability = Int((normalized * (0.72 + 0.28 * evidenceCoverage)).rounded())
    guard probability >= 18 else { return nil }
    let level = probability >= 60 ? "高" : probability >= 35 ? "中" : "低"
    let coverage = totalWeight >= 0.75 ? "3系統" : totalWeight >= 0.45 ? "2系統" : "1系統"
    return TropicalGenesisAssessment(
      probability: min(max(probability, 0), 95),
      level: level,
      detail: "\(components.joined(separator: " / "))。\(coverage)の証拠を合成した端末内推定で、公式発生確率ではありません。",
      latitude: focusLatitude,
      longitude: focusLongitude
    )
  }

  private static func strongestOfficialSignal(
    _ storms: [StormSummary]
  ) -> (storm: StormSummary, score: Int)? {
    storms.compactMap { storm -> (StormSummary, Int)? in
      guard [.watch, .invest].contains(storm.officialStatus) else { return nil }
      let headline = storm.publicHeadline.uppercased()
      let score: Int
      if headline.contains("HIGH") { score = 82 }
      else if headline.contains("MEDIUM") { score = 55 }
      else if headline.contains("LOW") { score = 28 }
      else { score = storm.officialStatus == .invest ? 38 : 22 }
      return (storm, score)
    }.max(by: { $0.1 < $1.1 })
  }

  private static func strongestModelSignal(
    _ series: RegionalWeatherSeries?
  ) -> (candidate: RegionalTropicalCycloneCandidate, hour: Int)? {
    series?.frames
      .filter { $0.forecastHour <= 120 }
      .compactMap { frame in
        frame.tropicalCycloneCandidate().map { ($0, frame.forecastHour) }
      }
      .max(by: { $0.0.confidence < $1.0.confidence })
  }

  private static func organizedCloudScore(
    _ observation: RegionalHimawariObservation,
    latitude: Double,
    longitude: Double
  ) -> Int? {
    guard observation.width > 0,
          observation.height > 0,
          observation.cloudTopSignal.count == observation.width * observation.height else {
      return nil
    }
    var inner: [Float] = []
    var ring: [Float] = []
    var sectorSums = [Float](repeating: 0, count: 8)
    var sectorCounts = [Float](repeating: 0, count: 8)
    for row in 0..<observation.height {
      let sampleLatitude = observation.latitude(forRow: row)
      let latitudeDistance = sampleLatitude - latitude
      guard abs(latitudeDistance) <= 5.5 else { continue }
      for column in 0..<observation.width {
        let sampleLongitude = observation.longitude(forColumn: column)
        let longitudeDistance = (sampleLongitude - longitude) * cos(latitude * .pi / 180)
        let radius = hypot(latitudeDistance, longitudeDistance)
        let value = observation.cloudTopSignal[row * observation.width + column]
        if radius <= 2.2 {
          inner.append(value)
          let angle = atan2(latitudeDistance, longitudeDistance) + .pi
          let sector = min(Int(angle / (2 * .pi) * 8), 7)
          sectorSums[sector] += value
          sectorCounts[sector] += 1
        } else if radius <= 5.0 {
          ring.append(value)
        }
      }
    }
    guard !inner.isEmpty, !ring.isEmpty else { return nil }
    let innerMean = inner.reduce(0, +) / Float(inner.count)
    let ringMean = ring.reduce(0, +) / Float(ring.count)
    let sectorMeans = zip(sectorSums, sectorCounts).compactMap { sum, count in
      count > 0 ? sum / count : nil
    }
    let symmetry: Float
    if let minimum = sectorMeans.min(), let maximum = sectorMeans.max() {
      symmetry = 1 - min(maximum - minimum, 1)
    } else {
      symmetry = 0
    }
    let concentration = min(max((innerMean - ringMean * 0.55) / 0.55, 0), 1)
    let score = innerMean * 0.52 + concentration * 0.30 + symmetry * 0.18
    return Int((min(max(score, 0), 1) * 100).rounded())
  }
}
