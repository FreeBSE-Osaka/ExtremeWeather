import Foundation

struct NOMADSGFSWindDecoder {
  var downsampleStep = 4

  func decodeSnapshot(from manifest: NOMADSGFSWindSeriesManifest) throws -> WindFieldSnapshot {
    let sourceFrames = try manifest.records.sorted { $0.forecastHour < $1.forecastHour }.map { metadata in
      try decodeFrame(metadata: metadata)
    }
    let frames = WindTemporalInterpolator.hourlyFrames(from: sourceFrames)
    guard let firstFrame = frames.first else {
      throw NOMADSGFSWindDecoderError.empty
    }
    return WindFieldSnapshot(
      model: .gfs,
      sourceText: "NOMADS / NOAA GFS 0.25°",
      validTime: firstFrame.validTime,
      fetchedAt: manifest.fetchedAt,
      points: firstFrame.points,
      frames: frames
    )
  }

  func decodeFrame(metadata: NOMADSGFSWindMetadata) throws -> WindFieldFrame {
    let data = try Data(contentsOf: metadata.fileURL)
    let messages = try GRIB2Message.messages(in: data)
    guard let uMessage = messages.first(where: { $0.parameterCategory == 2 && $0.parameterNumber == 2 }),
          let vMessage = messages.first(where: { $0.parameterCategory == 2 && $0.parameterNumber == 3 }) else {
      throw NOMADSGFSWindDecoderError.missingWindComponents
    }
    guard uMessage.grid == vMessage.grid else {
      throw NOMADSGFSWindDecoderError.incompatibleGrid
    }

    let uValues = try uMessage.decodeValues(from: data)
    let vValues = try vMessage.decodeValues(from: data)
    guard uValues.count == vValues.count else {
      throw NOMADSGFSWindDecoderError.incompatibleGrid
    }

    let grid = uMessage.grid
    let step = max(downsampleStep, 1)
    var points: [WindVectorPoint] = []
    points.reserveCapacity((grid.ni / step + 1) * (grid.nj / step + 1))

    for j in stride(from: 0, to: grid.nj, by: step) {
      for i in stride(from: 0, to: grid.ni, by: step) {
        let index = j * grid.ni + i
        guard index < uValues.count else {
          continue
        }
        let u = uValues[index]
        let v = vValues[index]
        let speed = hypot(u, v)
        let flowTo = Self.normalizedDegrees(atan2(u, v) * 180 / .pi)
        let directionFrom = Self.normalizedDegrees(flowTo + 180)
        points.append(
          WindVectorPoint(
            latitude: grid.latitude(forRow: j),
            longitude: grid.longitude(forColumn: i),
            speedMS: speed,
            directionDegrees: directionFrom,
            pressureHPa: nil,
            precipitationMMH: nil
          )
        )
      }
    }

    guard !points.isEmpty else {
      throw NOMADSGFSWindDecoderError.empty
    }
    return WindFieldFrame(validTime: metadata.validTime, points: points)
  }

  private static func normalizedDegrees(_ value: Double) -> Double {
    let wrapped = value.truncatingRemainder(dividingBy: 360)
    return wrapped < 0 ? wrapped + 360 : wrapped
  }
}

enum NOMADSGFSWindDecoderError: LocalizedError {
  case empty
  case invalidGRIB2
  case unsupportedGridTemplate(Int)
  case unsupportedProductTemplate(Int)
  case unsupportedDataTemplate(Int)
  case unsupportedBitmap
  case missingWindComponents
  case incompatibleGrid

  var errorDescription: String? {
    switch self {
    case .empty:
      return "GFS GRIB2の風データが空でした。"
    case .invalidGRIB2:
      return "GFS GRIB2として読み取れませんでした。"
    case .unsupportedGridTemplate(let template):
      return "未対応のGRIB2格子テンプレートです: \(template)"
    case .unsupportedProductTemplate(let template):
      return "未対応のGRIB2プロダクトテンプレートです: \(template)"
    case .unsupportedDataTemplate(let template):
      return "未対応のGRIB2データテンプレートです: \(template)"
    case .unsupportedBitmap:
      return "ビットマップ付きGRIB2はまだ未対応です。"
    case .missingWindComponents:
      return "GFS GRIB2内に10m U/V風が揃っていません。"
    case .incompatibleGrid:
      return "GFS GRIB2のU/V風の格子が一致しません。"
    }
  }
}

struct GRIB2Message {
  var grid: GRIB2Grid
  var parameterCategory: Int
  var parameterNumber: Int
  var firstSurfaceType: Int
  var firstSurfaceValue: Int
  var valueCount: Int
  var referenceValue: Double
  var binaryScaleFactor: Int
  var decimalScaleFactor: Int
  var bitsPerValue: Int
  var dataTemplate: Int
  var dataOffset: Int
  var dataLength: Int
  var ccsdsFlags: Int
  var ccsdsBlockSize: Int
  var ccsdsReferenceSampleInterval: Int

  static func messages(in data: Data) throws -> [GRIB2Message] {
    var messages: [GRIB2Message] = []
    var searchOffset = 0
    while let start = data.range(of: Data("GRIB".utf8), options: [], in: searchOffset..<data.count)?.lowerBound {
      guard start + 16 <= data.count else {
        throw NOMADSGFSWindDecoderError.invalidGRIB2
      }
      let totalLength = Int(data.uint64(at: start + 8))
      let end = start + totalLength
      guard totalLength > 20, end <= data.count else {
        throw NOMADSGFSWindDecoderError.invalidGRIB2
      }

      var sections: [Int: (offset: Int, length: Int)] = [:]
      var offset = start + 16
      while offset < end {
        if offset + 4 <= data.count, data[offset..<offset + 4] == Data("7777".utf8) {
          break
        }
        guard offset + 5 <= data.count else {
          throw NOMADSGFSWindDecoderError.invalidGRIB2
        }
        let sectionLength = Int(data.uint32(at: offset))
        let sectionNumber = Int(data.uint8(at: offset + 4))
        guard sectionLength >= 5, offset + sectionLength <= data.count else {
          throw NOMADSGFSWindDecoderError.invalidGRIB2
        }
        sections[sectionNumber] = (offset, sectionLength)
        offset += sectionLength
      }

      guard let section3 = sections[3],
            let section4 = sections[4],
            let section5 = sections[5],
            let section6 = sections[6],
            let section7 = sections[7] else {
        throw NOMADSGFSWindDecoderError.invalidGRIB2
      }

      let grid = try GRIB2Grid(data: data, section: section3)
      let productTemplate = Int(data.uint16(at: section4.offset + 7))
      guard productTemplate == 0 else {
        searchOffset = end
        continue
      }

      let bitmapIndicator = data.uint8(at: section6.offset + 5)
      guard bitmapIndicator == 255 else {
        searchOffset = end
        continue
      }

      let dataTemplate = Int(data.uint16(at: section5.offset + 9))
      guard dataTemplate == 0 || dataTemplate == 42 else {
        searchOffset = end
        continue
      }

      let firstSurfaceScale = Int(Int8(bitPattern: data.uint8(at: section4.offset + 23)))
      let rawFirstSurfaceValue = Int(data.uint32(at: section4.offset + 24))
      let firstSurfaceValue = Int(
        Double(rawFirstSurfaceValue) / pow(10.0, Double(firstSurfaceScale))
      )

      messages.append(
        GRIB2Message(
          grid: grid,
          parameterCategory: Int(data.uint8(at: section4.offset + 9)),
          parameterNumber: Int(data.uint8(at: section4.offset + 10)),
          firstSurfaceType: Int(data.uint8(at: section4.offset + 22)),
          firstSurfaceValue: firstSurfaceValue,
          valueCount: Int(data.uint32(at: section5.offset + 5)),
          referenceValue: Double(data.float32(at: section5.offset + 11)),
          binaryScaleFactor: data.signedMagnitude16(at: section5.offset + 15),
          decimalScaleFactor: data.signedMagnitude16(at: section5.offset + 17),
          bitsPerValue: Int(data.uint8(at: section5.offset + 19)),
          dataTemplate: dataTemplate,
          dataOffset: section7.offset + 5,
          dataLength: section7.length - 5,
          ccsdsFlags: dataTemplate == 42 ? Int(data.uint8(at: section5.offset + 21)) : 0,
          ccsdsBlockSize: dataTemplate == 42 ? Int(data.uint8(at: section5.offset + 22)) : 0,
          ccsdsReferenceSampleInterval: dataTemplate == 42 ? Int(data.uint16(at: section5.offset + 23)) : 0
        )
      )

      searchOffset = end
    }

    guard !messages.isEmpty else {
      throw NOMADSGFSWindDecoderError.invalidGRIB2
    }
    return messages
  }

  func decodeValues(from data: Data) throws -> [Double] {
    guard valueCount > 0 else {
      return []
    }
    let decimalScale = pow(10.0, Double(decimalScaleFactor))
    if bitsPerValue == 0 {
      return [Double](repeating: referenceValue / decimalScale, count: valueCount)
    }
    let binaryScale = pow(2.0, Double(binaryScaleFactor))
    switch dataTemplate {
    case 0:
      var values: [Double] = []
      values.reserveCapacity(valueCount)
      var bitOffset = 0
      for _ in 0..<valueCount {
        var packed = 0
        for _ in 0..<bitsPerValue {
          let absoluteBit = bitOffset
          let byte = data.uint8(at: dataOffset + absoluteBit / 8)
          let bit = (byte >> UInt8(7 - (absoluteBit % 8))) & 1
          packed = (packed << 1) | Int(bit)
          bitOffset += 1
        }
        values.append((referenceValue + Double(packed) * binaryScale) / decimalScale)
      }
      return values
    case 42:
      return try CCSDSDecoder.decodePackedIntegers(
        from: data,
        offset: dataOffset,
        length: dataLength,
        valueCount: valueCount,
        bitsPerSample: bitsPerValue,
        blockSize: ccsdsBlockSize,
        referenceSampleInterval: ccsdsReferenceSampleInterval,
        flags: ccsdsFlags
      ).map { packed in
        (referenceValue + Double(packed) * binaryScale) / decimalScale
      }
    default:
      throw NOMADSGFSWindDecoderError.unsupportedDataTemplate(dataTemplate)
    }
  }
}

struct GRIB2Grid: Equatable {
  var ni: Int
  var nj: Int
  var latitudeFirst: Double
  var longitudeFirst: Double
  var latitudeLast: Double
  var longitudeLast: Double
  var longitudeIncrement: Double
  var latitudeIncrement: Double
  var scanMode: UInt8

  init(data: Data, section: (offset: Int, length: Int)) throws {
    let template = Int(data.uint16(at: section.offset + 12))
    guard template == 0 else {
      throw NOMADSGFSWindDecoderError.unsupportedGridTemplate(template)
    }
    ni = Int(data.uint32(at: section.offset + 30))
    nj = Int(data.uint32(at: section.offset + 34))
    latitudeFirst = Double(data.signedMagnitude32(at: section.offset + 46)) / 1_000_000
    longitudeFirst = Double(data.uint32(at: section.offset + 50)) / 1_000_000
    latitudeLast = Double(data.signedMagnitude32(at: section.offset + 55)) / 1_000_000
    longitudeLast = Double(data.uint32(at: section.offset + 59)) / 1_000_000
    longitudeIncrement = Double(data.uint32(at: section.offset + 63)) / 1_000_000
    latitudeIncrement = Double(data.uint32(at: section.offset + 67)) / 1_000_000
    scanMode = data.uint8(at: section.offset + 71)
  }

  func latitude(forRow row: Int) -> Double {
    let direction = scanMode & 0x40 == 0 ? -1.0 : 1.0
    return latitudeFirst + direction * latitudeIncrement * Double(row)
  }

  func longitude(forColumn column: Int) -> Double {
    let direction = scanMode & 0x80 == 0 ? 1.0 : -1.0
    let raw = longitudeFirst + direction * longitudeIncrement * Double(column)
    let wrapped = raw.truncatingRemainder(dividingBy: 360)
    return wrapped < 0 ? wrapped + 360 : wrapped
  }
}

private extension Data {
  func uint8(at offset: Int) -> UInt8 {
    self[offset]
  }

  func uint16(at offset: Int) -> UInt16 {
    UInt16(self[offset]) << 8 | UInt16(self[offset + 1])
  }

  func int16(at offset: Int) -> Int16 {
    Int16(bitPattern: uint16(at: offset))
  }

  func signedMagnitude16(at offset: Int) -> Int {
    let value = uint16(at: offset)
    let magnitude = Int(value & 0x7FFF)
    return value & 0x8000 == 0 ? magnitude : -magnitude
  }

  func uint32(at offset: Int) -> UInt32 {
    UInt32(self[offset]) << 24 |
      UInt32(self[offset + 1]) << 16 |
      UInt32(self[offset + 2]) << 8 |
      UInt32(self[offset + 3])
  }

  func int32(at offset: Int) -> Int32 {
    Int32(bitPattern: uint32(at: offset))
  }

  func signedMagnitude32(at offset: Int) -> Int32 {
    let value = uint32(at: offset)
    let magnitude = Int32(value & 0x7FFF_FFFF)
    return value & 0x8000_0000 == 0 ? magnitude : -magnitude
  }

  func uint64(at offset: Int) -> UInt64 {
    UInt64(uint32(at: offset)) << 32 | UInt64(uint32(at: offset + 4))
  }

  func float32(at offset: Int) -> Float {
    Float(bitPattern: uint32(at: offset))
  }
}
