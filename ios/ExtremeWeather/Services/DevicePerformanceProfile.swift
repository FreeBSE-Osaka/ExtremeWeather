import Darwin
import Foundation

enum DevicePerformanceTier: String, Sendable {
  case constrained
  case balanced
  case high
}

enum WindRenderQuality: String, CaseIterable, Identifiable, Sendable {
  case automatic
  case powerSaving
  case standard
  case high

  var id: String { rawValue }

  var title: String {
    switch self {
    case .automatic: "自動"
    case .powerSaving: "省電力"
    case .standard: "標準"
    case .high: "高品質"
    }
  }

  var systemImage: String {
    switch self {
    case .automatic: "wand.and.stars"
    case .powerSaving: "leaf"
    case .standard: "circle.grid.2x2"
    case .high: "sparkles"
    }
  }
}

struct WindRenderProfile: Sendable {
  var framesPerSecond: Double
  var particleScale: Double
  var lineScale: Double
  var reducesAccents: Bool
}

struct DevicePerformanceProfile: Sendable {
  static let current = DevicePerformanceProfile()

  let tier: DevicePerformanceTier
  let modelIdentifier: String

  var windFramesPerSecond: Double {
    switch tier {
    case .constrained: 18
    case .balanced: 24
    case .high: 30
    }
  }

  var windParticleScale: Double {
    switch tier {
    case .constrained: 0.46
    case .balanced: 0.78
    case .high: 1.0
    }
  }

  var typhoonReliefSide: Int {
    switch tier {
    case .constrained: 160
    case .balanced: 192
    case .high: 224
    }
  }

  var prefersLightRegional3D: Bool { tier == .constrained }

  func windRenderProfile(
    quality: WindRenderQuality,
    lowPowerMode: Bool,
    thermalState: ProcessInfo.ThermalState
  ) -> WindRenderProfile {
    let isThermallyLimited = thermalState == .serious || thermalState == .critical
    let resolvedQuality: WindRenderQuality
    if lowPowerMode || isThermallyLimited {
      resolvedQuality = .powerSaving
    } else if quality == .automatic {
      resolvedQuality = switch tier {
      // 風粒子と背景色はMetalへ移行済みなので、通常時はA15世代でも
      // 省電力品質へ固定せず標準密度を使う。低電力・高温時だけ上で抑える。
      case .constrained: .standard
      case .balanced: .standard
      case .high: .high
      }
    } else {
      resolvedQuality = quality
    }

    return switch resolvedQuality {
    case .automatic:
      WindRenderProfile(framesPerSecond: windFramesPerSecond, particleScale: windParticleScale, lineScale: 1.0, reducesAccents: false)
    case .powerSaving:
      WindRenderProfile(framesPerSecond: 16, particleScale: 0.62, lineScale: 0.98, reducesAccents: true)
    case .standard:
      WindRenderProfile(framesPerSecond: tier == .constrained ? 24 : 30, particleScale: tier == .constrained ? 1.05 : 1.18, lineScale: 1.02, reducesAccents: false)
    case .high:
      WindRenderProfile(framesPerSecond: tier == .constrained ? 28 : 36, particleScale: tier == .constrained ? 1.28 : 1.42, lineScale: 1.08, reducesAccents: false)
    }
  }

  private init() {
    let identifier = Self.hardwareIdentifier()
    modelIdentifier = identifier
#if targetEnvironment(simulator)
    tier = .balanced
#else
    let constrainedModels = [
      "iPhone12,", // iPhone 11 generation
      "iPhone13,", // iPhone 12 generation
      "iPhone14,2", "iPhone14,3", "iPhone14,4", "iPhone14,5", "iPhone14,6", "iPhone14,7", "iPhone14,8"
    ]
    if constrainedModels.contains(where: { identifier.hasPrefix($0) })
      || ProcessInfo.processInfo.physicalMemory < 7_000_000_000 {
      tier = .constrained
    } else if ProcessInfo.processInfo.physicalMemory < 9_000_000_000 {
      tier = .balanced
    } else {
      tier = .high
    }
#endif
  }

  private static func hardwareIdentifier() -> String {
    var size = 0
    sysctlbyname("hw.machine", nil, &size, nil, 0)
    guard size > 0 else { return "unknown" }
    var value = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.machine", &value, &size, nil, 0)
    return String(cString: value)
  }
}
