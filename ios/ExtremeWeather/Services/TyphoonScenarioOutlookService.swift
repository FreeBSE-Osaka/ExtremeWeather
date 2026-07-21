import Foundation

enum TyphoonScenarioOutlookService {
  private struct HistoryRecord: Codable {
    var recordedAt: Date
    var input: TyphoonScenarioInput
  }

  static func assessAndRecord(_ input: TyphoonScenarioInput) -> TyphoonScenarioOutlook {
    let previousRecords = loadHistory(for: input.stormID)
    let evaluatedFactors = input.factors.compactMap(evaluate)
    let score = evaluatedFactors.reduce(0) { $0 + $1.score }
    let usableCount = evaluatedFactors.count
    let confidence: TyphoonScenarioConfidence = {
      if usableCount >= 3, input.jtwcDiscussionAvailable, input.adtVmaxKT != nil { return .high }
      if usableCount >= 2 || (input.jtwcDiscussionAvailable && input.adtVmaxKT != nil) { return .medium }
      return .low
    }()
    let hasTrendBasis = usableCount >= 2

    let outlook = TyphoonScenarioOutlook(
      dataStatus: hasTrendBasis ? "条件付き評価" : "データ不足・判定保留",
      confidence: confidence,
      basis: basis(input: input, evaluatedFactors: evaluatedFactors),
      horizons: horizons(score: score, hasTrendBasis: hasTrendBasis),
      scenarios: scenarios(score: score, usableCount: usableCount),
      environmentFactors: environmentFactors(input: input),
      modelAgreement: "判定保留（モデル強度系列未接続）",
      previousRunChange: "判定保留（モデルラン識別子未取得）",
      rapidIntensification: rapidIntensification(
        score: score,
        usableCount: usableCount,
        hasObjectiveIntensity: input.adtVmaxKT != nil
      ),
      structureSummary: structureSummary(input),
      historyChanges: historyChanges(current: input, records: previousRecords)
    )
    saveHistory(input, existing: previousRecords)
    return outlook
  }

  private struct EvaluatedFactor {
    var title: String
    var level: String
    var score: Int
  }

  private static func evaluate(_ factor: TyphoonScenarioFactorInput) -> EvaluatedFactor? {
    let normalized = factor.level.uppercased()
    if normalized.contains("要確認")
      || normalized.contains("画像で確認")
      || normalized.contains("不明")
      || normalized == "--" {
      return nil
    }

    let numbers = numericValues(in: normalized)
    var score = 0
    switch factor.id {
    case "shear":
      if let value = numbers.first {
        if value <= 15 { score = 1 }
        if value >= 20 { score = -1 }
      }
    case "sst":
      if let value = numbers.first {
        if value >= 28 { score = 1 }
        if value < 26 { score = -1 }
      }
    case "outflow":
      if containsAny(normalized, ["ROBUST", "STRONG", "GOOD", "強", "良好"]) { score = 1 }
      if containsAny(normalized, ["WEAK", "LIMITED", "POOR", "弱", "不良"]) { score = -1 }
    case "dry":
      if containsAny(normalized, ["DRY AIR", "ENTRAIN", "乾燥", "巻き込み"]) { score = -1 }
    default:
      break
    }
    return EvaluatedFactor(title: factor.title, level: factor.level, score: score)
  }

  private static func basis(
    input: TyphoonScenarioInput,
    evaluatedFactors: [EvaluatedFactor]
  ) -> [String] {
    var result = evaluatedFactors.map { "\($0.title): \($0.level)" }
    if let wind = input.adtVmaxKT {
      result.append(String(format: "客観強度解析: 最大風速 %.0fノット", wind))
    }
    if input.jtwcDiscussionAvailable {
      result.append("JTWC予報解説を取得済み")
    }
    if result.isEmpty {
      result.append("利用可能な定量根拠が不足")
    }
    return result
  }

  private static func horizons(score: Int, hasTrendBasis: Bool) -> [TyphoonHorizonOutlook] {
    guard hasTrendBasis else {
      return [24, 48, 72].map {
        TyphoonHorizonOutlook(hours: $0, tendency: "判定保留", note: "環境値の取得待ち")
      }
    }
    let tendency = score >= 2 ? "強化寄り" : score <= -2 ? "弱化寄り" : "維持寄り"
    return [
      TyphoonHorizonOutlook(hours: 24, tendency: tendency, note: "現在の環境場を反映"),
      TyphoonHorizonOutlook(hours: 48, tendency: tendency, note: "進路・海洋条件で分岐"),
      TyphoonHorizonOutlook(hours: 72, tendency: "分岐幅大", note: "モデル更新を要確認")
    ]
  }

  private static func scenarios(score: Int, usableCount: Int) -> [TyphoonIntensityScenario] {
    let strengthSupport = score > 0 ? "現在の有利要素 \(score)点" : "現時点の支持は弱い"
    let weakeningSupport = score < 0 ? "現在の不利要素 \(-score)点" : "現時点の支持は弱い"
    let maintenanceSupport = usableCount == 0 ? "環境値待ち" : "有利・不利の差が小さい場合"
    return [
      TyphoonIntensityScenario(
        kind: .strengthening,
        condition: "低シアー、高い海面水温、良好なアウトフロー、対流持続が揃う場合",
        support: strengthSupport
      ),
      TyphoonIntensityScenario(
        kind: .maintenance,
        condition: "有利要素と不利要素が拮抗し、内核構造が大きく崩れない場合",
        support: maintenanceSupport
      ),
      TyphoonIntensityScenario(
        kind: .weakening,
        condition: "シアー増大、乾燥空気侵入、海洋熱量低下、陸地干渉が進む場合",
        support: weakeningSupport
      )
    ]
  }

  private static let requiredEnvironmentFactors: [(id: String, title: String)] = [
    ("shear", "鉛直シア"),
    ("shearTrend", "鉛直シア傾向"),
    ("upperDivergence", "上層発散"),
    ("lowerConvergence", "下層収束"),
    ("vorticity850", "850hPa渦度"),
    ("midHumidity", "中層湿度"),
    ("sst", "海面水温"),
    ("oceanHeat", "海洋熱量"),
    ("verticalMotion", "上昇流"),
    ("dry", "乾燥空気"),
    ("outflow", "アウトフロー"),
    ("convection", "対流持続性")
  ]

  private static func environmentFactors(
    input: TyphoonScenarioInput
  ) -> [TyphoonEnvironmentFactorAssessment] {
    let values = Dictionary(uniqueKeysWithValues: input.factors.map { ($0.id, $0) })
    return requiredEnvironmentFactors.map { required in
      guard let factor = values[required.id], let evaluated = evaluate(factor) else {
        return TyphoonEnvironmentFactorAssessment(
          id: required.id,
          title: required.title,
          status: "データ不足",
          trend: "履歴不足",
          detail: values[required.id]?.level ?? "取得元から数値が提供されていません",
          hasData: false
        )
      }
      let status = evaluated.score > 0 ? "有利" : evaluated.score < 0 ? "不利" : "中立"
      return TyphoonEnvironmentFactorAssessment(
        id: required.id,
        title: required.title,
        status: status,
        trend: "横ばい・要更新確認",
        detail: evaluated.level,
        hasData: true
      )
    }
  }

  private static func rapidIntensification(
    score: Int,
    usableCount: Int,
    hasObjectiveIntensity: Bool
  ) -> String {
    guard usableCount >= 3, hasObjectiveIntensity else {
      return "判定保留（客観強度または環境値が不足）"
    }
    if score >= 3 {
      return "環境面の候補あり（24時間強度変化の確認待ち）"
    }
    return "現時点で環境面の強い支持なし"
  }

  private static func structureSummary(_ input: TyphoonScenarioInput) -> [String] {
    var values = ["眼・内核: \(input.eyeStatus)"]
    values.append("雲型: \(input.sceneType ?? "データ不足")")
    if let outflow = input.factors.first(where: { $0.id == "outflow" })?.level {
      values.append("アウトフロー: \(outflow)")
    }
    if let dry = input.factors.first(where: { $0.id == "dry" })?.level {
      values.append("乾燥空気: \(dry)")
    }
    return values
  }

  private static func historyChanges(
    current: TyphoonScenarioInput,
    records: [HistoryRecord],
    now: Date = Date()
  ) -> [TyphoonStructureHistoryChange] {
    [6, 12, 24].map { hours in
      let target = now.addingTimeInterval(TimeInterval(-hours * 3_600))
      let tolerance = hours == 6 ? 3.0 * 3_600 : 4.0 * 3_600
      guard let record = records.min(by: {
        abs($0.recordedAt.timeIntervalSince(target)) < abs($1.recordedAt.timeIntervalSince(target))
      }), abs(record.recordedAt.timeIntervalSince(target)) <= tolerance else {
        return TyphoonStructureHistoryChange(hours: hours, summary: "履歴不足", hasComparison: false)
      }
      return TyphoonStructureHistoryChange(
        hours: hours,
        summary: comparison(current: current, previous: record.input),
        hasComparison: true
      )
    }
  }

  private static func comparison(
    current: TyphoonScenarioInput,
    previous: TyphoonScenarioInput
  ) -> String {
    var changes: [String] = []
    if let currentWind = current.adtVmaxKT, let previousWind = previous.adtVmaxKT,
       abs(currentWind - previousWind) >= 5 {
      changes.append(String(format: "客観強度%+.0fノット", currentWind - previousWind))
    }
    if current.sceneType != previous.sceneType {
      changes.append("雲型変化")
    }
    let previousLevels = Dictionary(uniqueKeysWithValues: previous.factors.map { ($0.id, $0.level) })
    let changedFactors = current.factors.filter { previousLevels[$0.id] != $0.level }.count
    if changedFactors > 0 {
      changes.append("環境\(changedFactors)要素更新")
    }
    return changes.isEmpty ? "大きな変化なし" : changes.joined(separator: "・")
  }

  private static func historyKey(_ stormID: String) -> String {
    "typhoonScenario.history.v1.\(stormID.lowercased())"
  }

  private static func loadHistory(for stormID: String) -> [HistoryRecord] {
    guard let data = UserDefaults.standard.data(forKey: historyKey(stormID)),
          let records = try? JSONDecoder().decode([HistoryRecord].self, from: data) else {
      return []
    }
    let cutoff = Date().addingTimeInterval(-7 * 24 * 3_600)
    return records.filter { $0.recordedAt >= cutoff }
  }

  private static func saveHistory(_ input: TyphoonScenarioInput, existing: [HistoryRecord]) {
    var records = existing
    let now = Date()
    if let last = records.last,
       last.input.signature == input.signature,
       now.timeIntervalSince(last.recordedAt) < 60 * 60 {
      return
    }
    records.append(HistoryRecord(recordedAt: now, input: input))
    records = Array(records.suffix(96))
    guard let data = try? JSONEncoder().encode(records) else { return }
    UserDefaults.standard.set(data, forKey: historyKey(input.stormID))
  }

  private static func numericValues(in text: String) -> [Double] {
    guard let expression = try? NSRegularExpression(pattern: #"[0-9]+(?:\.[0-9]+)?"#) else { return [] }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return expression.matches(in: text, range: range).compactMap { match in
      guard let range = Range(match.range, in: text) else { return nil }
      return Double(text[range])
    }
  }

  private static func containsAny(_ text: String, _ candidates: [String]) -> Bool {
    candidates.contains { text.contains($0) }
  }
}
