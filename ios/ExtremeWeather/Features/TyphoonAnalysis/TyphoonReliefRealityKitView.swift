import RealityKit
import SwiftUI
import UIKit

struct TyphoonReliefRealityKitView: UIViewRepresentable {
  private struct SceneResources {
    var cloudMesh: MeshResource
    var cloudMaterial: PhysicallyBasedMaterial
    var eyeCenterU: Float
    var eyeCenterV: Float
    var showsEye: Bool
  }

  @MainActor private static var cachedResources: SceneResources?
  @MainActor private static var liveResourceCache: [String: SceneResources] = [:]
  @MainActor private static var liveResourceOrder: [String] = []
  var satelliteSample: CloudTopReliefSatelliteSample?

  final class Coordinator {
    var renderToken = ""
  }

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeUIView(context: Context) -> ARView {
    let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    view.environment.background = .color(UIColor(white: 0.19, alpha: 1))
    view.renderOptions.insert(.disableCameraGrain)
    view.renderOptions.insert(.disableMotionBlur)
    configureScene(in: view, satelliteSample: satelliteSample)
    context.coordinator.renderToken = renderToken
    return view
  }

  func updateUIView(_ uiView: ARView, context: Context) {
    guard context.coordinator.renderToken != renderToken else { return }
    for anchor in uiView.scene.anchors {
      uiView.scene.removeAnchor(anchor)
    }
    configureScene(in: uiView, satelliteSample: satelliteSample)
    context.coordinator.renderToken = renderToken
  }

  private var renderToken: String {
    guard let satelliteSample else { return "reference" }
    let count = satelliteSample.heights.count
    let first = count > 0 ? satelliteSample.heights[0] : 0
    let middle = count > 0 ? satelliteSample.heights[count / 2] : 0
    let last = count > 0 ? satelliteSample.heights[count - 1] : 0
    return [
      satelliteSample.sourceDescription,
      String(satelliteSample.dimension),
      String(format: "%.5f", satelliteSample.eyeCenterU),
      String(format: "%.5f", satelliteSample.eyeCenterV),
      satelliteSample.hasEye ? "eye" : "no-eye",
      String(count),
      String(format: "%.5f", first),
      String(format: "%.5f", middle),
      String(format: "%.5f", last),
      String(DevicePerformanceProfile.current.typhoonReliefSide)
    ].joined(separator: "|")
  }

  private func configureScene(in view: ARView, satelliteSample: CloudTopReliefSatelliteSample?) {
    let resources: SceneResources
    if let cached = Self.liveResourceCache[renderToken] {
      resources = cached
    } else if let satelliteSample {
      guard let heightMap = TyphoonReferenceHeightMapFactory.make(
        from: satelliteSample,
        side: DevicePerformanceProfile.current.typhoonReliefSide
      ), let cloudMesh = makeCloudMesh(
        heightMap: heightMap,
        heightScale: 0.12,
        normalStrength: 3.8
      ) else {
        return
      }
      let eyeCenterU = Float((satelliteSample.eyeCenterU + 1) * 0.5)
      let eyeCenterV = Float((satelliteSample.eyeCenterV + 1) * 0.5)
      let generated = SceneResources(
        cloudMesh: cloudMesh,
        cloudMaterial: makeCloudMaterial(
          heightMap: heightMap,
          toneMap: heightMap,
          eyeCenterU: eyeCenterU,
          eyeCenterV: eyeCenterV,
          showsEye: satelliteSample.hasEye
        ),
        eyeCenterU: eyeCenterU,
        eyeCenterV: eyeCenterV,
        showsEye: satelliteSample.hasEye
      )
      Self.storeLiveResources(generated, token: renderToken)
      resources = generated
    } else {
      if let cachedResources = Self.cachedResources {
        resources = cachedResources
      } else {
      guard let heightMap = TyphoonReferenceHeightMapFactory.make(side: 256),
            let cloudMesh = makeCloudMesh(heightMap: heightMap) else {
        return
      }
      let toneMap = UIImage(named: "Typhoon3DReferenceShaded").flatMap {
        TyphoonHeightMapGenerator.makeHeightMap(from: $0, side: heightMap.width, gamma: 1.0)
      } ?? heightMap
      let generated = SceneResources(
        cloudMesh: cloudMesh,
        cloudMaterial: makeCloudMaterial(
          heightMap: heightMap,
          toneMap: toneMap,
          eyeCenterU: TyphoonReferenceHeightMapFactory.eyeCenterU,
          eyeCenterV: TyphoonReferenceHeightMapFactory.eyeCenterV,
          showsEye: true
        ),
        eyeCenterU: TyphoonReferenceHeightMapFactory.eyeCenterU,
        eyeCenterV: TyphoonReferenceHeightMapFactory.eyeCenterV,
        showsEye: true
      )
      Self.cachedResources = generated
      resources = generated
      }
    }

    let root = AnchorEntity(world: .zero)
    let cloud = ModelEntity(mesh: resources.cloudMesh, materials: [resources.cloudMaterial])
    root.addChild(cloud)

    if resources.showsEye, let eyeMesh = makeEyeDiscMesh() {
      let eyeFloor = ModelEntity(
        mesh: eyeMesh,
        materials: [UnlitMaterial(color: UIColor(white: 0.018, alpha: 1))]
      )
      eyeFloor.position = SIMD3<Float>(
        (resources.eyeCenterU - 0.5) * 2.0,
        0.004,
        (resources.eyeCenterV - 0.5) * 2.0
      )
      root.addChild(eyeFloor)
    }

    let oceanMesh = MeshResource.generatePlane(width: 2.34, depth: 2.34)
    let oceanMaterial = SimpleMaterial(
      color: UIColor(red: 0.015, green: 0.30, blue: 0.67, alpha: 1),
      roughness: 0.90,
      isMetallic: false
    )
    let ocean = ModelEntity(mesh: oceanMesh, materials: [oceanMaterial])
    ocean.position.y = -0.012
    root.addChild(ocean)

    let keyLight = DirectionalLight()
    keyLight.light = DirectionalLightComponent(color: .white, intensity: 980, isRealWorldProxy: false)
    keyLight.look(
      at: SIMD3<Float>(0, 0.05, 0),
      from: SIMD3<Float>(-2.2, 3.0, 1.7),
      relativeTo: nil
    )
    root.addChild(keyLight)

    let fillLight = DirectionalLight()
    fillLight.light = DirectionalLightComponent(
      color: UIColor(red: 0.70, green: 0.80, blue: 1.0, alpha: 1),
      intensity: 110,
      isRealWorldProxy: false
    )
    fillLight.look(
      at: SIMD3<Float>(0, 0.03, 0),
      from: SIMD3<Float>(2.5, 1.8, -2.2),
      relativeTo: nil
    )
    root.addChild(fillLight)

    let camera = PerspectiveCamera()
    camera.camera = PerspectiveCameraComponent(near: 0.01, far: 20, fieldOfViewInDegrees: 37)
    camera.look(
      at: SIMD3<Float>(0, 0.055, 0),
      from: SIMD3<Float>(2.15, 1.72, 2.62),
      relativeTo: nil
    )
    root.addChild(camera)
    view.scene.addAnchor(root)
  }

  @MainActor
  private static func storeLiveResources(_ resources: SceneResources, token: String) {
    liveResourceCache[token] = resources
    liveResourceOrder.removeAll { $0 == token }
    liveResourceOrder.append(token)
    while liveResourceOrder.count > 2 {
      let removed = liveResourceOrder.removeFirst()
      liveResourceCache.removeValue(forKey: removed)
    }
  }

  private func makeCloudMesh(
    heightMap: TyphoonReliefHeightMap,
    heightScale: Float = 0.17,
    normalStrength: Float = 4.7
  ) -> MeshResource? {
    let normalMap = TyphoonNormalMapGenerator.makeNormalMap(from: heightMap, strength: normalStrength)
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var textureCoordinates: [SIMD2<Float>] = []
    positions.reserveCapacity(heightMap.width * heightMap.height)
    normals.reserveCapacity(heightMap.width * heightMap.height)
    textureCoordinates.reserveCapacity(heightMap.width * heightMap.height)

    for y in 0..<heightMap.height {
      let v = Float(y) / Float(max(heightMap.height - 1, 1))
      for x in 0..<heightMap.width {
        let u = Float(x) / Float(max(heightMap.width - 1, 1))
        let height = min(max(heightMap[x, y], 0), 1)
        let normal = normalMap.normals[y * normalMap.width + x]
        positions.append(SIMD3<Float>((u - 0.5) * 2.0, height * heightScale, (v - 0.5) * 2.0))
        normals.append(simd_normalize(SIMD3<Float>(normal.x, normal.z, normal.y)))
        textureCoordinates.append(SIMD2<Float>(u, 1 - v))
      }
    }

    var indices: [UInt32] = []
    indices.reserveCapacity((heightMap.width - 1) * (heightMap.height - 1) * 6)
    for y in 0..<(heightMap.height - 1) {
      for x in 0..<(heightMap.width - 1) {
        let a = y * heightMap.width + x
        let b = a + 1
        let c = (y + 1) * heightMap.width + x
        let d = c + 1
        indices.append(contentsOf: [UInt32(a), UInt32(c), UInt32(b), UInt32(b), UInt32(c), UInt32(d)])
      }
    }

    var descriptor = MeshDescriptor(name: "TyphoonCloudRelief")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeEyeDiscMesh() -> MeshResource? {
    let segments = 32
    let radius: Float = 0.018
    var positions = [SIMD3<Float>(0, 0, 0)]
    var normals = [SIMD3<Float>(0, 1, 0)]
    var indices: [UInt32] = []
    for segment in 0...segments {
      let angle = Float(segment) / Float(segments) * .pi * 2
      positions.append(SIMD3<Float>(cos(angle) * radius, 0, sin(angle) * radius))
      normals.append(SIMD3<Float>(0, 1, 0))
    }
    for segment in 0..<segments {
      indices.append(contentsOf: [0, UInt32(segment + 2), UInt32(segment + 1)])
    }
    var descriptor = MeshDescriptor(name: "TyphoonEyeFloor")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeCloudMaterial(
    heightMap: TyphoonReliefHeightMap,
    toneMap: TyphoonReliefHeightMap,
    eyeCenterU: Float,
    eyeCenterV: Float,
    showsEye: Bool
  ) -> PhysicallyBasedMaterial {
    var material = PhysicallyBasedMaterial()
    material.baseColor = .init(tint: UIColor(white: 0.72, alpha: 1))
    material.roughness = 0.96
    material.metallic = 0.0
    if let image = makeCloudTexture(
      heightMap: heightMap,
      toneMap: toneMap,
      eyeCenterU: eyeCenterU,
      eyeCenterV: eyeCenterV,
      showsEye: showsEye
    ),
       let texture = try? TextureResource.generate(
         from: image,
         withName: "TyphoonCloudShading",
         options: TextureResource.CreateOptions(semantic: .color)
       ) {
      material.baseColor = .init(
        tint: UIColor(white: 0.86, alpha: 1),
        texture: MaterialParameters.Texture(texture)
      )
      material.blending = .transparent(opacity: 1.0)
    }
    return material
  }

  private func makeCloudTexture(
    heightMap: TyphoonReliefHeightMap,
    toneMap: TyphoonReliefHeightMap,
    eyeCenterU: Float,
    eyeCenterV: Float,
    showsEye: Bool
  ) -> CGImage? {
    guard toneMap.width == heightMap.width, toneMap.height == heightMap.height else { return nil }
    var pixels = [UInt8](repeating: 0, count: heightMap.width * heightMap.height * 4)
    for y in 0..<heightMap.height {
      let v = Float(y) / Float(max(heightMap.height - 1, 1))
      for x in 0..<heightMap.width {
        let index = y * heightMap.width + x
        let u = Float(x) / Float(max(heightMap.width - 1, 1))
        let height = min(max(heightMap.values[index], 0), 1)
        let sourceTone = min(max(toneMap.values[index], 0), 1)
        let radius = hypot(
          (u - eyeCenterU) / 0.48,
          (v - eyeCenterV) / 0.48
        )
        let eyeInterior = showsEye ? 1 - smoothstep(0.006, 0.025, radius) : 0
        let eyewallRing = showsEye
          ? smoothstep(0.025, 0.045, radius) * (1 - smoothstep(0.075, 0.105, radius))
          : 0
        let cloudAlpha = max(smoothstep(0.006, 0.060, height), eyeInterior)
        let localMean = (
          heightMap[x - 4, y] + heightMap[x + 4, y]
            + heightMap[x, y - 4] + heightMap[x, y + 4]
            + heightMap[x - 3, y - 3] + heightMap[x + 3, y - 3]
            + heightMap[x - 3, y + 3] + heightMap[x + 3, y + 3]
        ) / 8
        let localRelief = min(max((height - localMean) * 1.8, -0.14), 0.14)
        var tone = min(max(
          0.12 + sourceTone * 0.55 + height * 0.13 + eyewallRing * 0.12 + localRelief * 0.72,
          0.12
        ), 0.79)
        tone = tone * (1 - eyeInterior) + 0.018 * eyeInterior
        let premultipliedTone = tone * cloudAlpha
        let pixel = index * 4
        pixels[pixel] = UInt8(premultipliedTone * 255)
        pixels[pixel + 1] = UInt8(min(premultipliedTone * 1.015, 1) * 255)
        pixels[pixel + 2] = UInt8(min(premultipliedTone * 1.02, 1) * 255)
        pixels[pixel + 3] = UInt8(cloudAlpha * 255)
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(
      width: heightMap.width,
      height: heightMap.height,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: heightMap.width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
      provider: provider,
      decode: nil,
      shouldInterpolate: true,
      intent: .defaultIntent
    )
  }

  private func smoothstep(_ edge0: Float, _ edge1: Float, _ value: Float) -> Float {
    let t = min(max((value - edge0) / max(edge1 - edge0, 0.000001), 0), 1)
    return t * t * (3 - 2 * t)
  }
}
