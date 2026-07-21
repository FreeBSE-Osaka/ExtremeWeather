import SwiftUI

struct ColdWaveView: View {
  @State private var phase: LoadingPhase = .loaded
  @State private var gfsProbe: ColdWaveModelProbe?
  @State private var probeMessage: String?

  private let bands = ColdWaveBand.defaultBands
  private let scenarios = SnowRainScenario.defaultScenarios
  private let models = ColdWaveModelSource.defaultSources

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        SectionBlock {
          VStack(alignment: .leading, spacing: 10) {
            Label("寒波観測", systemImage: "snowflake")
              .font(.title3.weight(.heavy))
            Text("上空寒気、降雪境界、積雪、大雪、南岸低気圧時の雪雨ラインを分けて監視します。一般天気ではなく、極端現象の判定補助に寄せています。")
              .font(.subheadline)
              .foregroundStyle(.secondary)
            HStack(spacing: 8) {
              Button {
                fetchGFSProbe()
              } label: {
                Label("GFS診断", systemImage: "arrow.down.doc")
              }
              .buttonStyle(.borderedProminent)
              .disabled(phase == .loading)

              if phase == .loading {
                ProgressView()
                  .controlSize(.small)
              }
            }
            .font(.caption.weight(.semibold))
          }
        }

        SectionBlock(title: "監視ライン") {
          VStack(spacing: 10) {
            ForEach(bands) { band in
              ColdWaveBandRow(band: band)
            }
          }
        }

        SectionBlock(title: "南岸低気圧・雪雨ライン") {
          VStack(spacing: 10) {
            ForEach(scenarios) { scenario in
              SnowRainScenarioRow(scenario: scenario)
            }
          }
        }

        SectionBlock(title: "モデル接続") {
          VStack(spacing: 10) {
            ForEach(models) { source in
              ColdWaveModelSourceRow(source: source, probe: source.id == "gfs" ? gfsProbe : nil)
            }
            if let probeMessage {
              Text(probeMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }

        SectionBlock(title: "判定メモ") {
          VStack(alignment: .leading, spacing: 8) {
            Label("単独条件で断定しない", systemImage: "exclamationmark.triangle")
              .font(.headline)
            Text("850hPa寒気だけでは地上の雪雨を決めず、地上気温、湿球温度、降水強度、残留寒気、低気圧位置を組み合わせます。")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 14)
    }
    .background(Color(.systemGroupedBackground))
    .navigationTitle("寒波")
  }

  private func fetchGFSProbe() {
    guard phase != .loading else {
      return
    }
    phase = .loading
    probeMessage = nil

    Task {
      do {
        let probe = try await ColdWaveGFSProbeClient.live.fetchLatestProbe()
        await MainActor.run {
          gfsProbe = probe
          probeMessage = "GFS寒波診断GRIBを取得しました。\(probe.byteText)"
          phase = .loaded
        }
      } catch {
        await MainActor.run {
          probeMessage = error.localizedDescription
          phase = .failed(error.localizedDescription)
        }
      }
    }
  }
}

private struct ColdWaveBandRow: View {
  var band: ColdWaveBand

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: band.systemImage)
          .foregroundStyle(band.tint)
          .frame(width: 22)
        VStack(alignment: .leading, spacing: 2) {
          Text(band.title)
            .font(.headline)
          Text(band.threshold)
            .font(.caption.weight(.semibold))
            .foregroundStyle(band.tint)
        }
        Spacer()
        Text(band.priority)
          .font(.caption.weight(.bold))
          .foregroundStyle(.white)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(band.tint, in: Capsule())
      }
      Text(band.detail)
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
    .padding(10)
    .background(.background, in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct SectionBlock<Content: View>: View {
  var title: String?
  @ViewBuilder var content: Content

  init(title: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let title {
        Text(title)
          .font(.headline)
      }
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(.background, in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct SnowRainScenarioRow: View {
  var scenario: SnowRainScenario

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(scenario.title, systemImage: scenario.systemImage)
          .font(.headline)
          .foregroundStyle(scenario.tint)
        Spacer()
        Text(scenario.confidenceLabel)
          .font(.caption.weight(.bold))
          .foregroundStyle(scenario.tint)
      }
      Text(scenario.detail)
        .font(.subheadline)
        .foregroundStyle(.secondary)
      HStack(spacing: 6) {
        ForEach(scenario.requiredSignals, id: \.self) { signal in
          Text(signal)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(scenario.tint.opacity(0.12), in: Capsule())
        }
      }
    }
    .padding(10)
    .background(.background, in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct ColdWaveModelSourceRow: View {
  var source: ColdWaveModelSource
  var probe: ColdWaveModelProbe?

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: source.systemImage)
        .foregroundStyle(source.tint)
        .frame(width: 24)
      VStack(alignment: .leading, spacing: 4) {
        Text(source.title)
          .font(.headline)
        Text(probe?.summaryText ?? source.detail)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Text(probe == nil ? source.status : "取得済")
        .font(.caption.weight(.bold))
        .foregroundStyle(source.tint)
    }
    .padding(10)
    .background(.background, in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct ColdWaveBand: Identifiable {
  var id: String
  var title: String
  var threshold: String
  var detail: String
  var priority: String
  var systemImage: String
  var tint: Color

  static let defaultBands = [
    ColdWaveBand(
      id: "upper-cold-air",
      title: "上空寒気ライン",
      threshold: "850hPa -6/-9/-12度",
      detail: "平地雪の目安、強い寒気流入、災害級寒気を段階化します。地上気温だけで判断しません。",
      priority: "基準",
      systemImage: "thermometer.snowflake",
      tint: .cyan
    ),
    ColdWaveBand(
      id: "snowfall-line",
      title: "降雪ライン",
      threshold: "0度線、湿球0度、降水強度",
      detail: "雨雪境界を推定します。南岸低気圧時は地上の残留寒気を別条件として重く見ます。",
      priority: "重要",
      systemImage: "cloud.snow",
      tint: .blue
    ),
    ColdWaveBand(
      id: "snow-cover-line",
      title: "積雪ライン",
      threshold: "降雪継続、地表温度、既存積雪",
      detail: "降るかではなく積もるかを分けます。都市部では短時間強雪と夜間冷却を強めに扱います。",
      priority: "警戒",
      systemImage: "mountain.2",
      tint: .indigo
    ),
    ColdWaveBand(
      id: "heavy-snow-line",
      title: "大雪ライン",
      threshold: "強い寒気 + 持続降水 + 風向収束",
      detail: "日本海側の筋状雲、山雪/里雪、南岸低気圧の広域降雪を別々に見ます。",
      priority: "高",
      systemImage: "exclamationmark.triangle.fill",
      tint: .red
    )
  ]
}

private struct SnowRainScenario: Identifiable {
  var id: String
  var title: String
  var detail: String
  var requiredSignals: [String]
  var confidenceLabel: String
  var systemImage: String
  var tint: Color

  static let defaultScenarios = [
    SnowRainScenario(
      id: "south-coast-low-residual-cold",
      title: "南岸低気圧 + 残留寒気",
      detail: "低気圧が本州南岸を進み、関東内陸や近畿内陸に冷気が残る場合は、850hPaだけでなく地上付近の冷気滞留を重視します。",
      requiredSignals: ["MSLP低気圧", "850寒気", "湿球0度", "降水域"],
      confidenceLabel: "雪雨境界",
      systemImage: "snowflake.circle",
      tint: .purple
    ),
    SnowRainScenario(
      id: "japan-sea-convergence",
      title: "日本海側 筋状降雪",
      detail: "寒気移流と季節風、収束帯、海面水温差で短時間大雪を見ます。平地より山沿いの増幅を別扱いします。",
      requiredSignals: ["風向", "寒気移流", "収束", "降水強度"],
      confidenceLabel: "大雪監視",
      systemImage: "wind.snow",
      tint: .blue
    ),
    SnowRainScenario(
      id: "urban-freezing",
      title: "都市部 路面凍結残留",
      detail: "降雪後に寒気が残る場合、翌朝の凍結や交通影響を監視します。積雪量だけではなく最低気温と風を組み合わせます。",
      requiredSignals: ["残雪", "氷点下", "風", "夜間冷却"],
      confidenceLabel: "残留寒気",
      systemImage: "road.lanes",
      tint: .teal
    )
  ]
}

private struct ColdWaveModelSource: Identifiable {
  var id: String
  var title: String
  var detail: String
  var status: String
  var systemImage: String
  var tint: Color

  static let defaultSources = [
    ColdWaveModelSource(
      id: "gfs",
      title: "GFS",
      detail: "NOMADSから850hPa気温、海面気圧、降水、積雪系の軽量GRIB診断取得を開始できます。",
      status: "診断可",
      systemImage: "globe.americas",
      tint: .green
    ),
    ColdWaveModelSource(
      id: "gsm",
      title: "GSM",
      detail: "JMA GSMは日本域の雪雨境界に向く候補です。配信経路を確認後に接続します。",
      status: "接続待ち",
      systemImage: "map",
      tint: .orange
    ),
    ColdWaveModelSource(
      id: "ecmwf",
      title: "ECMWF",
      detail: "寒波の大局判断に強い候補です。無料で扱える範囲とライセンスを分けて接続します。",
      status: "確認待ち",
      systemImage: "lock.doc",
      tint: .secondary
    )
  ]
}

private struct ColdWaveModelProbe: Equatable {
  var sourceURL: URL
  var fileURL: URL
  var byteCount: Int
  var fetchedAt: Date
  var runDate: Date
  var cycleHourUTC: Int
  var diagnostics: ColdWaveDiagnostics?

  var byteText: String {
    ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
  }

  var summaryText: String {
    if let diagnostics {
      return "最新候補 \(cycleHourUTC)Z run、\(byteText)。\(diagnostics.summaryText)"
    }
    return "最新候補 \(cycleHourUTC)Z run、\(byteText)。850hPa寒気/海面気圧/降水/積雪系の診断GRIBを保存済み。"
  }
}

private struct ColdWaveGFSProbeClient {
  var fetchLatestProbe: @Sendable () async throws -> ColdWaveModelProbe

  static let live = ColdWaveGFSProbeClient {
    let baseRequest = NOMADSGFSWindRequest.latestLikelyRun(bounds: .japanColdWaveBounds)
    let request = ColdWaveGFSRequest(baseRequest: baseRequest)
    guard let url = request.url() else {
      throw ColdWaveGFSProbeError.invalidURL
    }
    var urlRequest = URLRequest(url: url)
    urlRequest.timeoutInterval = 30
    urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
    let (data, response) = try await URLSession.shared.data(for: urlRequest)
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw ColdWaveGFSProbeError.badStatus(httpResponse.statusCode)
    }
    guard data.coldWaveIsLikelyGRIB2 else {
      throw ColdWaveGFSProbeError.unsupportedPayload(data.coldWavePreviewText)
    }
    let directory = try ColdWaveGFSProbeClient.cacheDirectory()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fileURL = directory.appendingPathComponent(request.cacheKey).appendingPathExtension("grib2")
    try data.write(to: fileURL, options: [.atomic])
    let diagnostics = try? ColdWaveGRIBDiagnosticsDecoder().decode(from: data)
    return ColdWaveModelProbe(
      sourceURL: url,
      fileURL: fileURL,
      byteCount: data.count,
      fetchedAt: Date(),
      runDate: baseRequest.runDate,
      cycleHourUTC: baseRequest.cycleHourUTC,
      diagnostics: diagnostics
    )
  }

  private static func cacheDirectory() throws -> URL {
    let baseURL = try FileManager.default.url(
      for: .cachesDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    )
    return baseURL.appendingPathComponent("ExtremeWeather", isDirectory: true)
      .appendingPathComponent("coldwave", isDirectory: true)
  }
}

private struct ColdWaveGFSRequest {
  var baseRequest: NOMADSGFSWindRequest

  func url() -> URL? {
    var components = URLComponents(string: "https://nomads.ncep.noaa.gov/cgi-bin/filter_gfs_0p25.pl")
    components?.queryItems = [
      URLQueryItem(name: "dir", value: baseRequest.directoryPath),
      URLQueryItem(name: "file", value: baseRequest.fileName),
      URLQueryItem(name: "lev_2_m_above_ground", value: "on"),
      URLQueryItem(name: "lev_850_mb", value: "on"),
      URLQueryItem(name: "lev_mean_sea_level", value: "on"),
      URLQueryItem(name: "lev_surface", value: "on"),
      URLQueryItem(name: "var_TMP", value: "on"),
      URLQueryItem(name: "var_PRMSL", value: "on"),
      URLQueryItem(name: "var_APCP", value: "on"),
      URLQueryItem(name: "var_WEASD", value: "on"),
      URLQueryItem(name: "subregion", value: ""),
      URLQueryItem(name: "leftlon", value: "120"),
      URLQueryItem(name: "rightlon", value: "150"),
      URLQueryItem(name: "toplat", value: "48"),
      URLQueryItem(name: "bottomlat", value: "24")
    ]
    return components?.url
  }

  var cacheKey: String {
    "gfs_coldwave_\(baseRequest.cacheKey)"
  }
}

private enum ColdWaveGFSProbeError: LocalizedError {
  case invalidURL
  case badStatus(Int)
  case unsupportedPayload(String)

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      return "GFS寒波診断URLを作成できませんでした。"
    case .badStatus(let status):
      return "GFS寒波診断の取得に失敗しました。HTTP \(status)"
    case .unsupportedPayload(let preview):
      return "GFS寒波診断がGRIB2ではありません。\(preview)"
    }
  }
}

private struct ColdWaveDiagnostics: Equatable {
  var minimum850TemperatureC: Double?
  var minimum2mTemperatureC: Double?
  var minimumSeaLevelPressureHPa: Double?
  var maximumPrecipitationMM: Double?
  var maximumSnowWaterEquivalentMM: Double?
  var messageCount: Int

  var summaryText: String {
    var parts: [String] = []
    if let minimum850TemperatureC {
      parts.append(String(format: "850hPa %.1f度", minimum850TemperatureC))
    }
    if let minimum2mTemperatureC {
      parts.append(String(format: "2m %.1f度", minimum2mTemperatureC))
    }
    if let minimumSeaLevelPressureHPa {
      parts.append(String(format: "MSLP %.0fhPa", minimumSeaLevelPressureHPa))
    }
    if let maximumPrecipitationMM {
      parts.append(String(format: "降水 %.1fmm", maximumPrecipitationMM))
    }
    if let maximumSnowWaterEquivalentMM {
      parts.append(String(format: "積雪水当量 %.1fmm", maximumSnowWaterEquivalentMM))
    }
    if parts.isEmpty {
      return "\(messageCount)要素を取得、診断値は未判定。"
    }
    return parts.joined(separator: " / ")
  }
}

private struct ColdWaveGRIBDiagnosticsDecoder {
  func decode(from data: Data) throws -> ColdWaveDiagnostics {
    let messages = try ColdWaveGRIBMessage.messages(in: data)
    var minimum850TemperatureC: Double?
    var minimum2mTemperatureC: Double?
    var minimumSeaLevelPressureHPa: Double?
    var maximumPrecipitationMM: Double?
    var maximumSnowWaterEquivalentMM: Double?

    for message in messages {
      let values = try message.decodeValues(from: data)
      guard !values.isEmpty else {
        continue
      }
      if message.isTemperature850 {
        minimum850TemperatureC = min(minimum850TemperatureC, values.min().map { $0 - 273.15 })
      } else if message.isTemperature2m {
        minimum2mTemperatureC = min(minimum2mTemperatureC, values.min().map { $0 - 273.15 })
      } else if message.isSeaLevelPressure {
        minimumSeaLevelPressureHPa = min(minimumSeaLevelPressureHPa, values.min().map { $0 / 100.0 })
      } else if message.isTotalPrecipitation {
        maximumPrecipitationMM = max(maximumPrecipitationMM, values.max())
      } else if message.isSnowWaterEquivalent {
        maximumSnowWaterEquivalentMM = max(maximumSnowWaterEquivalentMM, values.max())
      }
    }

    return ColdWaveDiagnostics(
      minimum850TemperatureC: minimum850TemperatureC,
      minimum2mTemperatureC: minimum2mTemperatureC,
      minimumSeaLevelPressureHPa: minimumSeaLevelPressureHPa,
      maximumPrecipitationMM: maximumPrecipitationMM,
      maximumSnowWaterEquivalentMM: maximumSnowWaterEquivalentMM,
      messageCount: messages.count
    )
  }

  private func min(_ current: Double?, _ candidate: Double?) -> Double? {
    guard let candidate else {
      return current
    }
    guard let current else {
      return candidate
    }
    return Swift.min(current, candidate)
  }

  private func max(_ current: Double?, _ candidate: Double?) -> Double? {
    guard let candidate else {
      return current
    }
    guard let current else {
      return candidate
    }
    return Swift.max(current, candidate)
  }
}

private struct ColdWaveGRIBMessage {
  var discipline: Int
  var parameterCategory: Int
  var parameterNumber: Int
  var firstSurfaceType: Int
  var firstSurfaceValue: Int
  var valueCount: Int
  var referenceValue: Double
  var binaryScaleFactor: Int
  var decimalScaleFactor: Int
  var bitsPerValue: Int
  var dataOffset: Int

  var isTemperature850: Bool {
    discipline == 0 && parameterCategory == 0 && parameterNumber == 0 && firstSurfaceType == 100 && firstSurfaceValue == 85000
  }

  var isTemperature2m: Bool {
    discipline == 0 && parameterCategory == 0 && parameterNumber == 0 && firstSurfaceType == 103 && firstSurfaceValue == 2
  }

  var isSeaLevelPressure: Bool {
    discipline == 0 && parameterCategory == 3 && parameterNumber == 1
  }

  var isTotalPrecipitation: Bool {
    discipline == 0 && parameterCategory == 1 && parameterNumber == 8
  }

  var isSnowWaterEquivalent: Bool {
    discipline == 0 && parameterCategory == 1 && parameterNumber == 13
  }

  static func messages(in data: Data) throws -> [ColdWaveGRIBMessage] {
    var messages: [ColdWaveGRIBMessage] = []
    var searchOffset = 0
    while let start = data.range(of: Data("GRIB".utf8), options: [], in: searchOffset..<data.count)?.lowerBound {
      guard start + 16 <= data.count else {
        throw ColdWaveGRIBError.invalidGRIB2
      }
      let discipline = Int(data.coldWaveUInt8(at: start + 6))
      let totalLength = Int(data.coldWaveUInt64(at: start + 8))
      let end = start + totalLength
      guard totalLength > 20, end <= data.count else {
        throw ColdWaveGRIBError.invalidGRIB2
      }

      var sections: [Int: (offset: Int, length: Int)] = [:]
      var offset = start + 16
      while offset < end {
        if offset + 4 <= data.count, data[offset..<offset + 4] == Data("7777".utf8) {
          break
        }
        guard offset + 5 <= data.count else {
          throw ColdWaveGRIBError.invalidGRIB2
        }
        let sectionLength = Int(data.coldWaveUInt32(at: offset))
        let sectionNumber = Int(data.coldWaveUInt8(at: offset + 4))
        guard sectionLength >= 5, offset + sectionLength <= data.count else {
          throw ColdWaveGRIBError.invalidGRIB2
        }
        sections[sectionNumber] = (offset, sectionLength)
        offset += sectionLength
      }

      guard let section4 = sections[4],
            let section5 = sections[5],
            let section6 = sections[6],
            let section7 = sections[7] else {
        throw ColdWaveGRIBError.invalidGRIB2
      }

      let productTemplate = Int(data.coldWaveUInt16(at: section4.offset + 7))
      guard productTemplate == 0 || productTemplate == 8 else {
        searchOffset = end
        continue
      }
      let dataTemplate = Int(data.coldWaveUInt16(at: section5.offset + 9))
      let bitmapIndicator = data.coldWaveUInt8(at: section6.offset + 5)
      guard dataTemplate == 0, bitmapIndicator == 255 else {
        searchOffset = end
        continue
      }

      let firstSurfaceType = Int(data.coldWaveUInt8(at: section4.offset + 22))
      let firstSurfaceScale = Int(data.coldWaveInt8(at: section4.offset + 23))
      let rawFirstSurfaceValue = Int(data.coldWaveUInt32(at: section4.offset + 24))
      let firstSurfaceValue = Int(Double(rawFirstSurfaceValue) / pow(10.0, Double(firstSurfaceScale)))

      messages.append(
        ColdWaveGRIBMessage(
          discipline: discipline,
          parameterCategory: Int(data.coldWaveUInt8(at: section4.offset + 9)),
          parameterNumber: Int(data.coldWaveUInt8(at: section4.offset + 10)),
          firstSurfaceType: firstSurfaceType,
          firstSurfaceValue: firstSurfaceValue,
          valueCount: Int(data.coldWaveUInt32(at: section5.offset + 5)),
          referenceValue: Double(data.coldWaveFloat32(at: section5.offset + 11)),
          binaryScaleFactor: Int(data.coldWaveInt16(at: section5.offset + 15)),
          decimalScaleFactor: Int(data.coldWaveInt16(at: section5.offset + 17)),
          bitsPerValue: Int(data.coldWaveUInt8(at: section5.offset + 19)),
          dataOffset: section7.offset + 5
        )
      )

      searchOffset = end
    }

    guard !messages.isEmpty else {
      throw ColdWaveGRIBError.invalidGRIB2
    }
    return messages
  }

  func decodeValues(from data: Data) throws -> [Double] {
    guard valueCount > 0 else {
      return []
    }
    if bitsPerValue == 0 {
      return Array(repeating: referenceValue / pow(10.0, Double(decimalScaleFactor)), count: valueCount)
    }
    var values: [Double] = []
    values.reserveCapacity(valueCount)
    let binaryScale = pow(2.0, Double(binaryScaleFactor))
    let decimalScale = pow(10.0, Double(decimalScaleFactor))
    var bitOffset = 0

    for _ in 0..<valueCount {
      var packed = 0
      for _ in 0..<bitsPerValue {
        let byte = data.coldWaveUInt8(at: dataOffset + bitOffset / 8)
        let bit = (byte >> UInt8(7 - (bitOffset % 8))) & 1
        packed = (packed << 1) | Int(bit)
        bitOffset += 1
      }
      values.append((referenceValue + Double(packed) * binaryScale) / decimalScale)
    }

    return values
  }
}

private enum ColdWaveGRIBError: LocalizedError {
  case invalidGRIB2

  var errorDescription: String? {
    "GFS寒波診断GRIB2を読み取れませんでした。"
  }
}

private extension NOMADSGFSWindRequest.Bounds {
  static let japanColdWaveBounds = NOMADSGFSWindRequest.Bounds(
    leftLongitude: 120,
    rightLongitude: 150,
    topLatitude: 48,
    bottomLatitude: 24
  )
}

private extension Data {
  var coldWaveIsLikelyGRIB2: Bool {
    starts(with: Data([0x47, 0x52, 0x49, 0x42]))
  }

  var coldWavePreviewText: String {
    String(data: prefix(160), encoding: .utf8) ?? "binary payload"
  }

  func coldWaveUInt8(at offset: Int) -> UInt8 {
    self[offset]
  }

  func coldWaveInt8(at offset: Int) -> Int8 {
    Int8(bitPattern: coldWaveUInt8(at: offset))
  }

  func coldWaveUInt16(at offset: Int) -> UInt16 {
    UInt16(self[offset]) << 8 | UInt16(self[offset + 1])
  }

  func coldWaveInt16(at offset: Int) -> Int16 {
    Int16(bitPattern: coldWaveUInt16(at: offset))
  }

  func coldWaveUInt32(at offset: Int) -> UInt32 {
    UInt32(self[offset]) << 24 |
      UInt32(self[offset + 1]) << 16 |
      UInt32(self[offset + 2]) << 8 |
      UInt32(self[offset + 3])
  }

  func coldWaveUInt64(at offset: Int) -> UInt64 {
    UInt64(coldWaveUInt32(at: offset)) << 32 | UInt64(coldWaveUInt32(at: offset + 4))
  }

  func coldWaveFloat32(at offset: Int) -> Float {
    Float(bitPattern: coldWaveUInt32(at: offset))
  }
}

#Preview {
  NavigationStack {
    ColdWaveView()
  }
}
