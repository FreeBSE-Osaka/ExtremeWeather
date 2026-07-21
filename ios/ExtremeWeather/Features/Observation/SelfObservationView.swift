import Charts
import SwiftUI

struct SelfObservationView: View {
  @StateObject private var sensor = DeviceObservationManager()
  @StateObject private var store = SelfObservationStore.shared
  @StateObject private var locationStore = MonitoringLocationStore.shared
  @AppStorage("selfObservation.retentionDays") private var retentionDays = 14
  @AppStorage("selfObservation.autoRecording") private var autoRecording = false
  @AppStorage("selfObservation.autoIntervalMinutes") private var autoIntervalMinutes = 30
  @AppStorage("selfObservation.windCalibration") private var windCalibration = 1.0
  @State private var forecast: LocationHazardForecast?
  @State private var phaseMessage: String?
  @State private var exportURL: URL?

  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 6) {
          Label("セルフ観測", systemImage: "waveform.path.ecg")
            .font(.headline)
          Text("端末センサーの実測と公開気象データの推定値を分けて記録します。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
      }

      Section("監視地点") {
        if let location = locationStore.snapshot {
          LabeledContent("地点", value: location.name)
          LabeledContent("座標", value: location.coordinateText)
        } else {
          Text("設定でGPSまたは手動の監視地点を指定してください。")
            .foregroundStyle(.secondary)
        }
      }

      Section("端末観測") {
        MeasurementRow(
          title: "気圧計",
          value: value(sensor.devicePressureHPa, unit: "hPa"),
          detail: sensor.pressureAvailable ? "iPhone内蔵気圧計" : "この環境では利用不可",
          systemImage: "gauge.with.dots.needle.50percent"
        )
        MeasurementRow(
          title: "相対高度",
          value: value(sensor.relativeAltitudeM, unit: "m"),
          detail: "観測開始時からの変化",
          systemImage: "arrow.up.and.down"
        )
        MeasurementRow(
          title: "マイク風速参考値",
          value: value(sensor.estimatedWindSpeedMS, unit: "m/s"),
          detail: "端末・持ち方・ケースに依存する校正値",
          systemImage: "wind"
        )
        if let decibels = sensor.microphoneLevelDB {
          LabeledContent("マイク入力", value: String(format: "%.1fdBFS", decibels))
        }

        Button {
          if sensor.isMeasuring {
            sensor.stop()
          } else {
            sensor.windCalibration = windCalibration
            Task { await sensor.start() }
          }
        } label: {
          Label(sensor.isMeasuring ? "観測を停止" : "端末観測を開始", systemImage: sensor.isMeasuring ? "stop.fill" : "record.circle")
        }
        .buttonStyle(.borderedProminent)

        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text("風速校正")
            Spacer()
            Text(String(format: "×%.2f", windCalibration))
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
          Slider(value: $windCalibration, in: 0.25...2.5, step: 0.05)
            .onChange(of: windCalibration) { _, value in
              sensor.windCalibration = value
            }
        }

        Text("マイク値は風切り音からの参考推定で、風速計の実測ではありません。既知風速との比較で校正して利用してください。")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }

      Section("公開データ") {
        MeasurementRow(title: "気温", value: value(forecast?.currentTemperatureC, unit: "℃"), detail: "Open-Meteo", systemImage: "thermometer.medium")
        MeasurementRow(title: "降水量", value: value(forecast?.currentPrecipitationMM, unit: "mm"), detail: "現在値", systemImage: "drop")
        MeasurementRow(title: "海面更正気圧", value: value(forecast?.currentPressureHPa, unit: "hPa"), detail: "内蔵気圧計とは基準が異なります", systemImage: "barometer")
        MeasurementRow(title: "10m風速", value: value(forecast?.currentWindSpeedMS, unit: "m/s"), detail: "モデル・観測統合値", systemImage: "wind")
        MeasurementRow(title: "湿度", value: value(forecast?.currentRelativeHumidityPercent, unit: "%"), detail: "地上2m", systemImage: "humidity")
        MeasurementRow(title: "雲量", value: value(forecast?.currentCloudCoverPercent, unit: "%"), detail: "全天", systemImage: "cloud")

        Button {
          Task { await refreshForecast() }
        } label: {
          Label("現在値を更新", systemImage: "arrow.clockwise")
        }
      }

      Section("履歴記録") {
        Button {
          Task { await recordNow() }
        } label: {
          Label("現在値を記録", systemImage: "plus.circle")
        }
        .disabled(locationStore.snapshot == nil)

        Toggle("アプリ使用中に自動記録", isOn: $autoRecording)
        Picker("記録間隔", selection: $autoIntervalMinutes) {
          Text("15分").tag(15)
          Text("30分").tag(30)
          Text("1時間").tag(60)
        }
        .disabled(!autoRecording)
        Picker("保存期間", selection: $retentionDays) {
          ForEach([1, 3, 7, 14, 30, 90], id: \.self) { days in
            Text("\(days)日").tag(days)
          }
        }
        LabeledContent("保存件数", value: "\(store.samples.count)件")

        if let exportURL {
          ShareLink(item: exportURL) {
            Label("CSVを共有", systemImage: "square.and.arrow.up")
          }
        } else {
          Button {
            do {
              exportURL = try store.makeCSVExport()
            } catch {
              phaseMessage = error.localizedDescription
            }
          } label: {
            Label("CSVを書き出す", systemImage: "doc.badge.arrow.up")
          }
          .disabled(store.samples.isEmpty)
        }

        if !store.samples.isEmpty {
          Button("履歴を消去", role: .destructive) { store.clear() }
        }
      }

      if !store.samples.isEmpty {
        Section("気圧推移") {
          Chart(store.samples.suffix(240)) { sample in
            if let pressure = sample.devicePressureHPa ?? sample.externalPressureHPa {
              LineMark(
                x: .value("時刻", sample.recordedAt),
                y: .value("気圧", pressure)
              )
              .foregroundStyle(.blue)
              .interpolationMethod(.catmullRom)
              PointMark(
                x: .value("時刻", sample.recordedAt),
                y: .value("気圧", pressure)
              )
              .foregroundStyle(.blue)
            }
          }
          .chartYScale(domain: pressureDomain)
          .frame(height: 180)
        }

        Section("風速推移") {
          Chart(store.samples.suffix(240)) { sample in
            if let wind = sample.estimatedWindSpeedMS ?? sample.externalWindSpeedMS {
              LineMark(
                x: .value("時刻", sample.recordedAt),
                y: .value("風速", wind)
              )
              .foregroundStyle(.teal)
              .interpolationMethod(.catmullRom)
              PointMark(
                x: .value("時刻", sample.recordedAt),
                y: .value("風速", wind)
              )
              .foregroundStyle(.teal)
            }
          }
          .chartYScale(domain: windDomain)
          .frame(height: 180)
        }
      }

      WeatherAIAnalysisSection(
        location: locationStore.snapshot,
        forecast: forecast,
        observations: store.samples
      )

      if let message = sensor.message ?? phaseMessage {
        Section("状態") {
          Text(message)
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
    }
    .navigationTitle("観測・AI分析")
    .task { await refreshForecast() }
    .task(id: autoRecording) {
      guard autoRecording else { return }
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(Double(autoIntervalMinutes * 60)))
        guard !Task.isCancelled else { break }
        await recordNow()
      }
    }
    .onChange(of: retentionDays) { _, days in
      store.applyRetention(days: days)
    }
    .onDisappear { sensor.stop() }
  }

  private func refreshForecast() async {
    guard let location = locationStore.snapshot else { return }
    do {
      forecast = try await LocationHazardForecastService.fetch(for: location)
      phaseMessage = nil
    } catch {
      phaseMessage = error.localizedDescription
    }
  }

  private func recordNow() async {
    guard let location = locationStore.snapshot else { return }
    if forecast == nil { await refreshForecast() }
    let sample = SelfObservationSample(
      id: UUID(),
      recordedAt: Date(),
      locationName: location.name,
      latitude: location.latitude,
      longitude: location.longitude,
      devicePressureHPa: sensor.devicePressureHPa,
      relativeAltitudeM: sensor.relativeAltitudeM,
      microphoneLevelDB: sensor.microphoneLevelDB,
      estimatedWindSpeedMS: sensor.estimatedWindSpeedMS,
      externalTemperatureC: forecast?.currentTemperatureC,
      externalPrecipitationMM: forecast?.currentPrecipitationMM,
      externalPressureHPa: forecast?.currentPressureHPa,
      externalWindSpeedMS: forecast?.currentWindSpeedMS,
      externalHumidityPercent: forecast?.currentRelativeHumidityPercent,
      externalCloudCoverPercent: forecast?.currentCloudCoverPercent
    )
    store.append(sample, retentionDays: retentionDays)
    exportURL = nil
    phaseMessage = "観測値を記録しました。"
  }

  private func value(_ value: Double?, unit: String) -> String {
    guard let value else { return "未取得" }
    return String(format: "%.1f%@", value, unit)
  }

  private var pressureDomain: ClosedRange<Double> {
    let values = store.samples.compactMap { $0.devicePressureHPa ?? $0.externalPressureHPa }
    guard let minimum = values.min(), let maximum = values.max() else { return 980...1_040 }
    let margin = max((maximum - minimum) * 0.20, 2)
    return (minimum - margin)...(maximum + margin)
  }

  private var windDomain: ClosedRange<Double> {
    let maximum = store.samples.compactMap { $0.estimatedWindSpeedMS ?? $0.externalWindSpeedMS }.max() ?? 0
    return 0...max(5, maximum * 1.20)
  }
}

private struct MeasurementRow: View {
  var title: String
  var value: String
  var detail: String
  var systemImage: String

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: systemImage)
        .foregroundStyle(.blue)
        .frame(width: 22)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(detail)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Text(value)
        .font(.body.monospacedDigit())
    }
  }
}

private struct WeatherAIAnalysisSection: View {
  var location: MonitoringLocationSnapshot?
  var forecast: LocationHazardForecast?
  var observations: [SelfObservationSample]
  @AppStorage("openAI.weatherModel") private var modelRaw = OpenAIWeatherModel.efficient.rawValue
  @State private var enteredKey = ""
  @State private var hasSavedKey = OpenAIAPIKeyStore.load() != nil
  @State private var phase = AIAnalysisPhase.idle
  @State private var result: OpenAIWeatherAnalysisResult?

  var body: some View {
    Section("AI極端気象分析") {
      SecureField(hasSavedKey ? "保存済み（変更時のみ入力）" : "OpenAI APIキー", text: $enteredKey)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()

      HStack {
        Button("Keychainへ保存") {
          do {
            try OpenAIAPIKeyStore.save(enteredKey)
            enteredKey = ""
            hasSavedKey = true
            phase = .message("APIキーを端末内Keychainへ保存しました。")
          } catch {
            phase = .failed(error.localizedDescription)
          }
        }
        .disabled(enteredKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        if hasSavedKey {
          Button("削除", role: .destructive) {
            OpenAIAPIKeyStore.delete()
            hasSavedKey = false
            result = nil
          }
        }
      }

      Picker("モデル", selection: $modelRaw) {
        ForEach(OpenAIWeatherModel.allCases) { model in
          Text(model.title).tag(model.rawValue)
        }
      }

      HStack {
        Button {
          Task { await testConnection() }
        } label: {
          Label("接続テスト", systemImage: "network")
        }
        .disabled(!hasSavedKey || phase.isWorking)

        Button {
          Task { await analyze() }
        } label: {
          Label("現在地を分析", systemImage: "sparkles")
        }
        .buttonStyle(.borderedProminent)
        .disabled(location == nil || forecast == nil || !hasSavedKey || phase.isWorking)
      }

      if phase.isWorking {
        ProgressView("AI分析中")
      }
      if let text = phase.text {
        Text(text)
          .font(.footnote)
          .foregroundStyle(phase.isFailure ? .red : .secondary)
      }
      if let result {
        WeatherAnalysisText(text: result.text)
          .textSelection(.enabled)
        LabeledContent("モデル", value: result.model)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Text("参考分析です。気象庁の警報・注意報や自治体の避難情報を優先してください。APIキーはアプリへ同梱せず、利用者本人のKeychainにだけ保存します。")
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
  }

  private var selectedModel: OpenAIWeatherModel {
    OpenAIWeatherModel(rawValue: modelRaw) ?? .efficient
  }

  private func testConnection() async {
    phase = .working
    do {
      let reply = try await OpenAIWeatherAnalysisService.testConnection(model: selectedModel)
      phase = .message(reply.isEmpty ? "接続できました。" : reply)
    } catch {
      phase = .failed(error.localizedDescription)
    }
  }

  private func analyze() async {
    guard let location, let forecast else { return }
    phase = .working
    do {
      result = try await OpenAIWeatherAnalysisService.analyze(
        location: location,
        forecast: forecast,
        observations: observations,
        model: selectedModel
      )
      phase = .message("観測値と16日予報から参考分析を更新しました。")
    } catch {
      phase = .failed(error.localizedDescription)
    }
  }

}

private struct WeatherAnalysisText: View {
  var text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
        if line.hasPrefix("## ") {
          Text(inline(String(line.dropFirst(3))))
            .font(.headline)
            .padding(.top, 3)
        } else if line.hasPrefix("- ") {
          HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("•")
            Text(inline(String(line.dropFirst(2))))
          }
        } else {
          Text(inline(line))
        }
      }
    }
  }

  private var lines: [String] {
    text.split(whereSeparator: \.isNewline)
      .map(String.init)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  private func inline(_ value: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace
    )
    return (try? AttributedString(markdown: value, options: options)) ?? AttributedString(value)
  }
}

private enum AIAnalysisPhase: Equatable {
  case idle
  case working
  case message(String)
  case failed(String)

  var isWorking: Bool { self == .working }
  var isFailure: Bool {
    if case .failed = self { return true }
    return false
  }
  var text: String? {
    switch self {
    case .message(let text), .failed(let text): text
    case .idle, .working: nil
    }
  }
}

#Preview {
  NavigationStack { SelfObservationView() }
}
