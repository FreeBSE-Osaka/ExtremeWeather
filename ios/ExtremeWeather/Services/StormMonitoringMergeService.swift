import CoreLocation
import Foundation

enum StormMonitoringMergeService {
  static func merged(
    jtwc: [StormSummary],
    jma: [StormSummary]
  ) -> [StormMonitoringItem] {
    var items = jtwc.map {
      StormMonitoringItem(
        summary: $0,
        sourceIDs: [$0.id],
        sourceNames: [sourceName(for: $0)],
        mergeReason: nil
      )
    }

    for jmaStorm in jma {
      let candidates = items.enumerated().compactMap { index, item -> MatchCandidate? in
        guard let match = match(item.summary, jmaStorm) else { return nil }
        return MatchCandidate(index: index, match: match)
      }

      if let best = candidates.max(by: { $0.match.score < $1.match.score }) {
        let existing = items[best.index]
        items[best.index] = StormMonitoringItem(
          summary: combined(jtwc: existing.summary, jma: jmaStorm),
          sourceIDs: Array(Set(existing.sourceIDs + [jmaStorm.id])).sorted(),
          sourceNames: Array(Set(existing.sourceNames + [sourceName(for: jmaStorm)])).sorted(),
          mergeReason: best.match.reason
        )
      } else {
        items.append(
          StormMonitoringItem(
            summary: jmaStorm,
            sourceIDs: [jmaStorm.id],
            sourceNames: [sourceName(for: jmaStorm)],
            mergeReason: nil
          )
        )
      }
    }

    return items.sorted { $0.summary.updatedAt > $1.summary.updatedAt }
  }

  private struct MatchCandidate {
    var index: Int
    var match: Match
  }

  private struct Match {
    var score: Int
    var reason: String
  }

  private static func match(_ lhs: StormSummary, _ rhs: StormSummary) -> Match? {
    if lhs.id.caseInsensitiveCompare(rhs.id) == .orderedSame {
      return Match(score: 100, reason: "公式識別子が一致")
    }

    let commonCodes = cycloneCodes(in: lhs).intersection(cycloneCodes(in: rhs))
    if !commonCodes.isEmpty {
      return Match(score: 95, reason: "JTWC識別子 \(commonCodes.sorted().joined(separator: ", ")) が一致")
    }

    guard let lhsLatitude = lhs.latitude,
          let lhsLongitude = lhs.longitude,
          let rhsLatitude = rhs.latitude,
          let rhsLongitude = rhs.longitude else {
      return nil
    }

    let timeDifference = abs(lhs.updatedAt.timeIntervalSince(rhs.updatedAt))
    guard timeDifference <= 12 * 60 * 60 else { return nil }

    let distance = CLLocation(latitude: lhsLatitude, longitude: lhsLongitude)
      .distance(from: CLLocation(latitude: rhsLatitude, longitude: rhsLongitude)) / 1_000
    let lhsStage = stageGroup(lhs.officialStatus)
    let rhsStage = stageGroup(rhs.officialStatus)

    if lhsStage == rhsStage, distance <= 180 {
      return Match(
        score: 80 - Int(distance / 10),
        reason: String(format: "位置差 %.0f km・情報時刻差 %.1f時間・発達段階が整合", distance, timeDifference / 3_600)
      )
    }

    let isPromotion = Set([lhsStage, rhsStage]) == Set([0, 1])
    if isPromotion, distance <= 90, timeDifference <= 6 * 60 * 60 {
      return Match(
        score: 70 - Int(distance / 10),
        reason: String(format: "位置差 %.0f km・時刻差 %.1f時間のため昇格候補として統合", distance, timeDifference / 3_600)
      )
    }

    return nil
  }

  private static func combined(jtwc: StormSummary, jma: StormSummary) -> StormSummary {
    let primary = jma
    return StormSummary(
      id: primary.id,
      displayName: primary.displayName,
      basin: primary.basin,
      officialStatus: primary.officialStatus,
      latitude: primary.latitude ?? jtwc.latitude,
      longitude: primary.longitude ?? jtwc.longitude,
      centralPressureHPa: primary.centralPressureHPa ?? jtwc.centralPressureHPa,
      maximumWindMS: primary.maximumWindMS ?? jtwc.maximumWindMS,
      movement: primary.movement ?? jtwc.movement,
      publicHeadline: primary.publicHeadline,
      updatedAt: max(primary.updatedAt, jtwc.updatedAt),
      riskTags: Array(Set(primary.riskTags + jtwc.riskTags)).sorted { $0.rawValue < $1.rawValue }
    )
  }

  private static func sourceName(for storm: StormSummary) -> String {
    let normalized = "\(storm.id) \(storm.publicHeadline)".lowercased()
    if normalized.contains("jma-") || normalized.contains("気象庁") { return "気象庁" }
    if normalized.contains("jtwc-") || normalized.contains("米軍合同台風警報センター") { return "JTWC" }
    return "その他"
  }

  private static func cycloneCodes(in storm: StormSummary) -> Set<String> {
    let text = "\(storm.id) \(storm.displayName)".uppercased()
    guard let expression = try? NSRegularExpression(pattern: #"\b[0-9]{2}W\b"#) else { return [] }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return Set(expression.matches(in: text, range: range).compactMap { match in
      guard let range = Range(match.range, in: text) else { return nil }
      return String(text[range])
    })
  }

  private static func stageGroup(_ status: OfficialStatus) -> Int {
    switch status {
    case .watch, .invest: 0
    case .tropicalDepression, .tropicalStorm, .typhoon: 1
    case .extratropical: 2
    }
  }
}
