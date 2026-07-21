import Metal
import MetalKit
import SwiftUI
import UIKit

struct TyphoonReliefMetalView: UIViewRepresentable {
  var satelliteSample: CloudTopReliefSatelliteSample?

  func makeCoordinator() -> Renderer {
    Renderer(satelliteSample: satelliteSample)
  }

  func makeUIView(context: Context) -> MTKView {
    let view = MTKView()
    view.device = MTLCreateSystemDefaultDevice()
    view.colorPixelFormat = .bgra8Unorm
    view.depthStencilPixelFormat = .depth32Float
    view.clearColor = MTLClearColor(red: 0.19, green: 0.19, blue: 0.19, alpha: 1)
    view.isPaused = true
    view.enableSetNeedsDisplay = true
    view.delegate = context.coordinator
    context.coordinator.configure(view: view)
    view.setNeedsDisplay()
    return view
  }

  func updateUIView(_ uiView: MTKView, context: Context) {
    context.coordinator.update(satelliteSample: satelliteSample, view: uiView)
    uiView.setNeedsDisplay()
  }

  final class Renderer: NSObject, MTKViewDelegate {
    private struct Vertex {
      var position: SIMD3<Float>
      var normal: SIMD3<Float>
    }

    private struct Uniforms {
      var mvp: simd_float4x4
      var model: simd_float4x4
      var eyeAndMode: SIMD4<Float>
      var lightDirection: SIMD3<Float>
      var ambientStrength: Float
      var diffuseStrength: Float
      var rimStrength: Float
      var zScale: Float
    }

    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var vertexBuffer: MTLBuffer?
    private var indexBuffer: MTLBuffer?
    private var shadedTexture: MTLTexture?
    private var spiralTexture: MTLTexture?
    private var cloudTexture: MTLTexture?
    private var indexCount = 0
    private var satelliteSample: CloudTopReliefSatelliteSample?
    private var renderToken: String
    private var eyeCenter = SIMD2<Float>(
      TyphoonReferenceHeightMapFactory.eyeCenterU,
      TyphoonReferenceHeightMapFactory.eyeCenterV
    )
    private var usesLiveSample = false
    private var hasEye = true

    init(satelliteSample: CloudTopReliefSatelliteSample?) {
      self.satelliteSample = satelliteSample
      renderToken = Self.token(for: satelliteSample)
    }

    func configure(view: MTKView) {
      guard let device = view.device else { return }
      self.device = device
      commandQueue = device.makeCommandQueue()
      makePipeline(device: device, view: view)
      makeMesh(device: device)
    }

    func update(satelliteSample: CloudTopReliefSatelliteSample?, view: MTKView) {
      let nextToken = Self.token(for: satelliteSample)
      guard nextToken != renderToken, let device else { return }
      self.satelliteSample = satelliteSample
      renderToken = nextToken
      makeMesh(device: device)
      view.setNeedsDisplay()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
      guard let device,
            let commandQueue,
            let pipeline,
            let depthState,
            let vertexBuffer,
            let indexBuffer,
            let drawable = view.currentDrawable,
            let descriptor = view.currentRenderPassDescriptor else {
        return
      }

      var uniforms = Uniforms(
        mvp: makeProjection(aspect: Float(max(view.drawableSize.width / max(view.drawableSize.height, 1), 0.1))) * makeViewModel(),
        model: matrix_identity_float4x4,
        eyeAndMode: SIMD4<Float>(eyeCenter.x, eyeCenter.y, usesLiveSample ? 1 : 0, hasEye ? 1 : 0),
        lightDirection: simd_normalize(SIMD3<Float>(-0.48, 0.80, 0.36)),
        ambientStrength: 0.26,
        diffuseStrength: 0.82,
        rimStrength: 0.12,
        zScale: 1
      )

      guard let commandBuffer = commandQueue.makeCommandBuffer(),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
        return
      }
      encoder.setRenderPipelineState(pipeline)
      encoder.setDepthStencilState(depthState)
      encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
      encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
      encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
      encoder.setFragmentTexture(shadedTexture, index: 0)
      encoder.setFragmentTexture(spiralTexture, index: 1)
      encoder.setFragmentTexture(cloudTexture, index: 2)
      encoder.drawIndexedPrimitives(
        type: .triangle,
        indexCount: indexCount,
        indexType: .uint32,
        indexBuffer: indexBuffer,
        indexBufferOffset: 0
      )
      encoder.endEncoding()
      commandBuffer.present(drawable)
      commandBuffer.commit()
      _ = device
    }

    private func makePipeline(device: MTLDevice, view: MTKView) {
      let source = """
      #include <metal_stdlib>
      using namespace metal;

      struct VertexIn {
        float3 position;
        float3 normal;
      };

      struct Uniforms {
        float4x4 mvp;
        float4x4 model;
        float4 eyeAndMode;
        float3 lightDirection;
        float ambientStrength;
        float diffuseStrength;
        float rimStrength;
        float zScale;
      };

      struct VertexOut {
        float4 position [[position]];
        float3 normal;
        float height;
        float2 uv;
      };

      vertex VertexOut relief_vertex(const device VertexIn *vertices [[buffer(0)]],
                                     constant Uniforms &uniforms [[buffer(1)]],
                                     uint id [[vertex_id]]) {
        VertexIn in = vertices[id];
        VertexOut out;
        out.position = uniforms.mvp * float4(in.position, 1.0);
        out.normal = normalize(in.normal);
        out.height = clamp(in.position.y / 0.30, 0.0, 1.0);
        out.uv = float2(in.position.x * 0.5 + 0.5, in.position.z * 0.5 + 0.5);
        return out;
      }

      fragment float4 relief_fragment(VertexOut in [[stage_in]],
                                      constant Uniforms &uniforms [[buffer(1)]],
                                      texture2d<float> shadedTexture [[texture(0)]],
                                      texture2d<float> spiralTexture [[texture(1)]],
                                      texture2d<float> cloudTexture [[texture(2)]]) {
        constexpr sampler reliefSampler(address::clamp_to_edge, filter::linear);
        float3 source = shadedTexture.sample(reliefSampler, in.uv).rgb;
        float sourceLuma = dot(source, float3(0.2126, 0.7152, 0.0722));
        float sourceContrast = clamp((sourceLuma - 0.52) * 1.95, -0.30, 0.22);
        float2 sourceTexel = 1.0 / float2(float(shadedTexture.get_width()), float(shadedTexture.get_height()));
        float sourceLumaL = dot(shadedTexture.sample(reliefSampler, in.uv - float2(sourceTexel.x * 1.8, 0.0)).rgb, float3(0.2126, 0.7152, 0.0722));
        float sourceLumaR = dot(shadedTexture.sample(reliefSampler, in.uv + float2(sourceTexel.x * 1.8, 0.0)).rgb, float3(0.2126, 0.7152, 0.0722));
        float sourceLumaU = dot(shadedTexture.sample(reliefSampler, in.uv - float2(0.0, sourceTexel.y * 1.8)).rgb, float3(0.2126, 0.7152, 0.0722));
        float sourceLumaD = dot(shadedTexture.sample(reliefSampler, in.uv + float2(0.0, sourceTexel.y * 1.8)).rgb, float3(0.2126, 0.7152, 0.0722));
        float sourceLocalMean = (sourceLumaL + sourceLumaR + sourceLumaU + sourceLumaD) * 0.25;
        float sourceRidge = max(0.0, sourceLuma - sourceLocalMean);
        float sourceGroove = max(0.0, sourceLocalMean - sourceLuma);
        float liveSample = uniforms.eyeAndMode.z;
        float syntheticGate = 1.0 - liveSample;
        float spiralSignal = spiralTexture.sample(reliefSampler, in.uv).r;
        float cloudSignal = cloudTexture.sample(reliefSampler, in.uv).r;
        spiralSignal = mix(spiralSignal, clamp((sourceLuma - sourceLocalMean) * 4.8, 0.0, 1.0), liveSample);
        cloudSignal = mix(cloudSignal, sourceLuma, liveSample);
        float2 stormDelta = float2(
          (in.uv.x - uniforms.eyeAndMode.x) / 0.48,
          (in.uv.y - uniforms.eyeAndMode.y) / 0.48
        );
        float stormRadius = length(stormDelta);
        float stormTheta = atan2(stormDelta.y, stormDelta.x);
        float outerGate = smoothstep(0.18, 0.48, stormRadius) * (1.0 - smoothstep(1.10, 1.36, stormRadius));
        float innerGate = smoothstep(0.08, 0.24, stormRadius) * (1.0 - smoothstep(0.58, 0.82, stormRadius));
        float broadBody = smoothstep(0.055, 0.28, max(cloudSignal, in.height));
        float frontSide = smoothstep(0.50, 0.94, in.uv.y)
          * smoothstep(0.18, 0.76, stormRadius)
          * (1.0 - smoothstep(0.62, 1.28, stormRadius));
        float ridgeA = pow(max(0.0, cos(stormTheta * 5.5 - log(stormRadius + 0.08) * 5.5 + 0.96)), 5.2)
          * exp(-pow((stormRadius - 0.26) / 0.23, 2.0));
        float ridgeB = pow(max(0.0, cos(stormTheta * 5.0 - log(stormRadius + 0.08) * 5.0 + 2.48)), 5.0)
          * exp(-pow((stormRadius - 0.48) / 0.32, 2.0));
        float ridgeC = pow(max(0.0, cos(stormTheta * 4.2 - log(stormRadius + 0.08) * 4.2 - 0.72)), 4.8)
          * exp(-pow((stormRadius - 0.84) / 0.42, 2.0));
        float spiralFiber = (ridgeA + ridgeB + ridgeC) * outerGate * broadBody * syntheticGate;
        float darkA = pow(max(0.0, cos(stormTheta * 5.6 - log(stormRadius + 0.08) * 5.6 + 1.72)), 5.0)
          * exp(-pow((stormRadius - 0.36) / 0.27, 2.0));
        float darkB = pow(max(0.0, cos(stormTheta * 4.6 - log(stormRadius + 0.08) * 4.6 - 1.12)), 4.8)
          * exp(-pow((stormRadius - 0.76) / 0.40, 2.0));
        float spiralDark = (darkA + darkB) * outerGate * broadBody * syntheticGate;
        float layerWave = pow(max(0.0, sin(stormTheta * 9.0 + stormRadius * 28.0)), 2.0) * frontSide * broadBody * syntheticGate;
        float layerGroove = pow(max(0.0, sin(stormTheta * 8.0 + stormRadius * 24.0 + 1.25)), 2.4) * frontSide * broadBody * syntheticGate;
        float sourceFilament = smoothstep(0.04, 0.22, abs(sourceLuma - cloudSignal))
          * smoothstep(0.18, 0.62, stormRadius)
          * (1.0 - smoothstep(1.02, 1.32, stormRadius))
          * broadBody;
        float normalTextureGate = smoothstep(0.04, 0.24, in.height) * (0.42 + broadBody * 0.58);
        float3 n = normalize(in.normal + float3(
          -(sourceLumaR - sourceLumaL) * 3.4 * normalTextureGate - spiralDark * 0.10,
          0.0,
          -(sourceLumaD - sourceLumaU) * 3.4 * normalTextureGate + spiralFiber * 0.08
        ));
        float3 light = normalize(uniforms.lightDirection);
        float diffuse = max(dot(n, light), 0.0);
        float rim = pow(max(1.0 - max(dot(n, float3(0.0, 0.0, 1.0)), 0.0), 0.0), 1.7);
        float shade = min(uniforms.ambientStrength + diffuse * uniforms.diffuseStrength + rim * uniforms.rimStrength, 1.14);

        if (liveSample > 0.5) {
          float liveMask = smoothstep(0.006, 0.060, in.height);
          float liveTone = pow(smoothstep(0.025, 0.94, sourceLuma), 1.12);
          float liveReliefShade = clamp(0.56 + diffuse * 0.40 + rim * 0.06, 0.48, 1.00);
          float3 liveLow = float3(0.32, 0.34, 0.35);
          float3 liveHigh = float3(0.78, 0.79, 0.77);
          float3 liveCloud = mix(liveLow, liveHigh, liveTone) * liveReliefShade;
          liveCloud += sourceRidge * 0.15 - sourceGroove * 0.08;
          float3 liveOcean = float3(0.012, 0.27, 0.61);
          return float4(mix(liveOcean, clamp(liveCloud, 0.0, 0.96), liveMask), 1.0);
        }

        float spiralSheet = pow(max(0.0, sin(stormTheta * 5.2 + stormRadius * 15.0 + sourceLuma * 1.6)), 2.0) * outerGate * syntheticGate;
        float innerCurl = pow(max(0.0, sin(stormTheta * 7.2 + stormRadius * 22.0 + 0.7)), 2.0) * innerGate * syntheticGate;
        float fiberLayer = pow(max(0.0, sin(stormTheta * 10.5 + stormRadius * 36.0 + sourceLuma * 2.4)), 2.0)
          * smoothstep(0.22, 0.48, stormRadius)
          * (1.0 - smoothstep(1.05, 1.34, stormRadius)) * syntheticGate;
        float broadBand = smoothstep(0.14, 0.52, spiralSignal);
        float bandCore = smoothstep(0.36, 0.74, spiralSignal);
        float bandRidge = (broadBand * 0.48 + bandCore * 0.38 + spiralSheet * 0.07 + spiralFiber * 0.16 + innerCurl * 0.05) * smoothstep(0.055, 0.30, in.height);
        float cloudMass = smoothstep(0.070, 0.34, cloudSignal);
        float shallowGroove = smoothstep(0.16, 0.52, cloudSignal) * (1.0 - smoothstep(0.50, 0.82, sourceLuma));
        shallowGroove += ((1.0 - spiralSheet) * outerGate * 0.032 + (1.0 - innerCurl) * innerGate * 0.020) * syntheticGate;
        float outerFade = smoothstep(0.10, 0.24, in.height);
        float outerBandDim = broadBand * (1.0 - smoothstep(0.28, 0.60, in.height));
        float cloudMask = smoothstep(0.016, 0.11, in.height);
        float3 ocean = float3(0.01, 0.34, 0.72);
        float3 cloudLow = float3(0.60, 0.62, 0.61);
        float3 cloudHigh = float3(0.88, 0.89, 0.86);
        float3 cloud = mix(cloudLow, cloudHigh, in.height) * shade;
        float textureBlend = smoothstep(0.035, 0.30, in.height) * (0.58 + cloudMass * 0.20);
        float sourceTone = pow(smoothstep(0.20, 0.86, sourceLuma), 1.28);
        float3 sourceGray = mix(float3(0.31, 0.33, 0.34), float3(0.88, 0.89, 0.86), sourceTone);
        cloud = mix(cloud, sourceGray * (0.58 + shade * 0.42), textureBlend);
        cloud += sourceContrast * 0.14
          + sourceRidge * 0.24
          + bandRidge * 0.074
          + fiberLayer * 0.018
          + spiralFiber * 0.034
          + layerWave * 0.032
          - sourceGroove * 0.28
          - shallowGroove * 0.080
          - spiralDark * 0.070
          - layerGroove * 0.082
          - sourceFilament * 0.048
          - outerBandDim * 0.032;
        cloud *= 0.90 + outerFade * 0.10;
        float hasEye = uniforms.eyeAndMode.w;
        float eyeRadius = stormRadius;
        float eyeInterior = (1.0 - smoothstep(0.014, 0.048, eyeRadius)) * hasEye;
        float eyeWallInnerShade = (1.0 - smoothstep(0.038, 0.098, eyeRadius)) * smoothstep(0.014, 0.046, eyeRadius) * hasEye;
        float eyewallHighlight = (1.0 - smoothstep(0.086, 0.152, eyeRadius)) * smoothstep(0.044, 0.104, eyeRadius) * hasEye;
        float innerEyewallCurl = innerCurl * (1.0 - smoothstep(0.11, 0.24, eyeRadius));
        cloudMask = max(cloudMask, min(cloudMass * 0.82 + broadBand * 0.26, 1.0));
        cloudMask = max(cloudMask, min(eyeInterior + eyeWallInnerShade * 0.55, 1.0));
        cloud = mix(cloud, cloud * 0.70, eyeWallInnerShade * 0.66);
        cloud += eyewallHighlight * 0.066 + innerEyewallCurl * 0.034;
        float3 eyeColor = mix(float3(0.006, 0.007, 0.010), float3(0.50, 0.52, 0.52), smoothstep(0.0, 0.050, eyeRadius));
        float3 color = mix(mix(ocean, clamp(cloud, 0.0, 0.92), cloudMask), eyeColor, eyeInterior);
        return float4(color, 1.0);
      }
      """
      guard let library = try? device.makeLibrary(source: source, options: nil),
            let vertexFunction = library.makeFunction(name: "relief_vertex"),
            let fragmentFunction = library.makeFunction(name: "relief_fragment") else {
        return
      }
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = vertexFunction
      descriptor.fragmentFunction = fragmentFunction
      descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
      descriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
      pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)

      let depthDescriptor = MTLDepthStencilDescriptor()
      depthDescriptor.depthCompareFunction = .less
      depthDescriptor.isDepthWriteEnabled = true
      depthState = device.makeDepthStencilState(descriptor: depthDescriptor)
    }

    private func makeMesh(device: MTLDevice) {
      let meshSide = 384
      let heightMap: TyphoonReliefHeightMap?
      if let satelliteSample {
        heightMap = TyphoonReferenceHeightMapFactory.make(from: satelliteSample, side: meshSide)
        eyeCenter = SIMD2<Float>(
          Float((satelliteSample.eyeCenterU + 1) * 0.5),
          Float((satelliteSample.eyeCenterV + 1) * 0.5)
        )
        usesLiveSample = true
        hasEye = satelliteSample.hasEye
      } else {
        heightMap = TyphoonReferenceHeightMapFactory.make(side: meshSide)
        eyeCenter = SIMD2<Float>(
          TyphoonReferenceHeightMapFactory.eyeCenterU,
          TyphoonReferenceHeightMapFactory.eyeCenterV
        )
        usesLiveSample = false
        hasEye = true
      }
      guard let heightMap else {
        return
      }
      if usesLiveSample, let liveCG = makeHeightTexture(heightMap: heightMap) {
        let loader = MTKTextureLoader(device: device)
        shadedTexture = try? loader.newTexture(cgImage: liveCG, options: [.SRGB: false])
        spiralTexture = try? loader.newTexture(cgImage: liveCG, options: [.SRGB: false])
        cloudTexture = try? loader.newTexture(cgImage: liveCG, options: [.SRGB: false])
      } else if let shadedCG = UIImage(named: "Typhoon3DReferenceShaded")?.cgImage {
        shadedTexture = try? MTKTextureLoader(device: device).newTexture(
          cgImage: shadedCG,
          options: [.SRGB: false]
        )
      }
      if !usesLiveSample {
        if let spiralCG = UIImage(named: "Typhoon3DReferenceSpiralBands")?.cgImage {
          spiralTexture = try? MTKTextureLoader(device: device).newTexture(
            cgImage: spiralCG,
            options: [.SRGB: false]
          )
        }
        if let cloudCG = UIImage(named: "Typhoon3DReferenceCloud")?.cgImage {
          cloudTexture = try? MTKTextureLoader(device: device).newTexture(
            cgImage: cloudCG,
            options: [.SRGB: false]
          )
        }
      }
      let normalMap = TyphoonNormalMapGenerator.makeNormalMap(from: heightMap, strength: 6.0)
      var vertices: [Vertex] = []
      vertices.reserveCapacity(heightMap.width * heightMap.height)
      for y in 0..<heightMap.height {
        for x in 0..<heightMap.width {
          let u = Float(x) / Float(heightMap.width - 1)
          let v = Float(y) / Float(heightMap.height - 1)
          let h = min(max(heightMap[x, y], 0), 1)
          vertices.append(
            Vertex(
              position: SIMD3<Float>(
                (u - 0.5) * 2.0,
                h * (usesLiveSample ? 0.14 : 0.275),
                (v - 0.5) * 2.0
              ),
              normal: {
                let normal = normalMap.normals[y * normalMap.width + x]
                return simd_normalize(SIMD3<Float>(normal.x, normal.z, normal.y))
              }()
            )
          )
        }
      }
      var indices: [UInt32] = []
      for y in 0..<(heightMap.height - 1) {
        for x in 0..<(heightMap.width - 1) {
          let a = UInt32(y * heightMap.width + x)
          let b = UInt32(y * heightMap.width + x + 1)
          let c = UInt32((y + 1) * heightMap.width + x + 1)
          let d = UInt32((y + 1) * heightMap.width + x)
          indices.append(contentsOf: [a, b, c, a, c, d])
        }
      }
      vertexBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<Vertex>.stride)
      indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride)
      indexCount = indices.count
    }

    private static func token(for satelliteSample: CloudTopReliefSatelliteSample?) -> String {
      guard let satelliteSample else { return "reference" }
      return [
        satelliteSample.sourceDescription,
        String(satelliteSample.dimension),
        String(format: "%.5f", satelliteSample.eyeCenterU),
        String(format: "%.5f", satelliteSample.eyeCenterV),
        satelliteSample.hasEye ? "eye" : "no-eye",
        String(satelliteSample.heights.count)
      ].joined(separator: "|")
    }

    private func makeHeightTexture(heightMap: TyphoonReliefHeightMap) -> CGImage? {
      var pixels = [UInt8](repeating: 0, count: heightMap.width * heightMap.height * 4)
      for index in heightMap.values.indices {
        let value = UInt8(min(max(pow(heightMap.values[index], 0.68), 0), 1) * 255)
        pixels[index * 4] = value
        pixels[index * 4 + 1] = value
        pixels[index * 4 + 2] = value
        pixels[index * 4 + 3] = 255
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

    private func makeViewModel() -> simd_float4x4 {
      let scale = matrixScale(0.96, 1.0, 0.96)
      let rotationX = matrixRotation(radians: -.pi * 0.205, axis: SIMD3<Float>(1, 0, 0))
      let rotationY = matrixRotation(radians: .pi * 0.14, axis: SIMD3<Float>(0, 1, 0))
      let translation = matrixTranslation(0, -0.06, -3.48)
      return translation * rotationX * rotationY * scale
    }

    private func makeProjection(aspect: Float) -> simd_float4x4 {
      let fov: Float = .pi / 4.35
      let near: Float = 0.1
      let far: Float = 20
      let yScale = 1 / tan(fov * 0.5)
      let xScale = yScale / aspect
      let zRange = far / (near - far)
      return simd_float4x4(
        SIMD4<Float>(xScale, 0, 0, 0),
        SIMD4<Float>(0, yScale, 0, 0),
        SIMD4<Float>(0, 0, zRange, -1),
        SIMD4<Float>(0, 0, zRange * near, 0)
      )
    }

    private func matrixTranslation(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
      simd_float4x4(
        SIMD4<Float>(1, 0, 0, 0),
        SIMD4<Float>(0, 1, 0, 0),
        SIMD4<Float>(0, 0, 1, 0),
        SIMD4<Float>(x, y, z, 1)
      )
    }

    private func matrixScale(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
      simd_float4x4(
        SIMD4<Float>(x, 0, 0, 0),
        SIMD4<Float>(0, y, 0, 0),
        SIMD4<Float>(0, 0, z, 0),
        SIMD4<Float>(0, 0, 0, 1)
      )
    }

    private func matrixRotation(radians: Float, axis: SIMD3<Float>) -> simd_float4x4 {
      let a = simd_normalize(axis)
      let c = cos(radians)
      let s = sin(radians)
      let mc = 1 - c
      return simd_float4x4(
        SIMD4<Float>(c + a.x * a.x * mc, a.x * a.y * mc + a.z * s, a.x * a.z * mc - a.y * s, 0),
        SIMD4<Float>(a.y * a.x * mc - a.z * s, c + a.y * a.y * mc, a.y * a.z * mc + a.x * s, 0),
        SIMD4<Float>(a.z * a.x * mc + a.y * s, a.z * a.y * mc - a.x * s, c + a.z * a.z * mc, 0),
        SIMD4<Float>(0, 0, 0, 1)
      )
    }
  }
}
