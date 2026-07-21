import CoreGraphics
import Foundation
import simd
import UIKit

struct TyphoonReliefHeightMap {
  var width: Int
  var height: Int
  var values: [Float]

  subscript(_ x: Int, _ y: Int) -> Float {
    let xx = min(max(x, 0), width - 1)
    let yy = min(max(y, 0), height - 1)
    return values[yy * width + xx]
  }
}

struct TyphoonReliefNormalMap {
  var width: Int
  var height: Int
  var normals: [SIMD3<Float>]
}

struct TyphoonRelief2DParameters {
  var lightDirection = SIMD3<Float>(-0.55, -0.74, 0.58)
  var ambientStrength: Float = 0.42
  var diffuseStrength: Float = 0.54
  var rimStrength: Float = 0.16
  var specularStrength: Float = 0.10
  var heightGamma: Float = 0.86
  var normalStrength: Float = 6.2
  var oceanColor = SIMD3<Float>(0.01, 0.34, 0.72)
  var cloudBaseColor = SIMD3<Float>(0.78, 0.81, 0.82)
  var cloudTopColor = SIMD3<Float>(0.98, 0.985, 0.97)
  var eyeCenterU: Float = 0.48071
  var eyeCenterV: Float = 0.48905
}

enum TyphoonHeightMapGenerator {
  static func makeHeightMap(from image: UIImage, side: Int = 512, gamma: Float = 0.86) -> TyphoonReliefHeightMap? {
    guard let cgImage = image.cgImage else { return nil }
    let size = max(64, side)
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    guard let context = CGContext(
      data: &pixels,
      width: size,
      height: size,
      bitsPerComponent: 8,
      bytesPerRow: size * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      return nil
    }
    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

    var values = [Float](repeating: 0, count: size * size)
    for index in 0..<(size * size) {
      let pixel = index * 4
      let red = Float(pixels[pixel]) / 255.0
      let green = Float(pixels[pixel + 1]) / 255.0
      let blue = Float(pixels[pixel + 2]) / 255.0
      let luma = max(0, min(red * 0.2126 + green * 0.7152 + blue * 0.0722, 1))
      values[index] = pow(luma, gamma)
    }
    return TyphoonReliefHeightMap(width: size, height: size, values: values)
  }

  static func applyTyphoonEyeRelief(
    to heightMap: TyphoonReliefHeightMap,
    centerU: Float = 0.48071,
    centerV: Float = 0.48905
  ) -> TyphoonReliefHeightMap {
    var output = heightMap
    for y in 0..<heightMap.height {
      for x in 0..<heightMap.width {
        let u = Float(x) / Float(max(heightMap.width - 1, 1))
        let v = Float(y) / Float(max(heightMap.height - 1, 1))
        let rr = hypot((u - centerU) / 0.48, (v - centerV) / 0.48)
        let sourceHeight = heightMap[x, y]
        let eyePit = gaussian(rr, width: 0.030) * 0.96
        let sourceRingDamp = gaussian(rr - 0.034, width: 0.017) * 0.30
        let eyewallLift = gaussian(rr - 0.070, width: 0.025) * 0.105
        let angle = atan2(Double(v - centerV), Double(u - centerU))
        let innerVortexTexture = max(0, sin(angle + log(Double(rr + 0.055)) * 7.5)) * 0.012
        output.values[y * heightMap.width + x] = max(
          0,
          min(sourceHeight - eyePit - sourceRingDamp + eyewallLift + Float(innerVortexTexture), 1)
        )
      }
    }
    return output
  }

  private static func gaussian(_ value: Float, width: Float) -> Float {
    exp(-pow(value / max(width, 0.000001), 2))
  }
}

enum TyphoonReferenceHeightMapFactory {
  static let eyeCenterU: Float = 0.48071
  static let eyeCenterV: Float = 0.48905

  static func make(side: Int) -> TyphoonReliefHeightMap? {
    guard let baseImage = UIImage(named: "Typhoon3DReferenceHeight"),
          let base = TyphoonHeightMapGenerator.makeHeightMap(from: baseImage, side: side, gamma: 0.82) else {
      return nil
    }
    let cloud = component(named: "Typhoon3DReferenceCloud", side: side, gamma: 0.95)
    let spiral = component(named: "Typhoon3DReferenceSpiralBands", side: side, gamma: 1.0)
    let eyewall = component(named: "Typhoon3DReferenceEyewall", side: side, gamma: 0.95)
    let shield = component(named: "Typhoon3DReferenceShield", side: side, gamma: 1.0)

    var combined = base
    for index in combined.values.indices {
      let x = index % combined.width
      let y = index / combined.width
      let u = Float(x) / Float(max(combined.width - 1, 1))
      let v = Float(y) / Float(max(combined.height - 1, 1))
      let baseValue = base.values[index]
      let cloudValue = cloud?.values[index] ?? baseValue
      let spiralValue = spiral?.values[index] ?? 0
      let eyewallValue = eyewall?.values[index] ?? 0
      let shieldValue = shield?.values[index] ?? 0
      let stormRadius = hypot((u - eyeCenterU) / 0.48, (v - eyeCenterV) / 0.48)
      let innerFade = min(max((stormRadius - 0.16) / 0.26, 0), 1)
      let outerFade = 1 - min(max((stormRadius - 1.08) / 0.24, 0), 1)
      let outerBandGate = innerFade * outerFade
      let ridgeLift = max(0, spiralValue - 0.12) * 0.072
      let cloudLift = max(0, cloudValue - baseValue * 0.46) * 0.094
      let outerBandLift = max(0, spiralValue * 0.64 + cloudValue * 0.36 - 0.17) * outerBandGate * 0.052
      let shieldLift = max(0, shieldValue - 0.20) * outerBandGate * 0.036
      let eyewallLift = max(0, eyewallValue - 0.22) * 0.105
      combined.values[index] = min(max(
        baseValue * 0.70 + cloudLift + ridgeLift + outerBandLift + shieldLift + eyewallLift,
        0
      ), 1)
    }
    return TyphoonHeightMapGenerator.applyTyphoonEyeRelief(
      to: smoothed(combined),
      centerU: eyeCenterU,
      centerV: eyeCenterV
    )
  }

  static func make(
    from satelliteSample: CloudTopReliefSatelliteSample,
    side: Int
  ) -> TyphoonReliefHeightMap? {
    guard satelliteSample.dimension > 1,
          satelliteSample.heights.count == satelliteSample.dimension * satelliteSample.dimension else {
      return nil
    }
    let size = max(64, side)
    var values = [Float](repeating: 0, count: size * size)
    for y in 0..<size {
      let v = Double(y) / Double(max(size - 1, 1)) * 2 - 1
      for x in 0..<size {
        let u = Double(x) / Double(max(size - 1, 1)) * 2 - 1
        values[y * size + x] = Float(min(max(satelliteSample.heightAt(u, v), 0), 1))
      }
    }
    let sampled = TyphoonReliefHeightMap(width: size, height: size, values: values)
    if !satelliteSample.sourceHeights.isEmpty {
      return sampled
    }
    var broadCloud = sampled
    for _ in 0..<18 {
      broadCloud = smoothed(broadCloud)
    }
    for index in values.indices {
      let raw = sampled.values[index]
      let broad = broadCloud.values[index]
      let spikeLimited = min(raw, broad * 1.28 + 0.14)
      let cloudBody = max(spikeLimited * 0.78, broad * 1.10)
      let ridgeDetail = max(raw - broad, 0) * 0.10
      values[index] = min(max(pow(cloudBody, 0.78) + ridgeDetail, 0), 1)
    }
    return TyphoonReliefHeightMap(width: size, height: size, values: values)
  }

  private static func component(named name: String, side: Int, gamma: Float) -> TyphoonReliefHeightMap? {
    UIImage(named: name).flatMap {
      TyphoonHeightMapGenerator.makeHeightMap(from: $0, side: side, gamma: gamma)
    }
  }

  private static func smoothed(_ heightMap: TyphoonReliefHeightMap) -> TyphoonReliefHeightMap {
    var output = heightMap
    for y in 0..<heightMap.height {
      for x in 0..<heightMap.width {
        let center = heightMap[x, y] * 4
        let axial = heightMap[x - 1, y] + heightMap[x + 1, y] + heightMap[x, y - 1] + heightMap[x, y + 1]
        let diagonal = heightMap[x - 1, y - 1] + heightMap[x + 1, y - 1]
          + heightMap[x - 1, y + 1] + heightMap[x + 1, y + 1]
        output.values[y * heightMap.width + x] = (center + axial * 2 + diagonal) / 16
      }
    }
    return output
  }
}

enum TyphoonNormalMapGenerator {
  static func makeNormalMap(from heightMap: TyphoonReliefHeightMap, strength: Float = 6.2) -> TyphoonReliefNormalMap {
    var normals = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 1), count: heightMap.width * heightMap.height)
    for y in 0..<heightMap.height {
      for x in 0..<heightMap.width {
        let dx = (heightMap[x + 1, y] - heightMap[x - 1, y]) * strength
        let dy = (heightMap[x, y + 1] - heightMap[x, y - 1]) * strength
        normals[y * heightMap.width + x] = simd_normalize(SIMD3<Float>(-dx, -dy, 1.0))
      }
    }
    return TyphoonReliefNormalMap(width: heightMap.width, height: heightMap.height, normals: normals)
  }
}

enum TyphoonRelief2DRenderer {
  static func render(
    heightMap: TyphoonReliefHeightMap,
    normalMap: TyphoonReliefNormalMap,
    parameters: TyphoonRelief2DParameters = TyphoonRelief2DParameters()
  ) -> UIImage? {
    guard heightMap.width == normalMap.width,
          heightMap.height == normalMap.height,
          heightMap.values.count == normalMap.normals.count else {
      return nil
    }

    let width = heightMap.width
    let height = heightMap.height
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    let light = simd_normalize(parameters.lightDirection)
    let view = SIMD3<Float>(0, 0, 1)

    for y in 0..<height {
      for x in 0..<width {
        let index = y * width + x
        let h = max(0, min(heightMap.values[index], 1))
        let normal = normalMap.normals[index]
        let u = Float(x) / Float(max(width - 1, 1))
        let v = Float(y) / Float(max(height - 1, 1))
        let eyeRadius = hypot((u - parameters.eyeCenterU) / 0.48, (v - parameters.eyeCenterV) / 0.48)
        let eyeInterior = 1 - smoothstep(0.020, 0.064, eyeRadius)
        let eyeWallInnerShade = (1 - smoothstep(0.050, 0.115, eyeRadius)) * smoothstep(0.020, 0.060, eyeRadius)
        let cloudMask = max(smoothstep(0.030, 0.18, h), min(eyeInterior + eyeWallInnerShade * 0.55, 1))
        let diffuse = max(simd_dot(normal, light), 0)
        let rim = pow(max(1.0 - max(simd_dot(normal, view), 0), 0), 1.8)
        let halfVector = simd_normalize(light + view)
        let specular = pow(max(simd_dot(normal, halfVector), 0), 20)
        let shade = min(
          parameters.ambientStrength
            + diffuse * parameters.diffuseStrength
            + rim * parameters.rimStrength
            + specular * parameters.specularStrength,
          1.25
        )
        let cloudColor = mix(parameters.cloudBaseColor, parameters.cloudTopColor, h)
        let eyeColor = mix(SIMD3<Float>(0.010, 0.012, 0.015), SIMD3<Float>(0.48, 0.50, 0.50), smoothstep(0.0, 0.064, eyeRadius))
        let shadedCloud = mix(cloudColor * shade, cloudColor * (shade * 0.78), eyeWallInnerShade * 0.55)
        let color = mix(mix(parameters.oceanColor, shadedCloud, cloudMask), eyeColor, eyeInterior)
        pixels[index * 4] = UInt8(max(0, min(color.x, 1)) * 255)
        pixels[index * 4 + 1] = UInt8(max(0, min(color.y, 1)) * 255)
        pixels[index * 4 + 2] = UInt8(max(0, min(color.z, 1)) * 255)
        pixels[index * 4 + 3] = 255
      }
    }

    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
          ) else {
      return nil
    }
    return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
  }

  private static func smoothstep(_ edge0: Float, _ edge1: Float, _ value: Float) -> Float {
    guard abs(edge1 - edge0) > 0.000001 else {
      return value < edge0 ? 0 : 1
    }
    let t = max(0, min((value - edge0) / (edge1 - edge0), 1))
    return t * t * (3 - 2 * t)
  }

  private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
    a * (1 - t) + b * t
  }
}

enum TyphoonReliefDebugOutput {
  static func write(image: UIImage, name: String) {
    let environment = ProcessInfo.processInfo.environment
    guard environment["EXTREMEWEATHER_MAC_STYLE_WRITE_HEIGHTMAP"] == "1"
            || environment["EXTREMEWEATHER_WRITE_HEIGHTMAP_DEBUG"] == "1" else {
      return
    }
    let directoryPath = environment["EXTREMEWEATHER_MAC_STYLE_HEIGHTMAP_DIR"] ?? NSTemporaryDirectory()
    let directory = URL(fileURLWithPath: NSString(string: directoryPath).expandingTildeInPath, isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(name).png")
    try? image.pngData()?.write(to: url, options: .atomic)
  }

  static func normalMapImage(_ normalMap: TyphoonReliefNormalMap) -> UIImage? {
    var pixels = [UInt8](repeating: 255, count: normalMap.width * normalMap.height * 4)
    for index in normalMap.normals.indices {
      let normal = normalMap.normals[index]
      pixels[index * 4] = UInt8(max(0, min(normal.x * 0.5 + 0.5, 1)) * 255)
      pixels[index * 4 + 1] = UInt8(max(0, min(normal.y * 0.5 + 0.5, 1)) * 255)
      pixels[index * 4 + 2] = UInt8(max(0, min(normal.z * 0.5 + 0.5, 1)) * 255)
      pixels[index * 4 + 3] = 255
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let cgImage = CGImage(
            width: normalMap.width,
            height: normalMap.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: normalMap.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
          ) else {
      return nil
    }
    return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
  }
}
