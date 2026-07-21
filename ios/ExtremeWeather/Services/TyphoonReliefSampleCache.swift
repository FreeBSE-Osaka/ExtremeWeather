import Foundation

struct TyphoonReliefCachedSample: Codable, Sendable {
  var cachedAt: Date
  var sample: CloudTopReliefSatelliteSample
}

enum TyphoonReliefSampleCache {
  static func load(key: String) -> TyphoonReliefCachedSample? {
    guard let data = try? Data(contentsOf: fileURL(key: key)) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(TyphoonReliefCachedSample.self, from: data)
  }

  static func store(_ sample: CloudTopReliefSatelliteSample, key: String) throws {
    let record = TyphoonReliefCachedSample(cachedAt: Date(), sample: sample)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(record)
    let directory = try cacheDirectory()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(to: fileURL(key: key), options: .atomic)
  }

  static func remove(key: String) {
    try? FileManager.default.removeItem(at: fileURL(key: key))
  }

  private static func cacheDirectory() throws -> URL {
    try FileManager.default
      .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("TyphoonReliefSamples", isDirectory: true)
  }

  private static func fileURL(key: String) -> URL {
    let directory = (try? cacheDirectory()) ?? FileManager.default.temporaryDirectory
    return directory.appendingPathComponent("relief-\(stableHash(key)).json")
  }

  private static func stableHash(_ value: String) -> String {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in value.utf8 {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    return String(hash, radix: 16)
  }
}
