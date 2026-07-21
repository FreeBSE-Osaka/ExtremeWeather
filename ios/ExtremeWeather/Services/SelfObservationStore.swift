import Foundation

struct SelfObservationSample: Codable, Identifiable, Equatable, Sendable {
  var id: UUID
  var recordedAt: Date
  var locationName: String
  var latitude: Double
  var longitude: Double
  var devicePressureHPa: Double?
  var relativeAltitudeM: Double?
  var microphoneLevelDB: Double?
  var estimatedWindSpeedMS: Double?
  var externalTemperatureC: Double?
  var externalPrecipitationMM: Double?
  var externalPressureHPa: Double?
  var externalWindSpeedMS: Double?
  var externalHumidityPercent: Double?
  var externalCloudCoverPercent: Double?

  var analysisLine: String {
    var fields = [recordedAt.formatted(date: .numeric, time: .standard)]
    if let value = devicePressureHPa { fields.append(String(format: "端末気圧 %.1fhPa", value)) }
    if let value = estimatedWindSpeedMS { fields.append(String(format: "マイク推定風 %.1fm/s", value)) }
    if let value = externalTemperatureC { fields.append(String(format: "気温 %.1f℃", value)) }
    if let value = externalPrecipitationMM { fields.append(String(format: "降水 %.1fmm", value)) }
    if let value = externalPressureHPa { fields.append(String(format: "外部気圧 %.1fhPa", value)) }
    return fields.joined(separator: " / ")
  }
}

@MainActor
final class SelfObservationStore: ObservableObject {
  static let shared = SelfObservationStore()

  @Published private(set) var samples: [SelfObservationSample] = []

  private init() {
    load()
  }

  func append(_ sample: SelfObservationSample, retentionDays: Int) {
    samples.append(sample)
    trim(retentionDays: retentionDays)
    save()
  }

  func applyRetention(days: Int) {
    trim(retentionDays: days)
    save()
  }

  func clear() {
    samples = []
    save()
  }

  func makeCSVExport() throws -> URL {
    let formatter = ISO8601DateFormatter()
    var rows = [
      "recorded_at,location,latitude,longitude,device_pressure_hpa,relative_altitude_m,microphone_db,estimated_wind_ms,external_temperature_c,external_precipitation_mm,external_pressure_hpa,external_wind_ms,external_humidity_percent,external_cloud_cover_percent"
    ]
    rows += samples.map { sample in
      [
        csv(formatter.string(from: sample.recordedAt)), csv(sample.locationName),
        number(sample.latitude), number(sample.longitude), number(sample.devicePressureHPa),
        number(sample.relativeAltitudeM), number(sample.microphoneLevelDB),
        number(sample.estimatedWindSpeedMS), number(sample.externalTemperatureC),
        number(sample.externalPrecipitationMM), number(sample.externalPressureHPa),
        number(sample.externalWindSpeedMS), number(sample.externalHumidityPercent),
        number(sample.externalCloudCoverPercent)
      ].joined(separator: ",")
    }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ExtremeWeather-observations-\(Int(Date().timeIntervalSince1970)).csv")
    try rows.joined(separator: "\n").data(using: .utf8)?.write(to: url, options: .atomic)
    return url
  }

  private func trim(retentionDays: Int) {
    let cutoff = Date().addingTimeInterval(-Double(max(retentionDays, 1)) * 86_400)
    samples.removeAll { $0.recordedAt < cutoff }
  }

  private func load() {
    guard let data = try? Data(contentsOf: historyURL()) else { return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    samples = (try? decoder.decode([SelfObservationSample].self, from: data)) ?? []
  }

  private func save() {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(samples) else { return }
    try? FileManager.default.createDirectory(at: directoryURL(), withIntermediateDirectories: true)
    try? data.write(to: historyURL(), options: .atomic)
  }

  private func directoryURL() -> URL {
    let base = (try? FileManager.default.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    )) ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("SelfObservation", isDirectory: true)
  }

  private func historyURL() -> URL {
    directoryURL().appendingPathComponent("history.json")
  }

  private func number(_ value: Double?) -> String {
    value.map { String(format: "%.4f", $0) } ?? ""
  }

  private func number(_ value: Double) -> String {
    String(format: "%.6f", value)
  }

  private func csv(_ value: String) -> String {
    "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
  }
}
