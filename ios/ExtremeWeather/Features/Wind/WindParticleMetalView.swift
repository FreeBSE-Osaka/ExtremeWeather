import MetalKit
import SwiftUI

struct WindMetalField {
  var columns: Int
  var rows: Int
  var vectors: [SIMD4<Float>]
  var signature: Int

  init(columns: Int, rows: Int, vectors: [SIMD4<Float>]) {
    self.columns = columns
    self.rows = rows
    self.vectors = vectors
    var hasher = Hasher()
    hasher.combine(columns)
    hasher.combine(rows)
    hasher.combine(vectors.count)
    let stride = max(vectors.count / 96, 1)
    for index in Swift.stride(from: 0, to: vectors.count, by: stride) {
      let value = vectors[index]
      hasher.combine(value.x.bitPattern)
      hasher.combine(value.y.bitPattern)
      hasher.combine(value.z.bitPattern)
    }
    signature = hasher.finalize()
  }
}

/// Windy 型の「粒子状態を GPU に保持する」風描画。
/// SwiftUI Canvas のように全流線を CPU で毎フレーム積分し直さない。
struct WindParticleMetalView: UIViewRepresentable {
  static var isSupported: Bool { MTLCreateSystemDefaultDevice() != nil }

  var field: WindMetalField
  var renderProfile: WindRenderProfile
  var reducesMotion: Bool
  var showsWindBackground: Bool = false

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeUIView(context: Context) -> MTKView {
    let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    view.isOpaque = false
    view.backgroundColor = .clear
    view.clearColor = MTLClearColorMake(0, 0, 0, 0)
    view.colorPixelFormat = .bgra8Unorm
    view.framebufferOnly = true
    view.enableSetNeedsDisplay = false
    view.isPaused = false
    view.autoResizeDrawable = true
    view.isUserInteractionEnabled = false
    if let renderer = WindParticleMetalRenderer(view: view) {
      context.coordinator.renderer = renderer
      view.delegate = renderer
      renderer.update(
        field: field,
        profile: renderProfile,
        reducesMotion: reducesMotion,
        showsWindBackground: showsWindBackground,
        in: view
      )
    } else {
      view.isPaused = true
    }
    return view
  }

  func updateUIView(_ view: MTKView, context: Context) {
    context.coordinator.renderer?.update(
      field: field,
      profile: renderProfile,
      reducesMotion: reducesMotion,
      showsWindBackground: showsWindBackground,
      in: view
    )
  }

  final class Coordinator {
    fileprivate var renderer: WindParticleMetalRenderer?
  }
}

private struct WindMetalParticle {
  var position: SIMD2<Float>
  var previous: SIMD2<Float>
  var age: Float
  var lifetime: Float
  var strength: Float
  var seed: UInt32
}

private struct WindMetalUniforms {
  var gridSize: SIMD2<UInt32>
  var particleCount: UInt32
  var frameIndex: UInt32
  var deltaTime: Float
  var motionScale: Float
  var lineScale: Float
  var opacity: Float
  var inverseViewport: SIMD2<Float>
  var padding: SIMD2<Float> = .zero
}

private final class WindParticleMetalRenderer: NSObject, MTKViewDelegate {
  private let device: MTLDevice
  private let commandQueue: MTLCommandQueue
  private let computePipeline: MTLComputePipelineState
  private let backgroundPipeline: MTLRenderPipelineState
  private let renderPipeline: MTLRenderPipelineState
  private let lock = NSLock()

  private var fieldBuffer: MTLBuffer?
  private var particleBuffer: MTLBuffer?
  private var columns = 1
  private var rows = 1
  private var particleCount = 0
  private var fieldSignature = Int.min
  private var frameIndex: UInt32 = 0
  private var lastFrameTime = CACurrentMediaTime()
  private var profile = WindRenderProfile(
    framesPerSecond: 24,
    particleScale: 1,
    lineScale: 1,
    reducesAccents: false
  )
  private var reducesMotion = false
  private var showsWindBackground = false

  init?(view: MTKView) {
    guard let device = view.device,
          let commandQueue = device.makeCommandQueue(),
          let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
          let computeFunction = library.makeFunction(name: "updateWindParticles"),
          let backgroundVertexFunction = library.makeFunction(name: "windBackgroundVertex"),
          let backgroundFragmentFunction = library.makeFunction(name: "windBackgroundFragment"),
          let vertexFunction = library.makeFunction(name: "windParticleVertex"),
          let fragmentFunction = library.makeFunction(name: "windParticleFragment"),
          let computePipeline = try? device.makeComputePipelineState(function: computeFunction) else {
      return nil
    }

    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = vertexFunction
    descriptor.fragmentFunction = fragmentFunction
    descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
    descriptor.colorAttachments[0].isBlendingEnabled = true
    descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
    descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
    descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
    descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
    guard let renderPipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
      return nil
    }

    let backgroundDescriptor = MTLRenderPipelineDescriptor()
    backgroundDescriptor.vertexFunction = backgroundVertexFunction
    backgroundDescriptor.fragmentFunction = backgroundFragmentFunction
    backgroundDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
    backgroundDescriptor.colorAttachments[0].isBlendingEnabled = true
    backgroundDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
    backgroundDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
    backgroundDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
    backgroundDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
    guard let backgroundPipeline = try? device.makeRenderPipelineState(descriptor: backgroundDescriptor) else {
      return nil
    }

    self.device = device
    self.commandQueue = commandQueue
    self.computePipeline = computePipeline
    self.backgroundPipeline = backgroundPipeline
    self.renderPipeline = renderPipeline
    super.init()
  }

  func update(
    field: WindMetalField,
    profile: WindRenderProfile,
    reducesMotion: Bool,
    showsWindBackground: Bool,
    in view: MTKView
  ) {
    lock.lock()
    defer { lock.unlock() }
    self.profile = profile
    self.reducesMotion = reducesMotion
    self.showsWindBackground = showsWindBackground
    view.preferredFramesPerSecond = max(10, Int(profile.framesPerSecond.rounded()))

    if field.signature != fieldSignature {
      fieldSignature = field.signature
      columns = max(field.columns, 1)
      rows = max(field.rows, 1)
      let vectors = field.vectors.isEmpty ? [SIMD4<Float>(0, -1, 0, 0)] : field.vectors
      fieldBuffer = vectors.withUnsafeBytes { bytes in
        guard let baseAddress = bytes.baseAddress else { return nil }
        return device.makeBuffer(bytes: baseAddress, length: bytes.count, options: [.storageModeShared])
      }
    }
    resizeParticlesIfNeeded(for: view.drawableSize)
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    lock.lock()
    resizeParticlesIfNeeded(for: size)
    lock.unlock()
  }

  func draw(in view: MTKView) {
    lock.lock()
    guard let fieldBuffer,
          let particleBuffer,
          particleCount > 0,
          let drawable = view.currentDrawable,
          let renderPassDescriptor = view.currentRenderPassDescriptor else {
      lock.unlock()
      return
    }
    let currentProfile = profile
    let currentReducesMotion = reducesMotion
    let currentColumns = columns
    let currentRows = rows
    let currentParticleCount = particleCount
    let currentShowsWindBackground = showsWindBackground
    lock.unlock()

    let now = CACurrentMediaTime()
    let delta = min(max(now - lastFrameTime, 1.0 / 120.0), 1.0 / 12.0)
    lastFrameTime = now
    frameIndex &+= 1
    let drawableSize = view.drawableSize
    var uniforms = WindMetalUniforms(
      gridSize: SIMD2(UInt32(currentColumns), UInt32(currentRows)),
      particleCount: UInt32(currentParticleCount),
      frameIndex: frameIndex,
      deltaTime: Float(delta),
      motionScale: currentReducesMotion ? 0.72 : 1.0,
      lineScale: Float(currentProfile.lineScale),
      opacity: currentReducesMotion ? 0.82 : 1.0,
      inverseViewport: SIMD2(
        1 / Float(max(drawableSize.width, 1)),
        1 / Float(max(drawableSize.height, 1))
      )
    )

    guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
    if let compute = commandBuffer.makeComputeCommandEncoder() {
      compute.setComputePipelineState(computePipeline)
      compute.setBuffer(particleBuffer, offset: 0, index: 0)
      compute.setBuffer(fieldBuffer, offset: 0, index: 1)
      compute.setBytes(&uniforms, length: MemoryLayout<WindMetalUniforms>.stride, index: 2)
      let width = min(computePipeline.maxTotalThreadsPerThreadgroup, 128)
      compute.dispatchThreads(
        MTLSize(width: currentParticleCount, height: 1, depth: 1),
        threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1)
      )
      compute.endEncoding()
    }

    renderPassDescriptor.colorAttachments[0].loadAction = .clear
    renderPassDescriptor.colorAttachments[0].storeAction = .store
    renderPassDescriptor.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    if let render = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) {
      if currentShowsWindBackground {
        var backgroundOpacity: Float = currentReducesMotion ? 0.72 : 1.0
        render.setRenderPipelineState(backgroundPipeline)
        render.setFragmentBuffer(fieldBuffer, offset: 0, index: 0)
        render.setFragmentBytes(&uniforms, length: MemoryLayout<WindMetalUniforms>.stride, index: 1)
        render.setFragmentBytes(&backgroundOpacity, length: MemoryLayout<Float>.stride, index: 2)
        render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      }
      render.setRenderPipelineState(renderPipeline)
      render.setVertexBuffer(particleBuffer, offset: 0, index: 0)
      render.setVertexBytes(&uniforms, length: MemoryLayout<WindMetalUniforms>.stride, index: 1)
      render.drawPrimitives(
        type: .triangle,
        vertexStart: 0,
        vertexCount: 6,
        instanceCount: currentParticleCount
      )
      render.endEncoding()
    }
    commandBuffer.present(drawable)
    commandBuffer.commit()
  }

  private func resizeParticlesIfNeeded(for size: CGSize) {
    let area = max(size.width * size.height, 1)
    let base = Int(area / (profile.reducesAccents ? 520 : 260))
    let scaled = Int(Double(base) * max(profile.particleScale, 0.35))
    let desired = min(
      profile.reducesAccents ? 1_150 : 3_200,
      max(profile.reducesAccents ? 520 : 900, scaled)
    )
    guard desired != particleCount || particleBuffer == nil else { return }
    particleCount = desired

    var state = UInt32(truncatingIfNeeded: desired &* 2_654_435_761)
    func nextRandom() -> Float {
      state = state &* 1_664_525 &+ 1_013_904_223
      return Float(state & 0x00FF_FFFF) / Float(0x0100_0000)
    }
    var particles: [WindMetalParticle] = []
    particles.reserveCapacity(desired)
    for index in 0..<desired {
      let position = SIMD2<Float>(nextRandom(), nextRandom())
      particles.append(WindMetalParticle(
        position: position,
        previous: position,
        age: nextRandom(),
        lifetime: 1.8 + nextRandom() * 3.8,
        strength: 0,
        seed: UInt32(truncatingIfNeeded: index &* 7_919 + 17)
      ))
    }
    particleBuffer = particles.withUnsafeBytes { bytes in
      guard let baseAddress = bytes.baseAddress else { return nil }
      return device.makeBuffer(bytes: baseAddress, length: bytes.count, options: [.storageModeShared])
    }
  }

  private static let shaderSource = #"""
  #include <metal_stdlib>
  using namespace metal;

  struct Particle {
    float2 position;
    float2 previous;
    float age;
    float lifetime;
    float strength;
    uint seed;
  };

  struct Uniforms {
    uint2 gridSize;
    uint particleCount;
    uint frameIndex;
    float deltaTime;
    float motionScale;
    float lineScale;
    float opacity;
    float2 inverseViewport;
    float2 padding;
  };

  struct VertexOut {
    float4 position [[position]];
    float alpha;
    float along;
  };

  struct BackgroundOut {
    float4 position [[position]];
    float2 uv;
  };

  vertex BackgroundOut windBackgroundVertex(uint vertexID [[vertex_id]]) {
    constexpr float2 positions[3] = {
      float2(-1.0f, -1.0f),
      float2( 3.0f, -1.0f),
      float2(-1.0f,  3.0f)
    };
    float2 position = positions[vertexID];
    BackgroundOut output;
    output.position = float4(position, 0.0f, 1.0f);
    output.uv = float2((position.x + 1.0f) * 0.5f, (1.0f - position.y) * 0.5f);
    return output;
  }

  float3 windBackgroundColor(float knots) {
    if (knots < 5.0f) {
      return mix(float3(0.10f, 0.24f, 0.72f), float3(0.06f, 0.54f, 0.90f), knots / 5.0f);
    }
    if (knots < 10.0f) {
      return mix(float3(0.06f, 0.54f, 0.90f), float3(0.05f, 0.72f, 0.54f), (knots - 5.0f) / 5.0f);
    }
    if (knots < 20.0f) {
      return mix(float3(0.05f, 0.72f, 0.54f), float3(0.45f, 0.78f, 0.25f), (knots - 10.0f) / 10.0f);
    }
    if (knots < 30.0f) {
      return mix(float3(0.45f, 0.78f, 0.25f), float3(0.94f, 0.49f, 0.22f), (knots - 20.0f) / 10.0f);
    }
    if (knots < 40.0f) {
      return mix(float3(0.94f, 0.49f, 0.22f), float3(0.83f, 0.20f, 0.56f), (knots - 30.0f) / 10.0f);
    }
    if (knots < 60.0f) {
      return mix(float3(0.83f, 0.20f, 0.56f), float3(0.47f, 0.16f, 0.92f), (knots - 40.0f) / 20.0f);
    }
    return mix(float3(0.47f, 0.16f, 0.92f), float3(0.36f, 0.11f, 0.70f), min((knots - 60.0f) / 20.0f, 1.0f));
  }

  float windBackgroundAlpha(float knots) {
    if (knots < 5.0f) { return 0.13f; }
    if (knots < 10.0f) { return 0.21f; }
    if (knots < 20.0f) { return 0.34f; }
    if (knots < 30.0f) { return 0.47f; }
    if (knots < 40.0f) { return 0.59f; }
    return 0.70f;
  }

  fragment half4 windBackgroundFragment(
    BackgroundOut input [[stage_in]],
    const device float4 *field [[buffer(0)]],
    constant Uniforms &uniforms [[buffer(1)]],
    constant float &opacityScale [[buffer(2)]]
  ) {
    float2 uv = clamp(input.uv, 0.0f, 1.0f);
    uint2 last = uniforms.gridSize - uint2(1u);
    float2 gridPosition = uv * float2(last);
    uint2 base = uint2(floor(gridPosition));
    uint2 next = min(base + uint2(1u), last);
    float2 ratio = fract(gridPosition);
    float4 topLeft = field[base.y * uniforms.gridSize.x + base.x];
    float4 topRight = field[base.y * uniforms.gridSize.x + next.x];
    float4 bottomLeft = field[next.y * uniforms.gridSize.x + base.x];
    float4 bottomRight = field[next.y * uniforms.gridSize.x + next.x];
    float4 top = mix(topLeft, topRight, ratio.x);
    float4 bottom = mix(bottomLeft, bottomRight, ratio.x);
    float4 wind = mix(top, bottom, ratio.y);
    float knots = max(wind.w, 0.0f) * 1.94384f;
    float3 color = windBackgroundColor(knots);
    float alpha = windBackgroundAlpha(knots) * opacityScale;
    return half4(half3(color), half(alpha));
  }

  uint hashValue(uint value) {
    value ^= value >> 16;
    value *= 0x7feb352du;
    value ^= value >> 15;
    value *= 0x846ca68bu;
    value ^= value >> 16;
    return value;
  }

  float random01(uint value) {
    return float(hashValue(value) & 0x00ffffffu) / float(0x01000000u);
  }

  kernel void updateWindParticles(
    device Particle *particles [[buffer(0)]],
    const device float4 *field [[buffer(1)]],
    constant Uniforms &uniforms [[buffer(2)]],
    uint id [[thread_position_in_grid]]
  ) {
    if (id >= uniforms.particleCount) { return; }
    Particle particle = particles[id];
    float2 position = particle.position;
    uint column = min(uint(clamp(position.x, 0.0f, 0.99999f) * float(uniforms.gridSize.x)), uniforms.gridSize.x - 1);
    uint row = min(uint(clamp(position.y, 0.0f, 0.99999f) * float(uniforms.gridSize.y)), uniforms.gridSize.y - 1);
    float4 wind = field[row * uniforms.gridSize.x + column];
    float strength = clamp(wind.z, 0.0f, 1.0f);
    float2 direction = length(wind.xy) > 0.01f ? normalize(wind.xy) : float2(0.0f, -1.0f);
    float speed = mix(0.025f, 0.115f, sqrt(strength)) * uniforms.motionScale;
    float2 nextPosition = position + direction * speed * uniforms.deltaTime;
    particle.age += uniforms.deltaTime / max(particle.lifetime, 0.5f);

    bool outside = nextPosition.x < -0.04f || nextPosition.x > 1.04f
      || nextPosition.y < -0.04f || nextPosition.y > 1.04f;
    if (outside || particle.age >= 1.0f) {
      uint generation = particle.seed ^ uniforms.frameIndex ^ (id * 747796405u);
      nextPosition = float2(random01(generation), random01(generation ^ 0x9e3779b9u));
      particle.age = random01(generation ^ 0x85ebca6bu) * 0.24f;
      particle.lifetime = 1.8f + random01(generation ^ 0xc2b2ae35u) * 3.8f;
      column = min(uint(nextPosition.x * float(uniforms.gridSize.x)), uniforms.gridSize.x - 1);
      row = min(uint(nextPosition.y * float(uniforms.gridSize.y)), uniforms.gridSize.y - 1);
      wind = field[row * uniforms.gridSize.x + column];
      strength = clamp(wind.z, 0.0f, 1.0f);
      direction = length(wind.xy) > 0.01f ? normalize(wind.xy) : float2(0.0f, -1.0f);
    }

    float trailLength = mix(0.008f, 0.027f, sqrt(strength));
    particle.position = nextPosition;
    particle.previous = nextPosition - direction * trailLength;
    particle.strength = strength;
    particles[id] = particle;
  }

  vertex VertexOut windParticleVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    const device Particle *particles [[buffer(0)]],
    constant Uniforms &uniforms [[buffer(1)]]
  ) {
    constexpr uint endpoint[6] = {0, 0, 1, 1, 0, 1};
    constexpr float side[6] = {-1.0f, 1.0f, -1.0f, -1.0f, 1.0f, 1.0f};
    Particle particle = particles[instanceID];
    float2 tangent = normalize(particle.position - particle.previous + float2(0.000001f, 0.0f));
    float2 normal = float2(-tangent.y, tangent.x);
    float along = float(endpoint[vertexID]);
    float2 base = endpoint[vertexID] == 0 ? particle.previous : particle.position;
    float widthPixels = mix(0.72f, 1.35f, sqrt(particle.strength)) * uniforms.lineScale;
    float2 position = base + normal * side[vertexID] * widthPixels * uniforms.inverseViewport;
    float2 ndc = position * 2.0f - 1.0f;
    ndc.y = -ndc.y;
    float lifeFade = smoothstep(0.0f, 0.12f, particle.age) * (1.0f - smoothstep(0.76f, 1.0f, particle.age));
    VertexOut output;
    output.position = float4(ndc, 0.0f, 1.0f);
    output.alpha = lifeFade * mix(0.22f, 0.94f, sqrt(particle.strength)) * uniforms.opacity;
    output.along = along;
    return output;
  }

  fragment half4 windParticleFragment(VertexOut input [[stage_in]]) {
    float headGlow = mix(0.32f, 1.0f, smoothstep(0.0f, 0.78f, input.along));
    return half4(half3(1.0h), half(input.alpha * headGlow));
  }
  """#
}
