import CoreGraphics
import Foundation
import ImageIO

struct RegionalHimawariObservation: Equatable, Sendable {
  var validTime: Date
  var width: Int
  var height: Int
  var latitudeFirst: Double
  var longitudeFirst: Double
  var latitudeIncrement: Double
  var longitudeIncrement: Double
  var cloudTopSignal: [Float]
  var sourceText: String
  var sourceURL: URL
  var imageByteCount: Int

  func latitude(forRow row: Int) -> Double {
    latitudeFirst - latitudeIncrement * Double(row)
  }

  func longitude(forColumn column: Int) -> Double {
    longitudeFirst + longitudeIncrement * Double(column)
  }
}

private struct RegionalHimawariCacheManifest: Codable {
  var validTime: Date
  var sourceURL: URL
  var imageFileName: String
  var imageByteCount: Int
}

enum RegionalHimawariObservationStore {
  private static let gridWidth = 281
  private static let gridHeight = 221
  private static let latitudeIncrement = 0.25
  private static let longitudeIncrement = 0.25

  static func fetchLatest() async throws -> RegionalHimawariObservation {
    let image = try await HimawariImageSource.live.fetchLatestImage(.infrared)
    let validTime = try parseDate(image.validtime)
    let cached = cachedManifest()
    let imageData: Data

    if cached?.sourceURL == image.imageURL,
       let fileName = cached?.imageFileName,
       let data = try? Data(contentsOf: try cacheDirectory().appendingPathComponent(fileName)) {
      imageData = data
    } else {
      var request = URLRequest(url: image.imageURL)
      request.timeoutInterval = 25
      request.cachePolicy = .reloadRevalidatingCacheData
      request.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
      let (data, response) = try await URLSession.shared.data(for: request)
      if let response = response as? HTTPURLResponse,
         !(200...299).contains(response.statusCode) {
        throw RegionalHimawariObservationError.badStatus(response.statusCode)
      }
      guard !data.isEmpty else {
        throw RegionalHimawariObservationError.emptyImage
      }
      let fileName = "latest_himawari_ir.png"
      try FileManager.default.createDirectory(at: try cacheDirectory(), withIntermediateDirectories: true)
      try data.write(to: try cacheDirectory().appendingPathComponent(fileName), options: [.atomic])
      try saveManifest(
        RegionalHimawariCacheManifest(
          validTime: validTime,
          sourceURL: image.imageURL,
          imageFileName: fileName,
          imageByteCount: data.count
        )
      )
      imageData = data
    }

    return try decodeObservation(
      imageData: imageData,
      validTime: validTime,
      sourceURL: image.imageURL
    )
  }

  static func cachedObservation() -> RegionalHimawariObservation? {
    guard let manifest = cachedManifest(),
          let imageData = try? Data(
            contentsOf: try cacheDirectory().appendingPathComponent(manifest.imageFileName)
          ) else {
      return nil
    }
    return try? decodeObservation(
      imageData: imageData,
      validTime: manifest.validTime,
      sourceURL: manifest.sourceURL
    )
  }

  private static func decodeObservation(
    imageData: Data,
    validTime: Date,
    sourceURL: URL
  ) throws -> RegionalHimawariObservation {
    guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw RegionalHimawariObservationError.unsupportedImage
    }
    let pixels = try rgbaPixels(from: image)
    var rawSignal = [Float](repeating: 0, count: gridWidth * gridHeight)

    for row in 0..<gridHeight {
      let latitude = Regional3DMapDomain.northLatitude - Double(row) * latitudeIncrement
      for column in 0..<gridWidth {
        let longitude = Regional3DMapDomain.westLongitude + Double(column) * longitudeIncrement
        guard let point = HimawariFullDiskProjection.point(
          latitude: latitude,
          longitude: longitude,
          imageWidth: image.width,
          imageHeight: image.height
        ) else {
          continue
        }
        rawSignal[row * gridWidth + column] = medianLuminance(
          pixels: pixels,
          width: image.width,
          height: image.height,
          x: point.x,
          y: point.y
        )
      }
    }

    let normalized = normalizeInfraredSignal(rawSignal)
    return RegionalHimawariObservation(
      validTime: validTime,
      width: gridWidth,
      height: gridHeight,
      latitudeFirst: Regional3DMapDomain.northLatitude,
      longitudeFirst: Regional3DMapDomain.westLongitude,
      latitudeIncrement: latitudeIncrement,
      longitudeIncrement: longitudeIncrement,
      cloudTopSignal: normalized,
      sourceText: "気象庁ひまわり純赤外",
      sourceURL: sourceURL,
      imageByteCount: imageData.count
    )
  }

  private static func rgbaPixels(from image: CGImage) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: &pixels,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
          ) else {
      throw RegionalHimawariObservationError.pixelReadFailed
    }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return pixels
  }

  // The official full-disk PNG contains thin map lines. A small median footprint
  // removes most of those overlays while preserving broader cloud structures.
  private static func medianLuminance(
    pixels: [UInt8],
    width: Int,
    height: Int,
    x: Double,
    y: Double
  ) -> Float {
    let offsets = [-2, 0, 2]
    var samples: [Float] = []
    samples.reserveCapacity(9)
    for dy in offsets {
      for dx in offsets {
        let sampleX = min(max(Int(x.rounded()) + dx, 0), width - 1)
        let sampleY = min(max(Int(y.rounded()) + dy, 0), height - 1)
        let index = (sampleY * width + sampleX) * 4
        let red = Float(pixels[index]) / 255
        let green = Float(pixels[index + 1]) / 255
        let blue = Float(pixels[index + 2]) / 255
        samples.append(0.2126 * red + 0.7152 * green + 0.0722 * blue)
      }
    }
    samples.sort()
    return samples[samples.count / 2]
  }

  private static func normalizeInfraredSignal(_ values: [Float]) -> [Float] {
    let valid = values.filter { $0 > 0 }.sorted()
    guard !valid.isEmpty else { return values }
    let low = valid[Int(Double(valid.count - 1) * 0.08)]
    let high = valid[Int(Double(valid.count - 1) * 0.97)]
    let span = max(high - low, 0.08)
    var normalized = values.map { value -> Float in
      guard value > 0 else { return 0 }
      let linear = min(max((value - low) / span, 0), 1)
      return pow(smoothstep(0.035, 0.94, linear), 1.12)
    }
    normalized = smooth(normalized, width: gridWidth, height: gridHeight)
    return normalized.map { $0 < 0.025 ? 0 : min(max($0, 0), 1) }
  }

  private static func smooth(_ values: [Float], width: Int, height: Int) -> [Float] {
    var output = values
    for row in 0..<height {
      for column in 0..<width {
        var weighted: Float = 0
        var weight: Float = 0
        for y in max(row - 1, 0)...min(row + 1, height - 1) {
          for x in max(column - 1, 0)...min(column + 1, width - 1) {
            let sampleWeight: Float = x == column && y == row ? 4 : 1
            weighted += values[y * width + x] * sampleWeight
            weight += sampleWeight
          }
        }
        output[row * width + column] = weighted / max(weight, 1)
      }
    }
    return output
  }

  private static func smoothstep(_ edge0: Float, _ edge1: Float, _ value: Float) -> Float {
    let t = min(max((value - edge0) / max(edge1 - edge0, 0.0001), 0), 1)
    return t * t * (3 - 2 * t)
  }

  private static func cacheDirectory() throws -> URL {
    try FileManager.default
      .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("ExtremeWeatherRegionalHimawari", isDirectory: true)
  }

  private static func manifestURL() throws -> URL {
    try cacheDirectory().appendingPathComponent("himawari_ir_manifest.json")
  }

  private static func saveManifest(_ manifest: RegionalHimawariCacheManifest) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(manifest).write(to: try manifestURL(), options: [.atomic])
  }

  private static func cachedManifest() -> RegionalHimawariCacheManifest? {
    guard let data = try? Data(contentsOf: try manifestURL()) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(RegionalHimawariCacheManifest.self, from: data)
  }

  private static func parseDate(_ value: String) throws -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMddHHmmss"
    guard let date = formatter.date(from: value) else {
      throw RegionalHimawariObservationError.invalidTime
    }
    return date
  }
}

private enum HimawariFullDiskProjection {
  static func point(
    latitude: Double,
    longitude: Double,
    imageWidth: Int,
    imageHeight: Int
  ) -> (x: Double, y: Double)? {
    let degreesToRadians = Double.pi / 180
    let equatorialRadius = 6_378.137
    let polarRadius = 6_356.7523
    let satelliteRadius = 42_164.0
    let subSatelliteLongitude = 140.7 * degreesToRadians
    let latitudeRadians = latitude * degreesToRadians
    let longitudeRadians = longitude * degreesToRadians - subSatelliteLongitude
    let radiusRatioSquared = pow(polarRadius / equatorialRadius, 2)
    let geocentricLatitude = atan(radiusRatioSquared * tan(latitudeRadians))
    let earthRadius = polarRadius / sqrt(
      1 - (1 - radiusRatioSquared) * pow(cos(geocentricLatitude), 2)
    )
    let sx = satelliteRadius - earthRadius * cos(geocentricLatitude) * cos(longitudeRadians)
    let sy = -earthRadius * cos(geocentricLatitude) * sin(longitudeRadians)
    let sz = earthRadius * sin(geocentricLatitude)
    guard sx > 0 else { return nil }

    let xAngle = atan(sy / sx)
    let yAngle = atan(sz / sqrt(sx * sx + sy * sy))
    let maxAngle = asin(equatorialRadius / satelliteRadius)
    let diskSide = Double(min(imageWidth, imageHeight))
    let diskRadius = diskSide * 0.5
    let x = Double(imageWidth) * 0.5 - xAngle / maxAngle * diskRadius
    let y = diskSide * 0.5 - yAngle / maxAngle * diskRadius
    guard x.isFinite, y.isFinite, x >= 0, y >= 0,
          x < Double(imageWidth), y < Double(imageHeight) else {
      return nil
    }
    return (x, y)
  }
}

private enum RegionalHimawariObservationError: LocalizedError {
  case badStatus(Int)
  case emptyImage
  case unsupportedImage
  case pixelReadFailed
  case invalidTime

  var errorDescription: String? {
    switch self {
    case .badStatus(let status):
      "ひまわり赤外画像の取得に失敗しました。HTTP \(status)"
    case .emptyImage:
      "ひまわり赤外画像が空です。"
    case .unsupportedImage:
      "ひまわり赤外画像を読み込めませんでした。"
    case .pixelReadFailed:
      "ひまわり赤外画像の画素を読み取れませんでした。"
    case .invalidTime:
      "ひまわり赤外画像の観測時刻を解釈できませんでした。"
    }
  }
}
