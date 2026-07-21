import SwiftUI

struct Regional3DObservationComparisonView: View {
  @Environment(\.dismiss) private var dismiss

  var series: RegionalWeatherSeries
  var selectedFrame: RegionalWeatherFrame
  var himawari: RegionalHimawariObservation?
  var nowcast: RegionalJMANowcastObservation?
  var terrainGrid: Regional3DTerrainGrid?
  var modelName: String

  private var summary: Regional3DObservationComparisonSummary {
    Regional3DObservationComparator.evaluate(
      series: series,
      selectedFrame: selectedFrame,
      himawari: himawari,
      nowcast: nowcast,
      terrainGrid: terrainGrid
    )
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          timingCard
          comparisonCard
          interpretationCard
          sourceCard
        }
        .padding()
      }
      .navigationTitle("実況と診断を同時刻比較")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("閉じる") { dismiss() }
        }
      }
    }
  }

  private var timingCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("比較時刻を自動整合", systemImage: "clock.arrow.2.circlepath")
        .font(.headline)
      Text("ひまわりと降水ナウキャストの共通実況時刻に最も近い\(modelName)フレームを使います。表示中のスライダー位置とは独立した検証です。")
        .font(.caption)
        .foregroundStyle(.secondary)
      Divider()
      timingRow("比較基準", date: summary.referenceTime, differenceMinutes: nil)
      timingRow("\(modelName)照合値", date: summary.modelTime, differenceMinutes: summary.modelDifferenceMinutes)
      timingRow("ひまわりIR", date: himawari?.validTime, differenceMinutes: summary.himawariDifferenceMinutes)
      timingRow("JMA降水実況", date: nowcast?.validTime, differenceMinutes: summary.nowcastDifferenceMinutes)
      if summary.usesDifferentModelFrame {
        Label("表示中ではなく +\(summary.modelForecastHour)時間を照合", systemImage: "arrow.triangle.2.circlepath")
          .font(.caption.bold())
          .foregroundStyle(.cyan)
      }
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
  }

  private var comparisonCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("空間分布の一致", systemImage: "square.3.layers.3d.down.right")
        .font(.headline)
      metricRow(
        title: "雲域: \(modelName) × ひまわりIR",
        score: summary.cloudAgreementPercent,
        detail: summary.cloudSampleCount > 0
          ? "\(summary.cloudSampleCount)地点を同一緯度経度で照合"
          : "ひまわり実況を取得すると計算します"
      )
      metricRow(
        title: "雨域: \(modelName) × JMAナウキャスト",
        score: summary.rainAgreementPercent,
        detail: summary.rainSampleCount > 0
          ? "\(summary.rainSampleCount)地点・約0.25°格子で照合"
          : "降水実況を取得すると計算します"
      )
      metricRow(
        title: "冬型雪雲候補の実況支持",
        score: summary.winterSupportPercent,
        detail: summary.winterCandidateCount > 0
          ? "候補\(summary.winterCandidateCount)地点のIR・降水支持（地形コア判定前）"
          : "寒気・湿潤・雲量条件を満たす候補域なし"
      )
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
  }

  private var interpretationCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("読み方", systemImage: "checkmark.shield")
        .font(.headline)
      Text("一致率は観測の正解判定ではなく、モデル格子と実況画像を二値化した分布類似度です。観測とモデルの解像度・物理量が異なるため、時差が60分を超える場合は参考値として扱います。")
        .font(.caption)
      if summary.maximumObservationDifferenceMinutes > 60 {
        Label("実況とモデルの時差が大きいため参考値", systemImage: "exclamationmark.triangle.fill")
          .font(.caption.bold())
          .foregroundStyle(.orange)
      } else if himawari != nil, nowcast != nil {
        Label("実況2系統を同じ基準時刻で照合済み", systemImage: "checkmark.circle.fill")
          .font(.caption.bold())
          .foregroundStyle(.green)
      }
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
  }

  private var sourceCard: some View {
    VStack(alignment: .leading, spacing: 7) {
      Label("出典と制約", systemImage: "info.circle")
        .font(.headline)
      if let himawari {
        Link("気象庁ひまわり画像", destination: himawari.sourceURL)
      }
      if let nowcast {
        Link("気象庁 高解像度降水ナウキャスト", destination: nowcast.sourceURL)
      }
      Text("気象庁情報を加工して作成。降水タイルは比較負荷を抑えるためz6・0.25°相当に間引いています。MSMは候補定義のみで、公式の継続利用可能な配信経路を確認するまで未統合です。")
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
  }

  private func timingRow(_ title: String, date: Date?, differenceMinutes: Int?) -> some View {
    HStack {
      Text(title)
        .foregroundStyle(.secondary)
      Spacer()
      if let date {
        Text(date.formatted(date: .abbreviated, time: .shortened))
          .monospacedDigit()
        if let differenceMinutes {
          Text("\(differenceMinutes >= 0 ? "+" : "")\(differenceMinutes)分")
            .font(.caption2.bold())
            .foregroundStyle(abs(differenceMinutes) <= 30 ? .green : .orange)
        }
      } else {
        Text("未取得").foregroundStyle(.secondary)
      }
    }
    .font(.caption)
  }

  private func metricRow(title: String, score: Int?, detail: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(title).font(.subheadline.bold())
        Spacer()
        Text(score.map { "\($0)%" } ?? "--")
          .font(.title3.monospacedDigit().bold())
          .foregroundStyle(scoreColor(score))
      }
      ProgressView(value: Double(score ?? 0), total: 100)
        .tint(scoreColor(score))
      Text(detail)
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
  }

  private func scoreColor(_ score: Int?) -> Color {
    guard let score else { return .secondary }
    if score >= 70 { return .green }
    if score >= 45 { return .orange }
    return .red
  }
}

private struct Regional3DObservationComparisonSummary {
  var referenceTime: Date?
  var modelTime: Date?
  var modelForecastHour: Int
  var modelDifferenceMinutes: Int?
  var himawariDifferenceMinutes: Int?
  var nowcastDifferenceMinutes: Int?
  var cloudAgreementPercent: Int?
  var rainAgreementPercent: Int?
  var winterSupportPercent: Int?
  var cloudSampleCount: Int
  var rainSampleCount: Int
  var winterCandidateCount: Int
  var usesDifferentModelFrame: Bool

  var maximumObservationDifferenceMinutes: Int {
    [modelDifferenceMinutes, himawariDifferenceMinutes, nowcastDifferenceMinutes]
      .compactMap { $0.map(abs) }
      .max() ?? 0
  }
}

private enum Regional3DObservationComparator {
  static func evaluate(
    series: RegionalWeatherSeries,
    selectedFrame: RegionalWeatherFrame,
    himawari: RegionalHimawariObservation?,
    nowcast: RegionalJMANowcastObservation?,
    terrainGrid: Regional3DTerrainGrid?
  ) -> Regional3DObservationComparisonSummary {
    let observationTimes = [himawari?.validTime, nowcast?.validTime].compactMap { $0 }
    let referenceTime = observationTimes.min()
    let frame = referenceTime.flatMap { target in
      series.frames.min { abs($0.validTime.timeIntervalSince(target)) < abs($1.validTime.timeIntervalSince(target)) }
    } ?? selectedFrame
    let modelDifference = minuteDifference(frame.validTime, referenceTime)
    let himawariDifference = minuteDifference(himawari?.validTime, referenceTime)
    let nowcastDifference = minuteDifference(nowcast?.validTime, referenceTime)

    var cloudCounts = MatchCounts()
    var rainCounts = MatchCounts()
    var winterCandidates = 0
    var winterSupported = 0
    let count = frame.width * frame.height
    let fields = frame.verticalCloudFields
    let temperature850 = frame.synopticFields?.temperature850K
    let rowStep = max(frame.height / 72, 1)
    let columnStep = max(frame.width / 92, 1)

    if frame.totalCloud.count == count, frame.precipitationMMH.count == count {
      for row in stride(from: 0, to: frame.height, by: rowStep) {
        let latitude = frame.latitude(forRow: row)
        for column in stride(from: 0, to: frame.width, by: columnStep) {
          let longitude = frame.longitude(forColumn: column)
          let index = row * frame.width + column
          let forecastCloud = frame.totalCloud[index] >= 0.45
          let forecastRain = frame.precipitationMMH[index] >= 0.18
          let observedCloud = sample(himawari, latitude: latitude, longitude: longitude).map { $0 >= 0.40 }
          let observedRain = nowcast?.signal(latitude: latitude, longitude: longitude).map { $0 >= 0.12 }
          if let observedCloud {
            cloudCounts.add(forecast: forecastCloud, observed: observedCloud)
          }
          if let observedRain {
            rainCounts.add(forecast: forecastRain, observed: observedRain)
          }

          guard let fields,
                fields.isCompatible(count: count),
                (29.0...48.5).contains(latitude),
                (126.0...149.0).contains(longitude) else {
            continue
          }
          let temperature = temperature850?.count == count
            ? temperature850?[index]
            : fields.temperature700[index]
          let coldThreshold: Float = temperature850?.count == count ? 274.15 : 267.15
          guard let temperature,
                temperature <= coldThreshold,
                fields.relativeHumidity700[index] >= 0.64,
                max(frame.totalCloud[index], fields.cloudCover700[index]) >= 0.24 else {
            continue
          }
          // Requiring actual relief here keeps the diagnostic comparison tied
          // to the same mountainous Japan domain used by the 3D mesh.
          if let terrainGrid,
             (terrainGrid.elevationMeters(latitude: latitude, longitude: longitude) ?? 0) < 15,
             frame.precipitationMMH[index] < 0.03 {
            continue
          }
          winterCandidates += 1
          let cloudSupport = sample(himawari, latitude: latitude, longitude: longitude) ?? 0
          let rainSupport = nowcast?.signal(latitude: latitude, longitude: longitude) ?? 0
          if cloudSupport >= 0.40,
             rainSupport >= 0.08 || frame.precipitationMMH[index] >= 0.08 {
            winterSupported += 1
          }
        }
      }
    }

    return Regional3DObservationComparisonSummary(
      referenceTime: referenceTime,
      modelTime: frame.validTime,
      modelForecastHour: frame.forecastHour,
      modelDifferenceMinutes: modelDifference,
      himawariDifferenceMinutes: himawariDifference,
      nowcastDifferenceMinutes: nowcastDifference,
      cloudAgreementPercent: cloudCounts.dicePercent,
      rainAgreementPercent: rainCounts.dicePercent,
      winterSupportPercent: winterCandidates > 0
        ? Int((Double(winterSupported) / Double(winterCandidates) * 100).rounded())
        : nil,
      cloudSampleCount: cloudCounts.samples,
      rainSampleCount: rainCounts.samples,
      winterCandidateCount: winterCandidates,
      usesDifferentModelFrame: frame.forecastHour != selectedFrame.forecastHour
    )
  }

  private struct MatchCounts {
    var samples = 0
    var forecastPositive = 0
    var observedPositive = 0
    var intersection = 0

    mutating func add(forecast: Bool, observed: Bool) {
      samples += 1
      if forecast { forecastPositive += 1 }
      if observed { observedPositive += 1 }
      if forecast, observed { intersection += 1 }
    }

    var dicePercent: Int? {
      guard samples > 0 else { return nil }
      let denominator = forecastPositive + observedPositive
      guard denominator > 0 else { return 100 }
      return Int((Double(intersection * 2) / Double(denominator) * 100).rounded())
    }
  }

  private static func sample(
    _ observation: RegionalHimawariObservation?,
    latitude: Double,
    longitude: Double
  ) -> Float? {
    guard let observation,
          observation.width > 1,
          observation.height > 1,
          observation.cloudTopSignal.count == observation.width * observation.height else {
      return nil
    }
    let rowPosition = (observation.latitudeFirst - latitude) / observation.latitudeIncrement
    let columnPosition = (longitude - observation.longitudeFirst) / observation.longitudeIncrement
    guard rowPosition >= 0,
          rowPosition <= Double(observation.height - 1),
          columnPosition >= 0,
          columnPosition <= Double(observation.width - 1) else {
      return nil
    }
    let row = min(max(Int(rowPosition.rounded()), 0), observation.height - 1)
    let column = min(max(Int(columnPosition.rounded()), 0), observation.width - 1)
    return observation.cloudTopSignal[row * observation.width + column]
  }

  private static func minuteDifference(_ date: Date?, _ reference: Date?) -> Int? {
    guard let date, let reference else { return nil }
    return Int((date.timeIntervalSince(reference) / 60).rounded())
  }
}

struct Regional3DOfficialDisturbanceView: View {
  @Environment(\.dismiss) private var dismiss

  var outlooks: [JTWCDevelopmentOutlook]
  @Binding var selectedID: String?
  var isLoading: Bool
  var errorMessage: String?
  var onRefresh: () async -> Void

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          sourceNotice
          if isLoading && outlooks.isEmpty {
            ProgressView("JTWC公式ABPWを確認中")
              .frame(maxWidth: .infinity)
              .padding(.vertical, 36)
          } else if outlooks.isEmpty {
            ContentUnavailableView(
              "公式擾乱を表示できません",
              systemImage: "checkmark.seal",
              description: Text(errorMessage ?? "現在のABPWに対象はありません。")
            )
          } else {
            ForEach(outlooks) { outlook in
              outlookCard(outlook)
            }
          }
        }
        .padding()
      }
      .navigationTitle("JTWC公式擾乱")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("閉じる") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            Task { await onRefresh() }
          } label: {
            if isLoading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
          }
          .disabled(isLoading)
          .accessibilityLabel("JTWC公式擾乱を更新")
        }
      }
    }
  }

  private var sourceNotice: some View {
    VStack(alignment: .leading, spacing: 7) {
      Label("公式情報と自動検出を分離", systemImage: "checkmark.shield")
        .font(.headline)
      Text("表示はJTWC Significant Tropical Weather Advisory（ABPW）の24時間発達可能性です。数値モデルの自動渦候補とは別系統です。")
        .font(.caption)
        .foregroundStyle(.secondary)
      Link("JTWC ABPW原文", destination: JTWCSource.abpwURL)
        .font(.caption.weight(.semibold))
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
  }

  private func outlookCard(_ outlook: JTWCDevelopmentOutlook) -> some View {
    Button {
      selectedID = outlook.id
    } label: {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(systemName: selectedID == outlook.id ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(selectedID == outlook.id ? .cyan : .secondary)
          Text("\(outlook.kind.title) \(outlook.investID)")
            .font(.headline)
          Spacer()
          Text(outlook.likelihood.title)
            .font(.caption.bold())
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(likelihoodColor(outlook.likelihood), in: Capsule())
            .foregroundStyle(.white)
        }

        LabeledContent("現在位置", value: String(format: "%.1f°N  %.1f°E", outlook.latitude, outlook.longitude))
        if let previousLatitude = outlook.previousLatitude,
           let previousLongitude = outlook.previousLongitude {
          LabeledContent(
            "前回記載位置",
            value: String(format: "%.1f°N  %.1f°E", previousLatitude, previousLongitude)
          )
        }
        if let minimum = outlook.minimumWindKT, let maximum = outlook.maximumWindKT {
          LabeledContent("推定風速", value: "\(minimum)–\(maximum) kt")
        }
        if let pressure = outlook.pressureHPa {
          LabeledContent("推定気圧", value: "\(pressure) hPa")
        }
        LabeledContent("公式発行", value: utcText(outlook.issuedAt))

        Divider()
        if let change = outlook.change24Hours {
          Label("約24時間変化", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
            .font(.subheadline.bold())
          Text(
            "\(change.previousLikelihood.title) → \(outlook.likelihood.title)・"
              + String(format: "約%.0f km、%@方向", change.distanceKM, directionTitle(change.bearingDegrees))
          )
          .font(.caption)
        } else {
          Label("24時間変化は履歴蓄積中", systemImage: "clock.badge.questionmark")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
        }

        if outlook.hasFormationAlertReference {
          Label("TCFA参照あり", systemImage: "exclamationmark.triangle.fill")
            .font(.caption.bold())
            .foregroundStyle(.orange)
        }
        if Date().timeIntervalSince(outlook.issuedAt) > 18 * 60 * 60 {
          Label("公式資料が18時間以上前です", systemImage: "clock.badge.exclamationmark")
            .font(.caption.bold())
            .foregroundStyle(.orange)
        }
      }
      .padding()
      .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("JTWC \(outlook.investID) \(outlook.likelihood.title)を地図で選択")
  }

  private func likelihoodColor(_ value: JTWCDevelopmentLikelihood) -> Color {
    switch value {
    case .low: return .yellow
    case .medium: return .orange
    case .high: return .red
    }
  }

  private func directionTitle(_ degrees: Double) -> String {
    let titles = ["北", "北東", "東", "南東", "南", "南西", "西", "北西"]
    let index = Int((degrees + 22.5) / 45).quotientAndRemainder(dividingBy: 8).remainder
    return titles[index]
  }

  private func utcText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "MM/dd HH:mm 'UTC'"
    return formatter.string(from: date)
  }
}

struct Regional3DDisturbanceEvidenceView: View {
  var candidate: RegionalTropicalCycloneCandidate
  var frame: RegionalWeatherFrame
  var model: RegionalForecastModel

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          statusCard
          evidenceCard
          interpretationCard
        }
        .padding()
      }
      .navigationTitle("擾乱候補の根拠")
      .navigationBarTitleDisplayMode(.inline)
    }
  }

  private var statusCard: some View {
    VStack(alignment: .leading, spacing: 9) {
      Label(candidate.isOfficial ? "公式解析位置" : "モデル格子の自動検出", systemImage: candidate.isOfficial ? "checkmark.seal.fill" : "tropicalstorm")
        .font(.headline)
      if let markerTitle = candidate.markerTitle {
        LabeledContent("公式区分", value: markerTitle)
      }
      LabeledContent("位置", value: String(format: "%.1f°N  %.1f°E", candidate.latitude, candidate.longitude))
      LabeledContent("対象", value: "\(modelTitle)  +\(frame.forecastHour)h")
      LabeledContent("対象時刻", value: utcText(frame.validTime))
      if !candidate.isOfficial {
        LabeledContent("自動検出強度", value: confidenceTitle)
        LabeledContent("合成スコア", value: String(format: "%.0f%%", candidate.confidence * 100))
        LabeledContent("700 hPa相対渦度", value: String(format: "%.2f ×10⁻⁵ s⁻¹", candidate.cyclonicVorticity * 100_000))
      }
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
  }

  private var evidenceCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("自動検出で採用する信号").font(.headline)
      evidenceRow("700 hPa低気圧性渦度", weight: "38%")
      evidenceRow("周辺の全雲量", weight: "23%")
      evidenceRow("周辺最大風速", weight: "19%")
      evidenceRow("周辺降水量", weight: "12%")
      evidenceRow("500/700 hPa中層湿度", weight: "8%")
      Text("格子点ごとに各信号を正規化し、合成スコア42%以上を候補として表示します。")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
  }

  private var interpretationCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("判定上の注意", systemImage: "exclamationmark.triangle")
        .font(.headline)
      Text(candidate.isOfficial
        ? "この位置は解析画面から渡された公式の現在位置です。将来時刻には固定せず、予報フレームではモデル由来候補へ切り替えます。"
        : "これはモデル内の渦候補であり、JTWCのInvest番号やLow / Medium / High、気象庁の熱帯低気圧指定を意味しません。公式指定は別資料で確認してください。")
        .font(.callout)
      Text("オレンジの円と軸は、この候補位置を3D地図上で示す目印です。時刻ごとに最も強い候補へ移るため、公式進路線ではありません。")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding()
    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
  }

  private func evidenceRow(_ title: String, weight: String) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(weight).monospacedDigit().foregroundStyle(.secondary)
    }
    .font(.callout)
  }

  private var confidenceTitle: String {
    if candidate.confidence >= 0.72 { return "強" }
    if candidate.confidence >= 0.56 { return "中" }
    return "弱"
  }

  private var modelTitle: String {
    switch model {
    case .gfs: return "GFS"
    case .ecmwfIFS: return "ECMWF IFS"
    case .ecmwfAIFS: return "ECMWF AIFS"
    case .offline: return "模式"
    }
  }

  private func utcText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "MM/dd HH:mm 'UTC'"
    return formatter.string(from: date)
  }
}

struct Regional3DModelComparisonView: View {
  var physical: RegionalWeatherSeries
  var ai: RegionalWeatherSeries
  var targetValidTime: Date

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          comparisonHeader
          if let pair = framePair {
            HStack(spacing: 10) {
              cloudMap(pair.physical, title: modelTitle(physical.model))
              cloudMap(pair.ai, title: modelTitle(ai.model))
            }
            differenceSummary(pair.physical, pair.ai)
          } else {
            ContentUnavailableView(
              "比較時刻がありません",
              systemImage: "clock.badge.exclamationmark",
              description: Text("両モデルに共通する予報時刻を選択してください。")
            )
          }
        }
        .padding()
      }
      .navigationTitle("物理モデル × AIモデル")
      .navigationBarTitleDisplayMode(.inline)
    }
  }

  private var comparisonHeader: some View {
    VStack(alignment: .leading, spacing: 7) {
      Label("同じ予報対象時刻の全雲量を比較", systemImage: "rectangle.split.2x1")
        .font(.headline)
      Text("左は物理方程式ベース、右はAI予報です。色は格子内の全雲量で、降水や雲頂高度の一致を意味しません。")
        .font(.caption)
        .foregroundStyle(.secondary)
      HStack {
        runLabel(physical)
        Spacer()
        runLabel(ai)
      }
    }
  }

  private func runLabel(_ series: RegionalWeatherSeries) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(modelTitle(series.model)).font(.caption.weight(.semibold))
      Text("run \(utcText(series.runDate))")
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }
  }

  private var framePair: (physical: RegionalWeatherFrame, ai: RegionalWeatherFrame)? {
    let candidates = physical.frames.flatMap { physicalFrame in
      ai.frames.map { aiFrame in (physicalFrame, aiFrame) }
    }
    return candidates
      .filter { abs($0.0.validTime.timeIntervalSince($0.1.validTime)) <= 30 * 60 }
      .min {
        abs($0.0.validTime.timeIntervalSince(targetValidTime))
          < abs($1.0.validTime.timeIntervalSince(targetValidTime))
      }
  }

  private func cloudMap(_ frame: RegionalWeatherFrame, title: String) -> some View {
    VStack(spacing: 6) {
      Text(title).font(.caption.weight(.semibold))
      Canvas { context, size in
        let columns = 30
        let rows = 24
        let cell = CGSize(width: size.width / CGFloat(columns), height: size.height / CGFloat(rows))
        for row in 0..<rows {
          for column in 0..<columns {
            let sourceRow = min(row * frame.height / rows, frame.height - 1)
            let sourceColumn = min(column * frame.width / columns, frame.width - 1)
            let value = frame.totalCloud[sourceRow * frame.width + sourceColumn]
            let color = Color(red: 0.05 + Double(value) * 0.9, green: 0.25 + Double(value) * 0.7, blue: 0.55 + Double(value) * 0.45)
            context.fill(
              Path(CGRect(x: CGFloat(column) * cell.width, y: CGFloat(row) * cell.height, width: cell.width + 0.5, height: cell.height + 0.5)),
              with: .color(color)
            )
          }
        }
      }
      .frame(height: 155)
      .clipShape(RoundedRectangle(cornerRadius: 10))
      Text("対象 \(utcText(frame.validTime)) · +\(frame.forecastHour)h")
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
  }

  private func differenceSummary(_ first: RegionalWeatherFrame, _ second: RegionalWeatherFrame) -> some View {
    let stats = cloudDifference(first, second)
    return VStack(alignment: .leading, spacing: 8) {
      Text("モデル差").font(.headline)
      LabeledContent("平均全雲量", value: String(format: "%+.0fポイント", stats.mean * 100))
      LabeledContent("雲量50%以上の面積差", value: String(format: "%+.0fポイント", stats.coverage * 100))
      LabeledContent("格子差の平均絶対値", value: String(format: "%.0fポイント", stats.absolute * 100))
      Text("正値はAIFSの方が多いことを示します。大差は描画差ではなく、入力モデルの予測差として切り分けられます。")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
  }

  private func cloudDifference(_ first: RegionalWeatherFrame, _ second: RegionalWeatherFrame) -> (mean: Float, coverage: Float, absolute: Float) {
    let rows = 80
    let columns = 100
    var firstSum: Float = 0
    var secondSum: Float = 0
    var firstCovered: Float = 0
    var secondCovered: Float = 0
    var absolute: Float = 0
    for row in 0..<rows {
      for column in 0..<columns {
        let firstValue = sampledCloud(first, row: row, column: column, rows: rows, columns: columns)
        let secondValue = sampledCloud(second, row: row, column: column, rows: rows, columns: columns)
        firstSum += firstValue
        secondSum += secondValue
        firstCovered += firstValue >= 0.5 ? 1 : 0
        secondCovered += secondValue >= 0.5 ? 1 : 0
        absolute += abs(firstValue - secondValue)
      }
    }
    let count = Float(rows * columns)
    return ((secondSum - firstSum) / count, (secondCovered - firstCovered) / count, absolute / count)
  }

  private func sampledCloud(_ frame: RegionalWeatherFrame, row: Int, column: Int, rows: Int, columns: Int) -> Float {
    let sourceRow = min(row * frame.height / rows, frame.height - 1)
    let sourceColumn = min(column * frame.width / columns, frame.width - 1)
    return frame.totalCloud[sourceRow * frame.width + sourceColumn]
  }

  private func modelTitle(_ model: RegionalForecastModel) -> String {
    switch model {
    case .gfs: "GFS"
    case .ecmwfIFS: "ECMWF IFS"
    case .ecmwfAIFS: "ECMWF AIFS"
    case .offline: "模式"
    }
  }

  private func utcText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "MM/dd HH'Z'"
    return formatter.string(from: date)
  }
}

struct Regional3DVerticalSectionView: View {
  private enum Route: String, CaseIterable, Identifiable {
    case japanPacific
    case philippinesJapan
    case southChinaSea
    var id: String { rawValue }
    var title: String {
      switch self {
      case .japanPacific: "東シナ海 → 日本東方"
      case .philippinesJapan: "フィリピン → 日本"
      case .southChinaSea: "南シナ海 → 九州"
      }
    }
    var endpoints: (Double, Double, Double, Double) {
      switch self {
      case .japanPacific: (28, 118, 38, 150)
      case .philippinesJapan: (12, 123, 35, 140)
      case .southChinaSea: (15, 112, 32, 130)
      }
    }
  }

  var frame: RegionalWeatherFrame
  @State private var route: Route = .japanPacific

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 14) {
        Picker("断面経路", selection: $route) {
          ForEach(Route.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)

        if let fields = frame.verticalCloudFields {
          sectionCanvas(fields)
            .frame(maxHeight: .infinity)
          legend
        } else {
          ContentUnavailableView(
            "鉛直データなし",
            systemImage: "square.stack.3d.up.slash",
            description: Text("このモデルは全雲量のみです。GFSまたはECMWF IFSで確認してください。")
          )
        }
      }
      .padding()
      .navigationTitle("鉛直断面")
      .navigationBarTitleDisplayMode(.inline)
    }
  }

  private func sectionCanvas(_ fields: RegionalVerticalCloudFields) -> some View {
    Canvas { context, size in
      let levels: [(pressure: String, cloud: [Float], humidity: [Float], ascent: [Float])] = [
        ("300 hPa", fields.cloudCover300, fields.relativeHumidity300, fields.verticalVelocity300),
        ("500 hPa", fields.cloudCover500, fields.relativeHumidity500, fields.verticalVelocity500),
        ("700 hPa", fields.cloudCover700, fields.relativeHumidity700, fields.verticalVelocity700)
      ]
      let samples = 80
      let bandHeight = size.height / CGFloat(levels.count)
      for (levelIndex, level) in levels.enumerated() {
        for sample in 0..<samples {
          let index = sectionIndex(sample: sample, sampleCount: samples)
          let cloud = min(max(level.cloud[index], 0), 1)
          let humidity = min(max(level.humidity[index], 0), 1)
          let upward = min(max(-level.ascent[index] / 1.2, 0), 1)
          let color = Color(
            red: 0.2 + Double(cloud) * 0.75,
            green: 0.35 + Double(humidity) * 0.6,
            blue: 0.55 + Double(cloud) * 0.45,
            opacity: 0.35 + Double(max(cloud, humidity * 0.55)) * 0.65
          )
          let width = size.width / CGFloat(samples)
          context.fill(
            Path(CGRect(x: CGFloat(sample) * width, y: CGFloat(levelIndex) * bandHeight, width: width + 0.5, height: bandHeight + 0.5)),
            with: .color(color)
          )
          if upward > 0.35 {
            let x = (CGFloat(sample) + 0.5) * width
            let y = (CGFloat(levelIndex) + 0.72) * bandHeight
            var path = Path()
            path.move(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x, y: y - CGFloat(upward) * bandHeight * 0.45))
            context.stroke(path, with: .color(.orange), lineWidth: 1)
          }
        }
        context.draw(
          Text(level.pressure).font(.caption2).foregroundStyle(.white),
          at: CGPoint(x: 29, y: CGFloat(levelIndex) * bandHeight + 11)
        )
      }
    }
    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    .overlay(alignment: .bottom) {
      let points = route.endpoints
      HStack {
        Text(String(format: "%.0fN %.0fE", points.0, points.1))
        Spacer()
        Text(String(format: "%.0fN %.0fE", points.2, points.3))
      }
      .font(.caption2.monospacedDigit())
      .padding(8)
    }
  }

  private func sectionIndex(sample: Int, sampleCount: Int) -> Int {
    let endpoints = route.endpoints
    let amount = Double(sample) / Double(max(sampleCount - 1, 1))
    let latitude = endpoints.0 + (endpoints.2 - endpoints.0) * amount
    let longitude = endpoints.1 + (endpoints.3 - endpoints.1) * amount
    let row = min(max(Int(round((frame.latitudeFirst - latitude) / frame.latitudeIncrement)), 0), frame.height - 1)
    let column = min(max(Int(round((longitude - frame.longitudeFirst) / frame.longitudeIncrement)), 0), frame.width - 1)
    return row * frame.width + column
  }

  private var legend: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("白: 雲量　青緑: 湿度　橙線: 上昇流").font(.caption)
      Text("3気圧面を結んだ診断用の模式断面です。連続高度の観測値ではありません。")
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
  }
}
