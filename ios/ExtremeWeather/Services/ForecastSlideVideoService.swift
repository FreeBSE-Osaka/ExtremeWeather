import AVFoundation
import UIKit

struct ForecastSlideVideoFrame {
  let id: String
  let eyebrow: String
  let title: String
  let body: String
  let footnote: String
  let symbol: String
  let tint: UIColor
  let image: UIImage?
}

enum ForecastSlideVideoError: LocalizedError {
  case cannotCreateWriter
  case cannotCreatePixelBuffer
  case cannotAppendFrame
  case exportFailed(String)

  var errorDescription: String? {
    switch self {
    case .cannotCreateWriter:
      "解説動画の書き出しを開始できませんでした。"
    case .cannotCreatePixelBuffer:
      "解説スライドを映像フレームへ変換できませんでした。"
    case .cannotAppendFrame:
      "解説動画へのフレーム追加に失敗しました。"
    case .exportFailed(let message):
      "解説動画の書き出しに失敗しました。\(message)"
    }
  }
}

@MainActor
enum ForecastSlideVideoService {
  static let size = CGSize(width: 1_280, height: 720)

  static func durationSeconds(forBody body: String) -> Double {
    min(max(Double(body.count) / 5.5, 5.0), 22.0)
  }

  static func generate(
    frames: [ForecastSlideVideoFrame],
    briefingID: String,
    progress: @escaping @MainActor (Int, Int) -> Void
  ) async throws -> URL {
    guard !frames.isEmpty else { throw ForecastSlideVideoError.cannotCreateWriter }
    let outputURL = try outputURL(briefingID: briefingID)
    try? FileManager.default.removeItem(at: outputURL)

    let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(size.width),
        AVVideoHeightKey: Int(size.height),
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: 3_500_000,
          AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
        ]
      ]
    )
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(size.width),
        kCVPixelBufferHeightKey as String: Int(size.height),
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
      ]
    )
    guard writer.canAdd(input) else { throw ForecastSlideVideoError.cannotCreateWriter }
    writer.add(input)
    guard writer.startWriting() else {
      throw ForecastSlideVideoError.exportFailed(writer.error?.localizedDescription ?? "")
    }
    writer.startSession(atSourceTime: .zero)

    var currentTime = CMTime.zero
    var lastBuffer: CVPixelBuffer?
    for (index, frame) in frames.enumerated() {
      try Task.checkCancellation()
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(for: .milliseconds(20))
        try Task.checkCancellation()
      }
      let image = render(frame: frame, index: index + 1, count: frames.count)
      guard let buffer = pixelBuffer(for: image, pool: adaptor.pixelBufferPool) else {
        throw ForecastSlideVideoError.cannotCreatePixelBuffer
      }
      guard adaptor.append(buffer, withPresentationTime: currentTime) else {
        throw ForecastSlideVideoError.cannotAppendFrame
      }
      lastBuffer = buffer
      currentTime = CMTimeAdd(currentTime, duration(for: frame))
      progress(index + 1, frames.count)
    }

    if let lastBuffer {
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(for: .milliseconds(20))
      }
      _ = adaptor.append(lastBuffer, withPresentationTime: currentTime)
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTimeAdd(currentTime, CMTime(value: 1, timescale: 30)))
    await writer.finishWriting()
    guard writer.status == .completed else {
      try? FileManager.default.removeItem(at: outputURL)
      throw ForecastSlideVideoError.exportFailed(writer.error?.localizedDescription ?? "")
    }
    return outputURL
  }

  private static func duration(for frame: ForecastSlideVideoFrame) -> CMTime {
    CMTime(seconds: durationSeconds(forBody: frame.body), preferredTimescale: 600)
  }

  private static func outputURL(briefingID: String) throws -> URL {
    let root = try FileManager.default.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    ).appendingPathComponent("GeneratedBriefingVideos", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let safeID = briefingID.replacingOccurrences(
      of: "[^A-Za-z0-9_-]",
      with: "-",
      options: .regularExpression
    )
    return root.appendingPathComponent("briefing-\(safeID).mp4")
  }

  private static func render(
    frame: ForecastSlideVideoFrame,
    index: Int,
    count: Int
  ) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
      let context = renderer.cgContext
      let rect = CGRect(origin: .zero, size: size)
      let colors = [
        frame.tint.withAlphaComponent(0.95).cgColor,
        UIColor(red: 0.025, green: 0.09, blue: 0.17, alpha: 1).cgColor,
        UIColor.black.cgColor
      ] as CFArray
      if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.54, 1]) {
        context.drawLinearGradient(
          gradient,
          start: CGPoint(x: 0, y: 0),
          end: CGPoint(x: size.width, y: size.height),
          options: []
        )
      }
      if let image = frame.image {
        image.draw(in: aspectFillRect(imageSize: image.size, destination: rect))
        UIColor.black.withAlphaComponent(0.48).setFill()
        context.fill(rect)
      }

      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byWordWrapping
      paragraph.lineSpacing = 8
      draw(
        frame.eyebrow,
        in: CGRect(x: 74, y: 54, width: 900, height: 34),
        font: .systemFont(ofSize: 23, weight: .black),
        color: .white.withAlphaComponent(0.78),
        paragraph: paragraph
      )
      draw(
        "\(index) / \(count)",
        in: CGRect(x: 1_070, y: 54, width: 130, height: 34),
        font: .monospacedDigitSystemFont(ofSize: 21, weight: .semibold),
        color: .white.withAlphaComponent(0.78),
        paragraph: paragraph
      )
      if let symbol = UIImage(systemName: frame.symbol)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
        symbol.draw(in: CGRect(x: 74, y: 125, width: 74, height: 74))
      }
      draw(
        frame.title,
        in: CGRect(x: 74, y: 222, width: 1_110, height: 105),
        font: .systemFont(ofSize: 54, weight: .black),
        color: .white,
        paragraph: paragraph
      )
      draw(
        frame.body,
        in: CGRect(x: 76, y: 344, width: 1_090, height: 218),
        font: .systemFont(ofSize: 31, weight: .semibold),
        color: .white,
        paragraph: paragraph
      )
      draw(
        frame.footnote,
        in: CGRect(x: 76, y: 590, width: 1_090, height: 52),
        font: .systemFont(ofSize: 19, weight: .regular),
        color: .white.withAlphaComponent(0.72),
        paragraph: paragraph
      )
      draw(
        "AI生成イメージ・公式情報を確認",
        in: CGRect(x: 76, y: 659, width: 520, height: 30),
        font: .systemFont(ofSize: 17, weight: .bold),
        color: UIColor.systemOrange,
        paragraph: paragraph
      )
    }
  }

  private static func draw(
    _ text: String,
    in rect: CGRect,
    font: UIFont,
    color: UIColor,
    paragraph: NSParagraphStyle
  ) {
    (text as NSString).draw(
      with: rect,
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph],
      context: nil
    )
  }

  private static func aspectFillRect(imageSize: CGSize, destination: CGRect) -> CGRect {
    let scale = max(destination.width / imageSize.width, destination.height / imageSize.height)
    let scaled = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    return CGRect(
      x: destination.midX - scaled.width / 2,
      y: destination.midY - scaled.height / 2,
      width: scaled.width,
      height: scaled.height
    )
  }

  private static func pixelBuffer(
    for image: UIImage,
    pool: CVPixelBufferPool?
  ) -> CVPixelBuffer? {
    var buffer: CVPixelBuffer?
    if let pool {
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
    } else {
      CVPixelBufferCreate(
        nil,
        Int(size.width),
        Int(size.height),
        kCVPixelFormatType_32BGRA,
        [kCVPixelBufferCGImageCompatibilityKey: true,
         kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary,
        &buffer
      )
    }
    guard let buffer, let cgImage = image.cgImage else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let context = CGContext(
      data: CVPixelBufferGetBaseAddress(buffer),
      width: Int(size.width),
      height: Int(size.height),
      bitsPerComponent: 8,
      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue
    ) else { return nil }
    context.draw(cgImage, in: CGRect(origin: .zero, size: size))
    return buffer
  }
}
