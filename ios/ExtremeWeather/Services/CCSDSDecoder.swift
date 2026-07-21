import Foundation

enum CCSDSDecoder {
  static func decodePackedIntegers(
    from data: Data,
    offset: Int,
    length: Int,
    valueCount: Int,
    bitsPerSample: Int,
    blockSize: Int,
    referenceSampleInterval: Int,
    flags: Int
  ) throws -> [UInt32] {
    guard valueCount >= 0,
          bitsPerSample > 0,
          bitsPerSample <= 32,
          offset >= 0,
          length >= 0,
          offset + length <= data.count else {
      throw CCSDSDecoderError.invalidParameters
    }
    let bytesPerSample: Int
    switch bitsPerSample {
    case ...8:
      bytesPerSample = 1
    case ...16:
      bytesPerSample = 2
    case ...24 where flags & 2 != 0:
      bytesPerSample = 3
    default:
      bytesPerSample = 4
    }

    var output = [UInt8](repeating: 0, count: valueCount * bytesPerSample)
    let outputByteCount = output.count
    let result = data.withUnsafeBytes { rawInput -> Int32 in
      guard let inputBase = rawInput.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
        return -1
      }
      return output.withUnsafeMutableBytes { rawOutput -> Int32 in
        guard let outputBase = rawOutput.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
          return -1
        }
        return extremeweather_aec_decode(
          inputBase.advanced(by: offset),
          length,
          outputBase,
          outputByteCount,
          UInt32(bitsPerSample),
          UInt32(blockSize),
          UInt32(referenceSampleInterval),
          UInt32(flags)
        )
      }
    }
    guard result == 0 else {
      throw CCSDSDecoderError.decodeFailed(Int(result))
    }

    let mostSignificantByteFirst = flags & 4 != 0
    var values: [UInt32] = []
    values.reserveCapacity(valueCount)
    for sampleIndex in 0..<valueCount {
      let start = sampleIndex * bytesPerSample
      var value: UInt32 = 0
      if mostSignificantByteFirst {
        for byteIndex in 0..<bytesPerSample {
          value = (value << 8) | UInt32(output[start + byteIndex])
        }
      } else {
        for byteIndex in (0..<bytesPerSample).reversed() {
          value = (value << 8) | UInt32(output[start + byteIndex])
        }
      }
      values.append(value)
    }
    return values
  }
}

enum CCSDSDecoderError: LocalizedError {
  case invalidParameters
  case decodeFailed(Int)

  var errorDescription: String? {
    switch self {
    case .invalidParameters:
      "CCSDS圧縮データの設定が不正です。"
    case .decodeFailed(let code):
      "CCSDS圧縮データを展開できませんでした。libaec error \(code)"
    }
  }
}
