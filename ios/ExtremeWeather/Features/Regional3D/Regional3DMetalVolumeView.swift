import MapKit
import MetalKit
import SwiftUI
import UIKit

enum Regional3DRendererMode: String, CaseIterable, Identifiable {
  case realityKit
  case metalVolume

  var id: String { rawValue }
}

struct Regional3DMetalVolumeView: UIViewRepresentable {
  var frame: RegionalWeatherFrame
  var cycloneFocus: RegionalTropicalCycloneCandidate?
  var observation: RegionalHimawariObservation?
  var nowcast: RegionalJMANowcastObservation?
  var mapImage: UIImage?
  var quality: Regional3DRenderQuality
  var showsClouds: Bool
  var showsObservation: Bool
  var showsPrecipitation: Bool
  var cameraMode: Regional3DCameraMode
  var preferredFlightCoordinate: CLLocationCoordinate2D?
  var cameraResetToken: Int
  var cameraZoomCommand: Int
  var cameraZoomDirection: Float
  var verticalScale: Regional3DVerticalScale
  var nowcastObservationWeight: Float
  var isRenderingSuspended: Bool = false
  @Binding var cameraYaw: Float
  @Binding var cameraDistance: Float
  @Binding var prefersDetailedMap: Bool

  func makeCoordinator() -> Renderer {
    Renderer(
      frame: frame,
      cycloneFocus: cycloneFocus,
      observation: observation,
      nowcast: nowcast,
      mapImage: mapImage,
      quality: quality,
      showsClouds: showsClouds,
      showsObservation: showsObservation,
      showsPrecipitation: showsPrecipitation,
      cameraMode: cameraMode,
      preferredFlightCoordinate: preferredFlightCoordinate,
      cameraResetToken: cameraResetToken,
      cameraZoomCommand: cameraZoomCommand,
      cameraZoomDirection: cameraZoomDirection,
      verticalScale: verticalScale,
      nowcastObservationWeight: nowcastObservationWeight,
      usesBuildWeekStormVolume: false,
      cameraYawBinding: $cameraYaw,
      cameraDistanceBinding: $cameraDistance,
      detailedMapBinding: $prefersDetailedMap,
      compositionMode: .standalone,
      compositeCameraState: nil
    )
  }

  func makeUIView(context: Context) -> MTKView {
    let view = MTKView()
    view.device = MTLCreateSystemDefaultDevice()
    view.colorPixelFormat = .bgra8Unorm
    view.clearColor = MTLClearColor(red: 0.025, green: 0.040, blue: 0.065, alpha: 1)
    view.framebufferOnly = true
    view.isPaused = isRenderingSuspended || !showsPrecipitation
    view.isHidden = isRenderingSuspended
    view.enableSetNeedsDisplay = true
    view.preferredFramesPerSecond = 15
    view.layer.magnificationFilter = .linear
    view.layer.minificationFilter = .linear
    view.delegate = context.coordinator
    context.coordinator.configure(view: view)
    context.coordinator.setRenderingSuspended(isRenderingSuspended, view: view)
    return view
  }

  func updateUIView(_ uiView: MTKView, context: Context) {
    context.coordinator.setRenderingSuspended(isRenderingSuspended, view: uiView)
    guard !isRenderingSuspended else { return }
    context.coordinator.update(
      frame: frame,
      cycloneFocus: cycloneFocus,
      observation: observation,
      nowcast: nowcast,
      mapImage: mapImage,
      quality: quality,
      showsClouds: showsClouds,
      showsObservation: showsObservation,
      showsPrecipitation: showsPrecipitation,
      cameraMode: cameraMode,
      preferredFlightCoordinate: preferredFlightCoordinate,
      cameraResetToken: cameraResetToken,
      cameraZoomCommand: cameraZoomCommand,
      cameraZoomDirection: cameraZoomDirection,
      verticalScale: verticalScale,
      nowcastObservationWeight: nowcastObservationWeight,
      usesBuildWeekStormVolume: false,
      view: uiView
    )
  }

  static func dismantleUIView(_ uiView: MTKView, coordinator: Renderer) {
    uiView.delegate = nil
    coordinator.dismantle()
  }

  final class Renderer: NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
    enum CompositionMode {
      case standalone
      case atmosphereOverlay
    }

    private let cameraYawBinding: Binding<Float>
    private let cameraDistanceBinding: Binding<Float>
    private let detailedMapBinding: Binding<Bool>
    private let compositionMode: CompositionMode
    private let compositeCameraState: Regional3DCompositeCameraState?
    private struct Uniforms {
      var resolutionAndPlane: SIMD4<Float>
      var cameraPositionAndFov: SIMD4<Float>
      var cameraForwardAndMode: SIMD4<Float>
      var cameraRightAndClouds: SIMD4<Float>
      var cameraUpAndRain: SIMD4<Float>
      var cloudParameters: SIMD4<Float>
      var stormParameters: SIMD4<Float>
      var verticalParameters: SIMD4<Float>
      var animationParameters: SIMD4<Float>
    }

    private struct RenderBudget {
      var framesPerSecond: Int
      var resolutionScale: CGFloat
      var raySteps: Float
      var usesDensityShadow: Bool
    }

    private struct RainTextureSource {
      var token: String
      var values: [Float]
      var width: Int
      var height: Int
    }

    private weak var view: MTKView?
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var precipitationPipeline: MTLRenderPipelineState?
    private var sampler: MTLSamplerState?
    private var cloudNoiseSampler: MTLSamplerState?
    private var cloudNoiseTexture: MTLTexture?
    private var lowCloudTexture: MTLTexture?
    private var middleCloudTexture: MTLTexture?
    private var highCloudTexture: MTLTexture?
    private var totalCloudTexture: MTLTexture?
    private var rainTexture: MTLTexture?
    private var cloudRainTexture: MTLTexture?
    private var cachedRainTextureSource: RainTextureSource?
    private var mapTexture: MTLTexture?
    private var vertical700Texture: MTLTexture?
    private var vertical500Texture: MTLTexture?
    private var vertical300Texture: MTLTexture?
    private var infraredTexture: MTLTexture?
    private var rainWindTexture: MTLTexture?
    private var sceneTexture: MTLTexture?
    private var lastSceneCameraPosition: SIMD3<Float>?
    private var lastSceneCameraForward: SIMD3<Float>?
    private var lastSceneCameraFov: Float?
    private var hasVerticalGuidance = false
    private var cycloneCandidate: RegionalTropicalCycloneCandidate?

    private var frame: RegionalWeatherFrame
    private var observation: RegionalHimawariObservation?
    private var nowcast: RegionalJMANowcastObservation?
    private var mapImage: UIImage?
    private var quality: Regional3DRenderQuality
    private var showsClouds: Bool
    private var showsObservation: Bool
    private var showsPrecipitation: Bool
    private var cameraMode: Regional3DCameraMode
    private var preferredFlightCoordinate: CLLocationCoordinate2D?
    private var cameraResetToken: Int
    private var cameraZoomCommand: Int
    private var cameraZoomDirection: Float
    private var verticalScale: Regional3DVerticalScale
    private var nowcastObservationWeight: Float
    private var usesBuildWeekStormVolume: Bool
    private var lightDirection = SIMD3<Float>(-0.48, 0.72, -0.30)
    private var renderToken = ""
    private var sceneIsDirty = true
    private let animationStart = CACurrentMediaTime()

    private var focus = SIMD2<Float>(0, -0.08)
    private var overviewFocus = SIMD2<Float>(repeating: 0)
    private var distance: Float = 3.25
    private var yaw: Float = 0
    private var pitch: Float = 0.56
    private var automaticZoomDisplayLink: CADisplayLink?
    private var automaticZoomMotion = Regional3DFlightZoomMotion()
    private var automaticOrbitMotion = Regional3DFlightOrbitMotion()
    private var automaticZoomIsActive = false
    private var renderingIsSuspended = false
    private var publicationGeneration = 0

    // A compact authored volume replaces most procedural value-noise work in
    // the physically scaled ArcGIS atmosphere. 48^3 RGBA8 is about 420 KiB;
    // hardware trilinear sampling provides four independently scaled
    // Perlin-Worley-style fields in one texture read.
    private static let cloudNoiseTextureSize = 48
    private static let cloudNoiseVolumeBytes = makeCloudNoiseVolume(
      size: cloudNoiseTextureSize
    )

    init(
      frame: RegionalWeatherFrame,
      cycloneFocus: RegionalTropicalCycloneCandidate?,
      observation: RegionalHimawariObservation?,
      nowcast: RegionalJMANowcastObservation?,
      mapImage: UIImage?,
      quality: Regional3DRenderQuality,
      showsClouds: Bool,
      showsObservation: Bool,
      showsPrecipitation: Bool,
      cameraMode: Regional3DCameraMode,
      preferredFlightCoordinate: CLLocationCoordinate2D?,
      cameraResetToken: Int,
      cameraZoomCommand: Int,
      cameraZoomDirection: Float,
      verticalScale: Regional3DVerticalScale,
      nowcastObservationWeight: Float,
      usesBuildWeekStormVolume: Bool,
      cameraYawBinding: Binding<Float>,
      cameraDistanceBinding: Binding<Float>,
      detailedMapBinding: Binding<Bool>,
      compositionMode: CompositionMode,
      compositeCameraState: Regional3DCompositeCameraState?
    ) {
      self.cameraYawBinding = cameraYawBinding
      self.cameraDistanceBinding = cameraDistanceBinding
      self.detailedMapBinding = detailedMapBinding
      self.compositionMode = compositionMode
      self.compositeCameraState = compositeCameraState
      self.frame = frame
      self.observation = observation
      self.nowcast = nowcast
      self.mapImage = mapImage
      self.quality = quality
      self.showsClouds = showsClouds
      self.showsObservation = showsObservation
      self.showsPrecipitation = showsPrecipitation
      self.cameraMode = cameraMode
      self.preferredFlightCoordinate = preferredFlightCoordinate
      self.cameraResetToken = cameraResetToken
      self.cameraZoomCommand = cameraZoomCommand
      self.cameraZoomDirection = cameraZoomDirection
      self.verticalScale = verticalScale
      self.nowcastObservationWeight = nowcastObservationWeight
      self.usesBuildWeekStormVolume = usesBuildWeekStormVolume
      let lightDate = compositionMode == .atmosphereOverlay
        ? Self.presentationDaylightDate(for: frame.validTime)
        : frame.validTime
      self.lightDirection = Self.solarLightDirection(for: lightDate)
      self.cycloneCandidate = cycloneFocus
      super.init()
      focus = Self.makeCloudFocus(
        frame: frame,
        cycloneFocus: cycloneFocus,
        preferredCoordinate: preferredFlightCoordinate
      )
      resetCamera()
    }

    func configure(view: MTKView) {
      guard let device = view.device else { return }
      self.view = view
      self.device = device
      commandQueue = device.makeCommandQueue()
      pipeline = makePipeline(device: device, pixelFormat: view.colorPixelFormat)
      sampler = makeSampler(device: device)
      cloudNoiseSampler = makeCloudNoiseSampler(device: device)
      cloudNoiseTexture = makeCloudNoiseTexture(device: device)
      if compositionMode == .standalone {
        installGestures(in: view)
        installAutomaticZoom()
      }
      rebuildTextures()
      renderToken = makeRenderToken()
      sceneIsDirty = true
      updateAnimationState(view: view)
      updateAutomaticZoomActivity(resetMotion: true)
      view.setNeedsDisplay()
    }

    func dismantle() {
      publicationGeneration += 1
      automaticZoomDisplayLink?.invalidate()
      automaticZoomDisplayLink = nil
      if let view {
        view.isPaused = true
        view.gestureRecognizers?.forEach(view.removeGestureRecognizer)
      }
      sceneTexture = nil
      lastSceneCameraPosition = nil
      lastSceneCameraForward = nil
      lastSceneCameraFov = nil
      rainWindTexture = nil
      infraredTexture = nil
      vertical300Texture = nil
      vertical500Texture = nil
      vertical700Texture = nil
      mapTexture = nil
      cloudRainTexture = nil
      rainTexture = nil
      totalCloudTexture = nil
      highCloudTexture = nil
      middleCloudTexture = nil
      lowCloudTexture = nil
      cloudNoiseTexture = nil
      cloudNoiseSampler = nil
      sampler = nil
      precipitationPipeline = nil
      pipeline = nil
      commandQueue = nil
      device = nil
      view = nil
    }

    func update(
      frame: RegionalWeatherFrame,
      cycloneFocus: RegionalTropicalCycloneCandidate?,
      observation: RegionalHimawariObservation?,
      nowcast: RegionalJMANowcastObservation?,
      mapImage: UIImage?,
      quality: Regional3DRenderQuality,
      showsClouds: Bool,
      showsObservation: Bool,
      showsPrecipitation: Bool,
      cameraMode: Regional3DCameraMode,
      preferredFlightCoordinate: CLLocationCoordinate2D?,
      cameraResetToken: Int,
      cameraZoomCommand: Int,
      cameraZoomDirection: Float,
      verticalScale: Regional3DVerticalScale,
      nowcastObservationWeight: Float,
      usesBuildWeekStormVolume: Bool,
      view: MTKView
    ) {
      let oldMode = self.cameraMode
      let oldResetToken = self.cameraResetToken
      let oldZoomCommand = self.cameraZoomCommand
      self.frame = frame
      self.observation = observation
      self.nowcast = nowcast
      self.mapImage = mapImage
      self.quality = quality
      self.showsClouds = showsClouds
      self.showsObservation = showsObservation
      self.showsPrecipitation = showsPrecipitation
      self.cameraMode = cameraMode
      self.preferredFlightCoordinate = preferredFlightCoordinate
      self.cameraResetToken = cameraResetToken
      self.cameraZoomCommand = cameraZoomCommand
      self.cameraZoomDirection = cameraZoomDirection
      self.verticalScale = verticalScale
      self.nowcastObservationWeight = nowcastObservationWeight
      self.usesBuildWeekStormVolume = usesBuildWeekStormVolume
      self.cycloneCandidate = cycloneFocus

      let nextToken = makeRenderToken()
      if nextToken != renderToken {
        let lightDate = compositionMode == .atmosphereOverlay
          ? Self.presentationDaylightDate(for: frame.validTime)
          : frame.validTime
        lightDirection = Self.solarLightDirection(for: lightDate)
        focus = Self.makeCloudFocus(
          frame: frame,
          cycloneFocus: cycloneFocus,
          preferredCoordinate: preferredFlightCoordinate
        )
        rebuildTextures()
        renderToken = nextToken
        sceneIsDirty = true
      }
      if oldMode != cameraMode || oldResetToken != cameraResetToken {
        resetCamera()
      }
      if oldZoomCommand != cameraZoomCommand {
        applyZoom(direction: cameraZoomDirection)
      }
      updateAnimationState(view: view)
      updateAutomaticZoomActivity()
      view.setNeedsDisplay()
    }

    func setRenderingSuspended(_ suspended: Bool, view: MTKView) {
      guard renderingIsSuspended != suspended else {
        view.isHidden = suspended
        return
      }
      renderingIsSuspended = suspended
      view.isHidden = suspended
      updateAutomaticZoomActivity()
      updateAnimationState(view: view)
      if !suspended {
        sceneIsDirty = true
        view.setNeedsDisplay()
      }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
      sceneTexture = nil
      sceneIsDirty = true
      view.setNeedsDisplay()
    }

    private func updateAnimationState(view: MTKView) {
      let budget = renderBudget
      view.preferredFramesPerSecond = budget.framesPerSecond
      let nativeScale = view.window?.screen.scale ?? UIScreen.main.scale
      // The RealityKit terrain remains native resolution. Only the naturally
      // soft atmosphere layer is rendered below one point per pixel when the
      // device budget requires it, then linearly composited over the terrain.
      let targetScale = max(nativeScale * budget.resolutionScale, 0.8)
      if abs(view.contentScaleFactor - targetScale) > 0.01 {
        view.contentScaleFactor = targetScale
        sceneTexture = nil
        sceneIsDirty = true
      }
      view.isPaused = renderingIsSuspended
        || (compositionMode == .standalone && !showsPrecipitation)
    }

    private var renderBudget: RenderBudget {
      let tier = DevicePerformanceProfile.current.tier
      var budget: RenderBudget
      switch quality {
      case .light:
        budget = RenderBudget(
          framesPerSecond: 10,
          resolutionScale: tier == .constrained ? 0.26 : 0.30,
          raySteps: 14,
          usesDensityShadow: false
        )
      case .automatic:
        budget = switch tier {
        case .constrained:
          RenderBudget(framesPerSecond: 10, resolutionScale: 0.27, raySteps: 14, usesDensityShadow: false)
        case .balanced:
          RenderBudget(framesPerSecond: 12, resolutionScale: 0.30, raySteps: 16, usesDensityShadow: false)
        case .high:
          RenderBudget(framesPerSecond: 15, resolutionScale: 0.38, raySteps: 22, usesDensityShadow: true)
        }
      case .detailed:
        budget = switch tier {
        case .constrained:
          RenderBudget(framesPerSecond: 12, resolutionScale: 0.32, raySteps: 18, usesDensityShadow: false)
        case .balanced:
          RenderBudget(framesPerSecond: 15, resolutionScale: 0.40, raySteps: 24, usesDensityShadow: true)
        case .high:
          RenderBudget(framesPerSecond: 18, resolutionScale: 0.50, raySteps: 30, usesDensityShadow: true)
        }
      }

      if compositionMode == .atmosphereOverlay,
         quality == .automatic,
         let camera = compositeCameraState?.snapshot(),
         camera.isValid,
         !camera.prefersResponsiveUpdates {
        // Interaction remains deliberately cheap below. Once ArcGIS settles,
        // restore roughly one rendered pixel per screen point so kilometre-
        // scale billow lighting is not erased by magnification filtering.
        switch tier {
        case .constrained:
          budget.resolutionScale = max(budget.resolutionScale, 0.46)
          budget.raySteps = max(budget.raySteps, 20)
        case .balanced:
          budget.resolutionScale = max(budget.resolutionScale, 0.54)
          budget.raySteps = max(budget.raySteps, 22)
        case .high:
          budget.resolutionScale = max(budget.resolutionScale, 0.62)
          budget.raySteps = max(budget.raySteps, 26)
          budget.usesDensityShadow = true
        }
      }

      if compositionMode == .atmosphereOverlay,
         compositeCameraState?.snapshot().prefersResponsiveUpdates == true {
#if targetEnvironment(simulator)
        // ArcGIS plus the ray marcher can otherwise stall the host Mac. Keep
        // Simulator work bounded while preserving a useful interaction rate.
        // The periodic 3-D texture replaces the former multi-octave analytic
        // noise, so a little of that GPU saving can now go back into spatial
        // resolution and ray coverage without returning to the host-wide
        // stalls seen with the procedural shader.
        budget.framesPerSecond = max(budget.framesPerSecond, 12)
        budget.resolutionScale = min(budget.resolutionScale, 0.36)
        // 20 is the shader-side quality switch that enables the altitude-
        // aware 28...38 sample floor. Staying below it leaves visible bands
        // where a shallow ray crosses the physically thin cloud layer.
        budget.raySteps = 20
#else
        // The ArcGIS camera changes continuously during a gesture. Ten frames
        // per second made the weather layer visibly trail the terrain, so buy
        // responsiveness with a slightly cheaper atmosphere pass.
        budget.framesPerSecond = max(
          budget.framesPerSecond,
          tier == .constrained ? 15 : 18
        )
        budget.resolutionScale = min(
          budget.resolutionScale,
          tier == .constrained ? 0.36 : 0.42
        )
        budget.raySteps = tier == .constrained ? 20 : 22
#endif
        budget.usesDensityShadow = false
      }

      if compositionMode == .atmosphereOverlay,
         usesBuildWeekStormVolume,
         compositeCameraState?.snapshot().prefersResponsiveUpdates == true {
        // The showcase route is itself the product demo. The generic moving-
        // camera budget drops an iPhone 13 to 27% resolution, which blurs the
        // newly varied cloud top back into a flat sheet. Keep a modest floor
        // only for the deterministic demo; ray count/FPS and the thermal or
        // Low Power fallback below remain unchanged.
#if targetEnvironment(simulator)
        budget.resolutionScale = max(budget.resolutionScale, 0.34)
#else
        let showcaseFloor: CGFloat = switch tier {
        case .constrained: 0.36
        case .balanced: 0.40
        case .high: 0.46
        }
        budget.resolutionScale = max(budget.resolutionScale, showcaseFloor)
#endif
      }

      let processInfo = ProcessInfo.processInfo
      let isThermallyLimited = processInfo.thermalState == .serious
        || processInfo.thermalState == .critical
      if processInfo.isLowPowerModeEnabled || isThermallyLimited {
        budget.framesPerSecond = min(budget.framesPerSecond, 10)
        // Never increase resolution while entering the thermal/low-power
        // fallback. The former 0.28 floor raised ArcGIS from 0.24 to 0.28.
        budget.resolutionScale = max(budget.resolutionScale * 0.82, 0.20)
        budget.raySteps = max(floor(budget.raySteps * 0.75), 12)
        budget.usesDensityShadow = false
      }
      return budget
    }

    func draw(in view: MTKView) {
      guard !renderingIsSuspended else { return }
      guard let commandQueue,
            let pipeline,
            let precipitationPipeline,
            let sampler,
            let cloudNoiseSampler,
            let cloudNoiseTexture,
            let lowCloudTexture,
            let middleCloudTexture,
            let highCloudTexture,
            let totalCloudTexture,
            let rainTexture,
            let cloudRainTexture,
            let rainWindTexture,
            let vertical700Texture,
            let vertical500Texture,
            let vertical300Texture,
            let infraredTexture,
            let drawable = view.currentDrawable,
            let descriptor = view.currentRenderPassDescriptor,
            let commandBuffer = commandQueue.makeCommandBuffer() else {
        return
      }

      var uniforms = makeUniforms(drawableSize: view.drawableSize)
      guard let sceneTexture = ensureSceneTexture(for: view, device: drawable.texture.device) else { return }

      if shouldRenderScene(using: uniforms) {
        let sceneDescriptor = MTLRenderPassDescriptor()
        sceneDescriptor.colorAttachments[0].texture = sceneTexture
        sceneDescriptor.colorAttachments[0].loadAction = .clear
        sceneDescriptor.colorAttachments[0].storeAction = .store
        sceneDescriptor.colorAttachments[0].clearColor = view.clearColor
        guard let sceneEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: sceneDescriptor) else {
          return
        }
        sceneEncoder.setRenderPipelineState(pipeline)
        sceneEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        sceneEncoder.setFragmentTexture(lowCloudTexture, index: 0)
        sceneEncoder.setFragmentTexture(middleCloudTexture, index: 1)
        sceneEncoder.setFragmentTexture(highCloudTexture, index: 2)
        // The cloud path receives a widened moisture footprint so an observed
        // rain core grows a realistically broad tower. Falling streaks below
        // continue to use the unmodified JMA texture.
        sceneEncoder.setFragmentTexture(cloudRainTexture, index: 3)
        sceneEncoder.setFragmentTexture(mapTexture, index: 4)
        sceneEncoder.setFragmentTexture(vertical700Texture, index: 5)
        sceneEncoder.setFragmentTexture(vertical500Texture, index: 6)
        sceneEncoder.setFragmentTexture(vertical300Texture, index: 7)
        sceneEncoder.setFragmentTexture(infraredTexture, index: 8)
        sceneEncoder.setFragmentTexture(totalCloudTexture, index: 9)
        sceneEncoder.setFragmentTexture(rainTexture, index: 10)
        sceneEncoder.setFragmentTexture(cloudNoiseTexture, index: 11)
        sceneEncoder.setFragmentSamplerState(sampler, index: 0)
        sceneEncoder.setFragmentSamplerState(cloudNoiseSampler, index: 1)
        sceneEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        sceneEncoder.endEncoding()
        rememberRenderedCamera(from: uniforms)
        sceneIsDirty = false
      }

      guard let precipitationEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
        return
      }
      precipitationEncoder.setRenderPipelineState(precipitationPipeline)
      precipitationEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
      precipitationEncoder.setFragmentTexture(sceneTexture, index: 0)
      precipitationEncoder.setFragmentTexture(rainTexture, index: 1)
      precipitationEncoder.setFragmentTexture(rainWindTexture, index: 2)
      precipitationEncoder.setFragmentSamplerState(sampler, index: 0)
      precipitationEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      precipitationEncoder.endEncoding()
      commandBuffer.present(drawable)
      commandBuffer.commit()
    }

    private func shouldRenderScene(using uniforms: Uniforms) -> Bool {
      if sceneIsDirty { return true }
      guard compositionMode == .atmosphereOverlay,
            let lastPosition = lastSceneCameraPosition,
            let lastForward = lastSceneCameraForward,
            let lastFov = lastSceneCameraFov else {
        return false
      }
      let position = SIMD3<Float>(
        uniforms.cameraPositionAndFov.x,
        uniforms.cameraPositionAndFov.y,
        uniforms.cameraPositionAndFov.z
      )
      let forward = SIMD3<Float>(
        uniforms.cameraForwardAndMode.x,
        uniforms.cameraForwardAndMode.y,
        uniforms.cameraForwardAndMode.z
      )
      return simd_length_squared(position - lastPosition) > 0.000_000_25
        || simd_dot(forward, lastForward) < 0.999_995
        || abs(uniforms.cameraPositionAndFov.w - lastFov) > 0.000_1
    }

    private func rememberRenderedCamera(from uniforms: Uniforms) {
      lastSceneCameraPosition = SIMD3<Float>(
        uniforms.cameraPositionAndFov.x,
        uniforms.cameraPositionAndFov.y,
        uniforms.cameraPositionAndFov.z
      )
      lastSceneCameraForward = SIMD3<Float>(
        uniforms.cameraForwardAndMode.x,
        uniforms.cameraForwardAndMode.y,
        uniforms.cameraForwardAndMode.z
      )
      lastSceneCameraFov = uniforms.cameraPositionAndFov.w
    }

    private func ensureSceneTexture(for view: MTKView, device: MTLDevice) -> MTLTexture? {
      let width = max(Int(view.drawableSize.width), 1)
      let height = max(Int(view.drawableSize.height), 1)
      if let sceneTexture, sceneTexture.width == width, sceneTexture.height == height {
        return sceneTexture
      }
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: view.colorPixelFormat,
        width: width,
        height: height,
        mipmapped: false
      )
      descriptor.usage = [.renderTarget, .shaderRead]
      descriptor.storageMode = .private
      sceneTexture = device.makeTexture(descriptor: descriptor)
      sceneIsDirty = true
      return sceneTexture
    }

    private func makePipeline(device: MTLDevice, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
      let source = """
      #include <metal_stdlib>
      using namespace metal;

      struct Uniforms {
        float4 resolutionAndPlane;
        float4 cameraPositionAndFov;
        float4 cameraForwardAndMode;
        float4 cameraRightAndClouds;
        float4 cameraUpAndRain;
        float4 cloudParameters;
        float4 stormParameters;
        float4 verticalParameters;
        float4 animationParameters;
      };

      struct VertexOut {
        float4 position [[position]];
        float2 uv;
      };

      vertex VertexOut regional_volume_vertex(uint id [[vertex_id]]) {
        const float2 positions[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        VertexOut out;
        out.position = float4(positions[id], 0.0, 1.0);
        out.uv = positions[id] * 0.5 + 0.5;
        return out;
      }

      float2 boxIntersection(float3 origin, float3 direction, float3 boxMin, float3 boxMax) {
        float3 inverseDirection = 1.0 / max(abs(direction), float3(0.0001)) * sign(direction);
        float3 t0 = (boxMin - origin) * inverseDirection;
        float3 t1 = (boxMax - origin) * inverseDirection;
        float3 nearValue = min(t0, t1);
        float3 farValue = max(t0, t1);
        return float2(max(max(nearValue.x, nearValue.y), nearValue.z),
                      min(min(farValue.x, farValue.y), farValue.z));
      }

      float cloudHash(float3 point) {
        point = fract(point * 0.1031);
        point += dot(point, point.yzx + 33.33);
        return fract((point.x + point.y) * point.z);
      }

      float cloudValueNoise(float3 point) {
        float3 cell = floor(point);
        float3 fraction = fract(point);
        fraction = fraction * fraction * (3.0 - 2.0 * fraction);
        float n000 = cloudHash(cell + float3(0.0, 0.0, 0.0));
        float n100 = cloudHash(cell + float3(1.0, 0.0, 0.0));
        float n010 = cloudHash(cell + float3(0.0, 1.0, 0.0));
        float n110 = cloudHash(cell + float3(1.0, 1.0, 0.0));
        float n001 = cloudHash(cell + float3(0.0, 0.0, 1.0));
        float n101 = cloudHash(cell + float3(1.0, 0.0, 1.0));
        float n011 = cloudHash(cell + float3(0.0, 1.0, 1.0));
        float n111 = cloudHash(cell + float3(1.0, 1.0, 1.0));
        float nearX0 = mix(n000, n100, fraction.x);
        float nearX1 = mix(n010, n110, fraction.x);
        float farX0 = mix(n001, n101, fraction.x);
        float farX1 = mix(n011, n111, fraction.x);
        return mix(
          mix(nearX0, nearX1, fraction.y),
          mix(farX0, farX1, fraction.y),
          fraction.z
        );
      }

      float cloudFBM(float3 point) {
        float value = 0.0;
        float amplitude = 0.54;
        float normalization = 0.0;
        // Three octaves retain the large, middle and fine cloud scales while
        // avoiding a fourth value-noise evaluation for every ray-march sample.
        for (int octave = 0; octave < 3; ++octave) {
          value += cloudValueNoise(point) * amplitude;
          normalization += amplitude;
          point = point * 2.03 + float3(13.1, 7.7, 5.3);
          amplitude *= 0.50;
        }
        return value / max(normalization, 0.001);
      }

      float cloudBillowNoise(float3 point) {
        float broad = cloudValueNoise(point);
        float fine = cloudValueNoise(point * 2.07 + float3(5.2, 9.1, 2.8));
        return broad * 0.72 + fine * 0.28;
      }

      float cloudDomainFade(float2 uv) {
        float edgeDistance = min(min(uv.x, uv.y), min(1.0 - uv.x, 1.0 - uv.y));
        float boundaryNoise = cloudValueNoise(float3(uv.x * 8.0, 2.7, uv.y * 8.0));
        float irregularDistance = edgeDistance + (boundaryNoise - 0.5) * 0.040;
        float hardGuard = smoothstep(0.0, 0.012, edgeDistance);
        return hardGuard * smoothstep(0.006, 0.100, irregularDistance);
      }

      float cloudPhase(float cosineAngle, float asymmetry) {
        float g2 = asymmetry * asymmetry;
        float denominator = pow(
          max(1.0 + g2 - 2.0 * asymmetry * cosineAngle, 0.001),
          1.5
        );
        return (1.0 - g2) / denominator;
      }

      float verticalLayer(float altitude, float center, float radius) {
        float value = (altitude - center) / max(radius, 0.002);
        return exp(-value * value * 1.55);
      }

      float cloudEllipsoid(float3 point, float3 center, float3 radii) {
        return 1.0 - length((point - center) / max(radii, float3(0.0001)));
      }

      float cloudSmoothUnion(float first, float second, float softness) {
        float blend = clamp(
          0.5 + 0.5 * (first - second) / max(softness, 0.001),
          0.0,
          1.0
        );
        return mix(second, first, blend)
          + softness * blend * (1.0 - blend);
      }

      float4 stormShape(float3 point, float4 storm) {
        float2 delta = point.xz - storm.xy;
        float radius = length(delta);
        float angle = atan2(delta.y, delta.x);
        float eye = 1.0 - smoothstep(0.030, 0.052, radius);
        float eyewall = exp(-pow((radius - 0.071) / 0.019, 2.0));
        float spiralPhase = angle * 3.0 - log(max(radius, 0.018)) * 5.1;
        float spiral = smoothstep(0.43, 0.94, sin(spiralPhase) * 0.5 + 0.5)
          * smoothstep(0.072, 0.115, radius)
          * (1.0 - smoothstep(0.245, 0.340, radius));
        float core = exp(-pow((radius - 0.135) / 0.092, 2.0));
        return float4(eye, eyewall, spiral, core);
      }

      float sampleDensity(float3 point,
                          float2 plane,
                          float layerMode,
                          float verticalGuidance,
                          float infraredGuidance,
                          float horizontalDetailScale,
                          float4 storm,
                          texture2d<float> lowTexture,
                          texture2d<float> middleTexture,
                          texture2d<float> highTexture,
                          texture2d<float> totalTexture,
                          texture2d<float> rainTexture,
                          texture2d<float> vertical700Texture,
                          texture2d<float> vertical500Texture,
                          texture2d<float> vertical300Texture,
                          texture2d<float> infraredTexture,
                          texture2d<float> surfaceRainTexture,
                          texture3d<float> cloudNoiseTexture,
                          sampler linearSampler,
                          sampler cloudNoiseSampler) {
        float2 baseUV = float2(point.x / plane.x + 0.5, point.z / plane.y + 0.5);
        // Keep meteorological fields registered to the map. Warping UV by
        // altitude produced artificial arcs and apparent cloud motion around
        // Japan that were not present in the model grid.
        float2 uv = baseUV;
        if (any(uv < 0.0) || any(uv > 1.0) || point.y < 0.01 || point.y > 0.34) {
          return 0.0;
        }
        bool isolatedDensityDiagnostic = storm.w < -0.5 && storm.w > -1.5;
        bool syntheticStormTower = storm.w > 3.5 && storm.w < 4.5;
        if (isolatedDensityDiagnostic || syntheticStormTower) {
          // Diagnostic-only analytic cumulonimbus. This deliberately bypasses
          // every weather texture so Simulator QA can separate a density-field
          // problem from ray traversal/projection artefacts. The body is a
          // union of offset cauliflower turrets rather than stacked horizontal
          // ellipsoids: a narrow rain-fed trunk grows into a lopsided crown and
          // only then spreads into an eroded anvil.
          float3 local = point - float3(storm.x, storm.z, storm.y);
          // The public demo uses its georeferenced canopy for the synoptic
          // system. Its near-camera pass is intentionally one coherent storm
          // wall, so samples well outside the authored multicell cluster can
          // return immediately instead of rebuilding a second flat model deck.
          if (syntheticStormTower && length(local.xz) > 0.014) {
            return 0.0;
          }
          float syntheticWeatherDensity = 0.0;
          float syntheticDeckDensity = 0.0;
          if (syntheticStormTower && false) {
            // Build Week's orbital ImageFrame and its flight-level ray march
            // must describe the same weather field. The former implementation
            // returned zero outside one analytic tower, so descending beneath
            // any other visible canopy patch revealed an impossible blue sky.
            // Reconstruct the synthetic frame as vertically separated, noisy
            // low/middle/high bodies before adding the showcase tower.
            float demoLow = lowTexture.sample(linearSampler, uv).r;
            float demoMiddle = middleTexture.sample(linearSampler, uv).r;
            float demoHigh = highTexture.sample(linearSampler, uv).r;
            float demoTotal = totalTexture.sample(linearSampler, uv).r;
            float demoRain = max(
              rainTexture.sample(linearSampler, uv).r,
              surfaceRainTexture.sample(linearSampler, uv).r
            );
            // Shape controls must stay constant through the vertical column.
            // Sampling the former "height" noise with point.y made every ray
            // solve a different cloud-top surface. From above that converged
            // into an evenly dimpled blanket. Independent channels in one
            // map-locked sample choose the synoptic clusters and individual
            // updraft cells; a separate 3-D sample only erodes their sides and
            // crowns. Reusing the channels avoids another texture read at all
            // forty ray steps on a constrained iPhone.
            float4 synopticControl = cloudNoiseTexture.sample(
              cloudNoiseSampler,
              fract(float3(
                point.x * 9.5 + 0.11,
                0.37,
                point.z * 9.5 + 0.79
              ))
            );
            float4 cellControl = float4(
              synopticControl.g,
              synopticControl.b,
              synopticControl.a,
              synopticControl.r
            );
            float upperShear = smoothstep(0.075, 0.300, point.y);
            float4 detailNoise = cloudNoiseTexture.sample(
              cloudNoiseSampler,
              fract(float3(
                (point.x - upperShear * 0.009) * 88.0 + 0.43,
                point.y * 9.5 + 0.17,
                (point.z + upperShear * 0.004) * 88.0 + 0.89
              ))
            );
            float totalSupport = smoothstep(0.13, 0.78, demoTotal);
            float rainSupport = smoothstep(0.025, 0.70, demoRain);
            float columnSupport = max(totalSupport, rainSupport * 0.88);
            float lowColumn = smoothstep(0.10, 0.86, demoLow);
            float middleColumn = smoothstep(0.16, 0.90, demoMiddle);
            float highColumn = smoothstep(0.22, 0.94, demoHigh);

            // Dense meteorological coverage describes the parent weather
            // system, not a promise that every horizontal column is opaque.
            // A broad, aperiodic mass opens large blue-sky slots even inside
            // the synthetic low, while the finer fixed control picks a much
            // smaller set of rain-fed updrafts.
            float developedColumn = max(
              lowColumn,
              max(middleColumn * 0.92, highColumn * 0.78)
            );
            float horizontalSignal = synopticControl.r * 0.48
              + synopticControl.a * 0.26
              + cellControl.r * 0.18
              + cellControl.g * 0.08;
            float horizontalOccupancy = smoothstep(
              0.58,
              0.84,
              developedColumn * 0.52
                + horizontalSignal * 0.56
                + rainSupport * 0.08
            );
            float convectiveSignal = rainSupport * 0.48
              + cellControl.g * 0.22
              + cellControl.a * 0.17
              + synopticControl.r * 0.13;
            float convectiveCell = rainSupport * smoothstep(
              0.57,
              0.82,
              convectiveSignal
            );

            // The stratiform parent stays mainly in the lower 2--6 km. Only
            // sparse rain cells grow through it. Their fixed horizontal top
            // varies from one cell to the next, so the silhouette contains
            // deep valleys, shoulders and isolated 10--13 km turrets instead
            // of one height field with uniformly sized bumps.
            float columnBase = 0.040
              + (synopticControl.b - 0.50) * 0.014
              + (cellControl.r - 0.50) * 0.008;
            float stratiformTop = 0.060
              + lowColumn * 0.018
              + middleColumn * 0.028
              + highColumn * 0.012
              + (synopticControl.a - 0.50) * 0.060
              + (cellControl.r - 0.50) * 0.028;
            stratiformTop = clamp(stratiformTop, 0.054, 0.158);
            float towerTop = stratiformTop
              + convectiveCell * (
                0.095
                  + rainSupport * 0.105
                  + cellControl.a * 0.055
              );
            towerTop = clamp(towerTop, 0.125, 0.325);
            float baseProfile = smoothstep(
              columnBase - 0.012,
              columnBase + 0.012,
              point.y
            );
            float stratiformProfile = baseProfile * (1.0 - smoothstep(
              stratiformTop - 0.028,
              stratiformTop + 0.010,
              point.y
            ));
            float towerProfile = baseProfile * (1.0 - smoothstep(
              towerTop - 0.034,
              towerTop + 0.012,
              point.y
            ));
            float stratiformEnvelope = developedColumn
              * horizontalOccupancy
              * stratiformProfile;
            float volumeSignal = detailNoise.r * 0.42
              + detailNoise.g * 0.34
              + detailNoise.b * 0.24;
            float stratiformBillow = smoothstep(
              0.31,
              0.73,
              volumeSignal + horizontalSignal * 0.08
            );
            float stratiformBody = stratiformEnvelope
              * mix(0.20, 0.84, stratiformBillow);
            float towerHeight01 = clamp(
              (point.y - columnBase) / max(towerTop - columnBase, 0.025),
              0.0,
              1.0
            );
            float towerCrossSection = smoothstep(
              mix(0.30, 0.48, towerHeight01),
              mix(0.66, 0.79, towerHeight01),
              cellControl.g * 0.46
                + detailNoise.r * 0.34
                + detailNoise.b * 0.20
                + convectiveCell * 0.08
            );
            float towerBody = convectiveCell
              * max(horizontalOccupancy, 0.34)
              * towerProfile
              * mix(0.46, 1.18, towerCrossSection);
            float connectedBody = max(stratiformBody, towerBody);

            // Anvils belong to the sparse developed cells. Keeping broad high
            // cover out of this path is what prevents another pale horizontal
            // roof while still allowing the tallest cells to spread downwind.
            float anvilSupport = convectiveCell
              * max(rainSupport, 0.48 + highColumn * 0.52);
            float anvilCenter = min(towerTop - 0.014, 0.303);
            float anvilProfile = verticalLayer(
              point.y,
              anvilCenter,
              0.016 + cellControl.a * 0.024
            );
            float anvilBreakup = smoothstep(
              0.34,
              0.73,
              synopticControl.r * 0.27
                + cellControl.r * 0.35
                + detailNoise.g * 0.38
            );
            float highCap = anvilSupport
              * anvilProfile
              * mix(0.30, 0.94, anvilBreakup);
            syntheticWeatherDensity = max(connectedBody, highCap);

            // Surround the convective core with a broken, map-locked frontal
            // deck. A lone analytic tower disappears between ray samples and
            // reads like floating dust; this lower shield gives the approach a
            // continuous storm wall while 3-D noise still opens clear slots.
            float2 systemDelta = point.xz - storm.xy;
            float systemRadius = length(systemDelta * float2(1.0, 1.12));
            float curvedFront = systemDelta.y - systemDelta.x * 0.22
              + sin(systemDelta.x * 38.0) * 0.006;
            float frontEnvelope = 1.0 - smoothstep(0.035, 0.110, systemRadius);
            float frontBand = exp(-pow((curvedFront - 0.016) / 0.026, 2.0))
              * frontEnvelope;
            float lowShield = 1.0 - smoothstep(0.018, 0.085, systemRadius);
            float synopticSupport = max(frontBand * 0.90, lowShield * 0.82);
            float macro = synopticControl.r * 0.46
              + synopticControl.a * 0.28
              + cellControl.r * 0.26;
            float coverage = smoothstep(
              0.57,
              0.83,
              synopticSupport * 0.48 + macro * 0.58
            );
            float variedBase = 0.040
              + (synopticControl.b - 0.50) * 0.016
              + (cellControl.r - 0.50) * 0.008;
            float cloudBase = smoothstep(
              variedBase - 0.008,
              variedBase + 0.009,
              point.y
            );
            float variedTop = 0.064
              + macro * 0.038
              + cellControl.g * 0.024
              + synopticSupport * 0.012;
            variedTop = clamp(variedTop, 0.062, 0.145);
            float cloudTop = 1.0 - smoothstep(
              variedTop - 0.020,
              variedTop + 0.011,
              point.y
            );
            float deckHeight01 = clamp(
              (point.y - variedBase) / max(variedTop - variedBase, 0.020),
              0.0,
              1.0
            );
            float brokenEdge = smoothstep(
              mix(0.30, 0.45, deckHeight01),
              mix(0.70, 0.79, deckHeight01),
              volumeSignal + coverage * 0.10
            );
            float deckBody = coverage
              * cloudBase
              * cloudTop
              * mix(0.18, 0.88, brokenEdge);
            float deckUpdraftCell = smoothstep(
              0.56,
              0.82,
              cellControl.g * 0.48
                + cellControl.a * 0.30
                + synopticControl.r * 0.12
                + synopticSupport * 0.10
            );
            float deckTowerTop = 0.108
              + deckUpdraftCell * 0.092
              + cellControl.a * 0.026;
            float deckTowerProfile = cloudBase * (1.0 - smoothstep(
              deckTowerTop - 0.028,
              deckTowerTop + 0.012,
              point.y
            ));
            float convectiveBody = deckUpdraftCell
              * deckTowerProfile
              * synopticSupport
              * mix(0.32, 0.92, brokenEdge);
            // This is only connective moisture around the authored storm, not
            // a second opaque roof. Keeping the stratiform part sub-dominant
            // lets the vertically developed cells own the silhouette while
            // still preventing a perfectly clear sky under every canopy
            // pixel outside the showcase core.
            syntheticDeckDensity = max(
              deckBody * 0.52,
              convectiveBody * 0.82
            );

            // Give the authored multicell storm a directional approach
            // corridor. The former radial clearing erased the whole parent
            // system for 120--290 km around the center. From regional height
            // that left only four detached analytic cells, which appeared as
            // floating dust. Preserve a dim connective storm wall at the core
            // and clear only the southwest flight path in front of it.
            float localClusterRadius = length(local.xz);
            float clusterRelief = 1.0 - smoothstep(
              0.026,
              0.070,
              localClusterRadius
            );
            float2 corridorDirection = normalize(float2(-1.0, 0.15));
            float corridorAlong = dot(local.xz, corridorDirection);
            float corridorAcross = abs(
              local.x * corridorDirection.y
                - local.z * corridorDirection.x
            );
            float approachCorridor = smoothstep(
              0.010,
              0.034,
              corridorAlong
            )
              * (1.0 - smoothstep(0.010, 0.029, corridorAcross))
              * (1.0 - smoothstep(0.105, 0.145, corridorAlong));
            float parentRetention = (1.0 - clusterRelief * 0.68)
              * (1.0 - approachCorridor * 0.84);
            syntheticWeatherDensity *= parentRetention;
            syntheticDeckDensity *= parentRetention;

            // Most of the frontal footprint does not need the expensive union
            // of tower ellipsoids. Keep the tower calculation local, but retain
            // the map-wide synthetic frame so overhead cloud survives the LOD.
            if (localClusterRadius > 0.075) {
              return max(syntheticWeatherDensity, syntheticDeckDensity)
                * cloudDomainFade(baseUV);
            }
          }
          float height01 = clamp((local.y + 0.105) / 0.325, 0.0, 1.0);
          float3 windBent = local;
          windBent.x -= height01 * height01 * 0.0042;
          windBent.z += height01 * 0.0016;
          // The standalone density diagnostic is inspected only a few dozen
          // kilometres away. The showcase starts from a regional ArcGIS
          // camera, so present the same sculpted body as an organized cluster
          // rather than a sub-pixel tower at that distance.
          // The showcase used to fall back to the broad synthetic TCDC deck,
          // so that sheet dominated the actual tower from an oblique camera.
          // Narrow the organized cells horizontally while the ArcGIS wrapper
          // applies a taller structural scale: the silhouette now grows upward
          // instead of reading as a low regional fog bank.
          // At physical ArcGIS scale the former cluster was only a small mark
          // inside a 40--100 km view. Enlarge the whole connected multicell
          // system (not its individual screen-space pixels) so each tower has
          // the same imposing scale as the reference while retaining parallax.
          // X/Z span roughly three thousand kilometres per world unit while
          // uncompressed Y spans only about forty-one kilometres.  Treating
          // the numeric axes alike made every lobe physically several times
          // wider than it was tall: the authored cumulonimbus therefore read
          // as a field of shallow discs from both above and below.  Keep the
          // showcase at its authored horizontal size and express vertical
          // growth through the lobe radii below.
          windBent.xz *= syntheticStormTower ? 1.0 : 1.65;

          // Bend the continuous body with one low-frequency 3-D field before
          // evaluating its component turrets. This changes the silhouette
          // itself (rather than painting grain over it), breaking the smooth
          // stacked-ellipsoid outline while retaining connected, fly-through
          // density. The same sample is reused below for surface erosion.
          // A fixed-height sample controls the whole vertical column. Base
          // height and broad mass must not change when the ray advances in Y;
          // doing so sliced one tower into several hovering pieces. A separate
          // true 3-D sample below remains responsible for surface billows.
          float4 analyticColumnNoise = cloudNoiseTexture.sample(
            cloudNoiseSampler,
            fract(float3(
              windBent.x * 46.0 + 0.29,
              0.61,
              windBent.z * 46.0 + 0.57
            ))
          );
          float3 analyticNoiseCoordinate = fract(float3(
            windBent.x * 106.0 + 0.17,
            windBent.y * 3.2 + 0.41,
            windBent.z * 106.0 + 0.73
          ));
          float4 analyticNoise = cloudNoiseTexture.sample(
            cloudNoiseSampler,
            analyticNoiseCoordinate
          );
          windBent += float3(
            (analyticNoise.r - 0.50) * 0.00055,
            (analyticNoise.g - 0.50) * 0.0100,
            (analyticNoise.b - 0.50) * 0.00048
          );

          float trunk = cloudEllipsoid(
            windBent,
            float3(-0.0003, -0.040, 0.0002),
            float3(0.0011, 0.045, 0.0011)
          );
          float lowerLeft = cloudEllipsoid(
            windBent,
            float3(-0.0010, -0.052, 0.0006),
            float3(0.0012, 0.038, 0.0012)
          );
          float lowerRight = cloudEllipsoid(
            windBent,
            float3(0.0011, 0.006, -0.0007),
            float3(0.0014, 0.052, 0.0013)
          );
          float middleLeft = cloudEllipsoid(
            windBent,
            float3(-0.0013, 0.062, -0.0006),
            float3(0.0015, 0.062, 0.0014)
          );
          float middleRight = cloudEllipsoid(
            windBent,
            float3(0.0014, 0.122, 0.0008),
            float3(0.0017, 0.060, 0.0016)
          );
          float crown = cloudEllipsoid(
            windBent,
            float3(0.0002, 0.174, -0.0003),
            float3(0.0019, 0.060, 0.0017)
          );
          float crownTurret = cloudEllipsoid(
            windBent,
            float3(-0.0011, 0.216, 0.0006),
            float3(0.0013, 0.046, 0.0013)
          );
          float anvilCore = cloudEllipsoid(
            windBent,
            float3(0.0006, 0.225, -0.0002),
            float3(0.0024, 0.035, 0.0020)
          );
          float anvilLeading = cloudEllipsoid(
            windBent,
            float3(0.0024, 0.218, 0.0005),
            float3(0.0022, 0.032, 0.0017)
          );
          float anvilBack = cloudEllipsoid(
            windBent,
            float3(-0.0019, 0.205, -0.0008),
            float3(0.0019, 0.038, 0.0016)
          );
          float multicellBridge = syntheticStormTower
            ? cloudEllipsoid(
                windBent,
                float3(-0.0002, 0.072, 0.0001),
                float3(0.0024, 0.092, 0.0022)
              )
            : -1.0;
          float feederBodyA = -1.0;
          float feederBodyB = -1.0;
          float feederBodyC = -1.0;
          float feederBodyD = -1.0;
          if (syntheticStormTower) {
            // Differently sized, offset updrafts turn the diagnostic tower
            // into an asymmetric multicell storm. Every feeder is a connected
            // base-to-crown body, but their tops do not share a level. This is
            // the large-scale cauliflower silhouette visible in the reference
            // flight, not a repeated row of equal cotton-ball sprites.
            float3 feederA = windBent - float3(-0.0017, -0.018, 0.0012);
            feederBodyA = cloudSmoothUnion(
              cloudEllipsoid(
                feederA,
                float3(0.0, -0.030, 0.0),
                float3(0.0011, 0.040, 0.0011)
              ),
              cloudEllipsoid(
                feederA,
                float3(0.0005, 0.086, -0.0004),
                float3(0.0017, 0.068, 0.0016)
              ),
              0.20
            );
            float3 feederB = windBent - float3(0.0019, -0.035, -0.0014);
            feederBodyB = cloudSmoothUnion(
              cloudEllipsoid(
                feederB,
                float3(0.0, -0.045, 0.0),
                float3(0.0010, 0.035, 0.0010)
              ),
              cloudEllipsoid(
                feederB,
                float3(-0.0005, 0.048, 0.0005),
                float3(0.0015, 0.065, 0.0014)
              ),
              0.18
            );
            float3 feederC = windBent - float3(-0.0031, -0.028, -0.0018);
            feederBodyC = cloudSmoothUnion(
              cloudEllipsoid(
                feederC,
                float3(0.0, -0.044, 0.0),
                float3(0.0011, 0.038, 0.0011)
              ),
              cloudSmoothUnion(
                cloudEllipsoid(
                  feederC,
                  float3(0.0007, 0.060, -0.0006),
                  float3(0.0017, 0.070, 0.0016)
                ),
                cloudEllipsoid(
                  feederC,
                  float3(-0.0009, 0.158, 0.0008),
                  float3(0.0014, 0.065, 0.0013)
                ),
                0.16
              ),
              0.18
            );
            float3 feederD = windBent - float3(0.0033, -0.010, 0.0019);
            feederBodyD = cloudSmoothUnion(
              cloudEllipsoid(
                feederD,
                float3(0.0, -0.050, 0.0),
                float3(0.0011, 0.040, 0.0011)
              ),
              cloudSmoothUnion(
                cloudEllipsoid(
                  feederD,
                  float3(-0.0006, 0.052, 0.0004),
                  float3(0.0017, 0.068, 0.0016)
                ),
                cloudEllipsoid(
                  feederD,
                  float3(0.0008, 0.142, -0.0008),
                  float3(0.0014, 0.055, 0.0013)
                ),
                0.17
              ),
              0.18
            );
          }
          float analyticBody = cloudSmoothUnion(trunk, lowerLeft, 0.20);
          analyticBody = cloudSmoothUnion(analyticBody, lowerRight, 0.19);
          analyticBody = cloudSmoothUnion(analyticBody, middleLeft, 0.18);
          analyticBody = cloudSmoothUnion(analyticBody, middleRight, 0.18);
          analyticBody = cloudSmoothUnion(analyticBody, crown, 0.17);
          analyticBody = cloudSmoothUnion(analyticBody, crownTurret, 0.15);
          analyticBody = cloudSmoothUnion(analyticBody, anvilCore, 0.14);
          analyticBody = cloudSmoothUnion(analyticBody, anvilLeading, 0.13);
          analyticBody = cloudSmoothUnion(analyticBody, anvilBack, 0.13);
          analyticBody = cloudSmoothUnion(analyticBody, multicellBridge, 0.20);
          analyticBody = cloudSmoothUnion(analyticBody, feederBodyA, 0.20);
          analyticBody = cloudSmoothUnion(analyticBody, feederBodyB, 0.19);
          analyticBody = cloudSmoothUnion(analyticBody, feederBodyC, 0.18);
          analyticBody = cloudSmoothUnion(analyticBody, feederBodyD, 0.18);
          float analyticMacro = analyticNoise.r;
          float analyticBillow = analyticNoise.g;
          float analyticFine = analyticNoise.b;
          // Erode only the vicinity of the connected analytic body. The old
          // expression evaluated to one even far outside every ellipsoid, so
          // positive noise created density throughout the whole local AABB;
          // from an oblique camera that read as a giant dark rectangular
          // cloud deck. Clear air must stay exactly clear.
          float exteriorSupport = smoothstep(-0.30, -0.045, analyticBody);
          float surfaceInfluence = exteriorSupport
            * (1.0 - smoothstep(0.08, 0.58, analyticBody));
          analyticBody += surfaceInfluence * (
            (analyticMacro - 0.48) * 0.34
              + (analyticBillow - 0.48) * 0.24
              + (analyticFine - 0.50) * 0.06
          );
          // A broad density ramp made each authored turret dissolve into fog
          // before its silhouette could be read. Keep a soft volumetric edge,
          // but let the connected inner body become optically solid quickly.
          float analyticDensity = smoothstep(-0.045, 0.025, analyticBody);
          float cauliflowerCells = smoothstep(
            0.26,
            0.67,
            analyticMacro * 0.56 + analyticBillow * 0.31 + analyticFine * 0.13
          );
          // Preserve a readable dark cloud base. The ellipsoid union extends
          // downward to keep every updraft connected, but density must not
          // fill the clear approach layer all the way to the sea surface.
          // The button-owned camera path now remains stable below 2 km, so the
          // showcase can use a realistic warm-season convective base again.
          // Keep a macro-noise offset: its roughly 1.5--2.1 km variation puts
          // the low flight beside the developing wall instead of below a
          // perfectly level card.
          float analyticBaseHeight = 0.026
            + (analyticColumnNoise.r - 0.50) * 0.012
            + (analyticColumnNoise.g - 0.50) * 0.006;
          float analyticBase = smoothstep(
            analyticBaseHeight - 0.014,
            analyticBaseHeight + 0.016,
            point.y
          );
          float analyticResult = analyticDensity
            * analyticBase
            * mix(0.82, 1.0, cauliflowerCells);
          // -1 remains the isolated density diagnostic. The explicitly
          // labelled Build Week mode is also spatially isolated: falling back
          // to its broad synthetic model deck outside the towers produced the
          // large flat slab and hard appear/disappear transition seen on the
          // physical device. Its globe-scale silhouette is already supplied
          // by ArcGIS's georeferenced canopy during the distant LOD.
          if (syntheticStormTower) {
            // Orbit-to-regional coverage is supplied by the satellite-style
            // ArcGIS canopy. Reintroducing the model/deck fields here put a
            // horizontal roof in front of the authored tower and made it
            // disappear when the LOD changed. At flight range render only the
            // connected, genuinely volumetric multicell body.
            return analyticResult * cloudDomainFade(baseUV);
          }
          if (isolatedDensityDiagnostic) {
            return analyticResult;
          }
        }
        float low = lowTexture.sample(linearSampler, uv).r;
        float middle = middleTexture.sample(linearSampler, uv).r;
        float high = highTexture.sample(linearSampler, uv).r;
        float total = totalTexture.sample(linearSampler, uv).r;
        float rain = rainTexture.sample(linearSampler, uv).r;
        // GFS cloud cover is a fractional grid-cell coverage, not optical
        // density. Feeding it directly into the volume turns widespread
        // 50-70% cover into an opaque basin-wide sheet. Preserve organized
        // dense cloud while opening holes through marginal coverage.
        float lowCoverage = pow(smoothstep(0.18, 0.90, low), 1.18);
        float middleCoverage = pow(smoothstep(0.28, 0.93, middle), 1.28);
        float highCoverage = pow(smoothstep(0.44, 0.98, high), 1.42);
        float totalCoverage = pow(smoothstep(0.24, 0.92, total), 1.18);
        // TCDC is the common horizontal cloud-area definition for both
        // renderers. Layer fields determine vertical structure, not whether a
        // column exists; using max(low/middle/high) made Metal disagree with
        // the RealityKit canopy for the same forecast frame.
        float rawColumnCoverage = total;
        // A fixed pseudo-random threshold pinned clouds to the same columns
        // even when adjacent GFS frames changed. Let the decoded fractional
        // coverage control the column continuously; 3-D noise only shapes it.
        float fractionalColumnMask = pow(
          smoothstep(0.12, 0.82, rawColumnCoverage),
          0.88
        );
        float infrared = infraredTexture.sample(linearSampler, baseUV).r;
        float infraredCloud = pow(smoothstep(0.06, 0.88, infrared), 0.82);
        if (horizontalDetailScale > 1.15) {
          // ArcGIS uses a physically thin lower atmosphere. Keep its density
          // construction separate from the vertically exaggerated standalone
          // renderer: the meteorological fields select cloud type/location,
          // while isotropic 3-D noise only sculpts each selected body.
          float observationAmount = clamp(infraredGuidance, 0.0, 1.0);
          // For the live frame, satellite structure replaces the model's
          // broad TCDC footprint instead of being max-composited over it.
          // Max-compositing filled otherwise clear Hokkaido air with a pale
          // model fog even though Himawari showed a localised cloud system.
          // Break up the source-grid footprint in map-fixed space.  The
          // meteorological field still decides where cloud may exist; this
          // low-frequency perturbation only prevents a 0.25 degree IR cell
          // from surviving as a rectangle after the visibility threshold.
          // Establish one broad, map-registered weather body before adding
          // surface billows.  The previous 220x billow threshold produced a
          // field of similarly sized gray dots which looked like dust when
          // the low-resolution atmosphere pass was enlarged over ArcGIS.
          float arcGISShapeScale = sqrt(horizontalDetailScale);
          float3 shapeNoiseCoordinate = fract(float3(
            point.x * 22.0 * arcGISShapeScale + 0.17,
            point.y * 2.8 + 0.41,
            point.z * 22.0 * arcGISShapeScale + 0.73
          ));
          float4 volumeShapeNoise = cloudNoiseTexture.sample(
            cloudNoiseSampler,
            shapeNoiseCoordinate
          );
          float maskBreakup = volumeShapeNoise.r * 0.72
            + volumeShapeNoise.a * 0.28;
          float observedSignal = clamp(
            infrared + (maskBreakup - 0.5) * 0.11,
            0.0,
            1.0
          );
          float observedCanopy = pow(smoothstep(0.12, 0.86, observedSignal), 0.94);
          float satelliteCoverage = observedCanopy * observationAmount;
          float modelCanopy = clamp(
            totalCoverage + (maskBreakup - 0.5) * 0.075,
            0.0,
            1.0
          );
          float meteorologicalCoverage = mix(
            modelCanopy,
            observedCanopy,
            observationAmount
          );
          // The widened rain texture is a useful moisture envelope for the
          // connected deck, but it is far too broad to define a convective
          // shaft. Anchor vertical growth to the original 1 km JMA core and
          // retain only a faint contribution from its expanded surroundings.
          float surfaceRain = surfaceRainTexture.sample(
            linearSampler,
            baseUV
          ).r;
          float rainTowerSignal = max(surfaceRain, rain * 0.34)
            + (maskBreakup - 0.5) * 0.12;
          float rainTower = smoothstep(0.025, 0.62, rainTowerSignal);
          if (meteorologicalCoverage < 0.012 && rainTower < 0.010) {
            return 0.0;
          }
          // A constant vertical profile makes a satellite cloud field look
          // like a perfectly level slab from flight altitude. Keep this warp
          // fixed in map space so the cloud base undulates without swimming
          // when the camera moves.
          float layerHeightNoise = volumeShapeNoise.a * 0.74
            + volumeShapeNoise.r * 0.26;
          float stratiformAltitude = point.y
            + (layerHeightNoise - 0.5) * 0.048;

          float stratiformProfile = max(
            lowCoverage * verticalLayer(stratiformAltitude, 0.062, 0.050),
            middleCoverage * verticalLayer(stratiformAltitude, 0.135, 0.060)
          );
          stratiformProfile = max(
            stratiformProfile,
            highCoverage * verticalLayer(stratiformAltitude, 0.220, 0.046) * 0.64
          );
          // IR supplies cloud-top tendency, but it must not turn every cold
          // satellite sheet into a 13 km-deep body. Only JMA rain cores use
          // the tower path to reach the 14 km cumulonimbus ceiling.
          float satelliteCenter = mix(0.092, 0.190, observedCanopy);
          float satelliteRadius = mix(0.035, 0.054, observedCanopy);
          // Reuse the two map-fixed noises already paid for above to vary the
          // cloud top at two horizontal scales. The base remains broadly
          // connected, while dense satellite columns rise into irregular
          // shoulders instead of forming one level translucent blanket.
          float canopyBillow = clamp(
            maskBreakup * 0.58 + layerHeightNoise * 0.42,
            0.0,
            1.0
          );
          float canopyLift = (canopyBillow - 0.5)
            * 0.072
            * smoothstep(0.14, 0.78, observedCanopy);
          float canopyRadius = satelliteRadius
            * mix(0.76, 1.34, canopyBillow);
          stratiformProfile = mix(
            stratiformProfile,
            satelliteCoverage * verticalLayer(
              stratiformAltitude - canopyLift,
              satelliteCenter,
              canopyRadius
            ),
            observationAmount
          );

          float systemNoise = volumeShapeNoise.r;
          float bodyNoise = volumeShapeNoise.g;
          float fineNoise = volumeShapeNoise.b;
          // Treat the satellite/model field as the cloud's connected parent
          // mass. Earlier revisions thresholded the 3-D noise itself; that
          // turned a broad Hokkaido weather system into a collection of hard
          // spherical islands which read as giant cotton balls in flight.
          // Noise now erodes only the edge of marginal coverage and modulates
          // the interior, while dense observed cloud retains a continuous
          // volume that the camera can actually enter.
          float coverageMass = pow(
            smoothstep(0.025, 0.88, meteorologicalCoverage),
            0.82
          );
          // Coverage plus a broad displacement defines the solid parent
          // cloud. Mid/fine noise can shade its skin, but cannot punch the
          // whole body into hundreds of disconnected particles.
          float broadMassSignal = coverageMass
            + (systemNoise - 0.5) * mix(0.46, 0.16, coverageMass)
            + (bodyNoise - 0.5) * 0.085;
          float joinedDeck = smoothstep(0.105, 0.39, broadMassSignal);
          float connectedDeckCore = smoothstep(
            0.30,
            0.78,
            coverageMass
          ) * mix(0.78, 1.0, systemNoise);
          joinedDeck = max(joinedDeck, connectedDeckCore);
          float deckInterior = mix(
            0.82,
            1.08,
            bodyNoise * 0.76 + fineNoise * 0.24
          );
          float deckDensity = stratiformProfile
            * coverageMass
            * joinedDeck
            * deckInterior
            * 0.88;

          // A narrow precipitation footprint becomes a vertical cellular
          // tower rather than lowering the threshold of the whole cloud deck.
          float towerTop = 0.155 + rainTower * 0.185;
          float3 towerNoiseCoordinate = fract(float3(
            point.x * 55.0 * horizontalDetailScale + 0.61,
            point.y * 5.8 + 0.23,
            point.z * 55.0 * horizontalDetailScale + 0.89
          ));
          float4 towerVolumeNoise = cloudNoiseTexture.sample(
            cloudNoiseSampler,
            towerNoiseCoordinate
          );
          float towerHeightNoise = towerVolumeNoise.r;
          float turretHeightNoise = towerVolumeNoise.a;
          float localTowerTop = towerTop
            * mix(0.70, 1.0, towerHeightNoise)
            + (turretHeightNoise - 0.5) * 0.024 * rainTower;
          float towerProfile = smoothstep(0.018, 0.055, point.y)
            * (1.0 - smoothstep(
              localTowerTop - 0.030,
              localTowerTop + 0.014,
              point.y
            ));
          float towerNoise = towerVolumeNoise.g;
          float turretNoise = towerVolumeNoise.b;
          // Keep the precipitation footprint vertically coherent. A hard
          // noise threshold at every height cut the column into detached
          // mushrooms. The lower body is now continuous, with progressively
          // stronger erosion toward the turret region so a rain core grows
          // into a cauliflower crown instead of a stack of opaque spheres.
          float towerUpperAmount = smoothstep(0.145, 0.295, point.y);
          // Let the low-frequency channel establish a few coherent cells,
          // then use the medium channel to scallop their outline. Driving the
          // threshold from medium noise alone produced dozens of similarly
          // sized dusty blobs when the camera approached the rain core.
          float towerCellSignal = towerHeightNoise * 0.64
            + towerNoise * 0.36;
          float towerEdge = smoothstep(
            mix(0.23, 0.38, towerUpperAmount),
            mix(0.70, 0.76, towerUpperAmount),
            towerCellSignal + rainTower * 0.09
          );
          float towerContinuity = mix(
            // A coherent rain-fed base transitions into deeply eroded
            // turrets. The anvil above reconnects those lobes, so the upper
            // body can open without returning to detached dust particles.
            mix(0.50, 0.09, towerUpperAmount),
            1.0,
            towerEdge
          );
          float towerBody = towerContinuity
            * mix(0.72, 1.08, smoothstep(0.24, 0.76, turretNoise));
          float rainCore = pow(rainTower, 1.28);
          float towerDensity = rainCore
            * towerProfile
            * towerBody
            * 1.72;

          float anvilProfile = verticalLayer(point.y, 0.307, 0.030);
          float anvilSignal = systemNoise * 0.42 + bodyNoise * 0.58;
          float anvilEdge = smoothstep(0.42, 0.70, anvilSignal);
          float anvilBody = mix(0.38, 1.0, anvilEdge)
            * mix(0.76, 1.06, fineNoise);
          // The rain core should stay narrow, while its glaciated crown may
          // spread through the surrounding moist envelope. This gives strong
          // cells a recognisable trunk-and-anvil silhouette without turning
          // every expanded rain pixel into another full-height column.
          float rainEnvelope = smoothstep(0.08, 0.70, rain);
          float anvilSupport = max(rainTower, rainEnvelope * 0.72);
          float anvilDensity = smoothstep(0.46, 0.86, anvilSupport)
            * anvilProfile
            * anvilBody
            * 0.94;

          // Stratiform systems should read as a broad but translucent deck;
          // local rain cells remain fully volumetric through the separate
          // tower path below instead of turning the whole system opaque.
          // Preserve the continuous parent mass without letting low-density
          // samples accumulate into a uniform gray veil. Opacity remains a
          // smooth function of density, so approaching the deck reveals more
          // detail instead of magnifying a binary occupancy mask.
          float deckVisible = smoothstep(0.060, 0.55, deckDensity) * 0.80;
          deckVisible *= mix(1.0, 0.46, rainTower);
          float convectiveVisible = smoothstep(
            0.045,
            0.72,
            max(towerDensity, anvilDensity)
          );
          float visibleDensity = max(deckVisible, convectiveVisible);
          float edgeFade = cloudDomainFade(uv);
          float verticalEdgeFade = smoothstep(0.010, 0.030, point.y)
            * (1.0 - smoothstep(0.305, 0.339, point.y));
          return visibleDensity * edgeFade * verticalEdgeFade;
        }
        float density;
        if (layerMode > 0.5) {
          density = totalCoverage * verticalLayer(point.y, 0.118, 0.098);
          density += highCoverage * verticalLayer(point.y, 0.218, 0.066) * 0.18;
        } else {
          density = lowCoverage * verticalLayer(point.y, 0.064, 0.042);
          density += middleCoverage * verticalLayer(point.y, 0.138, 0.045) * 0.72;
          // Preserve broad high-only cloud as a thin veil. The former 0.34
          // coefficient erased too much of the same high cloud that RealityKit
          // must render translucently rather than as an opaque canopy.
          density += highCoverage * verticalLayer(point.y, 0.218, 0.040) * 0.42;
        }
        float stormEyeClear = 1.0;
        float deepAscent = 0.0;
        float deepMoisture = 0.0;
        // Deep towers require a vertically coherent cloud column. Strong
        // low-level ascent or snow alone must stay a shallow cloud street.
        // Reuse the decoded layer cover so this adds no texture sampling.
        float deepLayerSupport = smoothstep(
          0.16,
          0.70,
          min(middleCoverage, highCoverage)
        );
        if (verticalGuidance > 0.5) {
          float3 guidance700 = vertical700Texture.sample(linearSampler, uv).rgb;
          float3 guidance500 = vertical500Texture.sample(linearSampler, uv).rgb;
          float3 guidance300 = vertical300Texture.sample(linearSampler, uv).rgb;
          float weight700 = verticalLayer(point.y, 0.075, 0.075);
          float weight500 = verticalLayer(point.y, 0.155, 0.072);
          float weight300 = verticalLayer(point.y, 0.245, 0.066);
          float weightTotal = max(weight700 + weight500 + weight300, 0.001);
          float humidity = (
            guidance700.r * weight700
              + guidance500.r * weight500
              + guidance300.r * weight300
          ) / weightTotal;
          float ascent = (
            guidance700.g * weight700
              + guidance500.g * weight500
              + guidance300.g * weight300
          ) / weightTotal;
          float pressureCloud = (
            guidance700.b * weight700
              + guidance500.b * weight500
              + guidance300.b * weight300
          ) / weightTotal;
          float moistSupport = smoothstep(0.48, 0.94, humidity);
          float guidedDensity = density * (0.58 + moistSupport * 0.64);
          float layerCloudSupport = max(lowCoverage, max(middleCoverage, highCoverage));
          float pressureCloudSupport = smoothstep(0.08, 0.72, pressureCloud);
          float columnSupport = layerCloudSupport * (0.28 + pressureCloudSupport * 0.72);
          deepAscent = max(guidance700.g, max(guidance500.g, guidance300.g));
          deepMoisture = max(guidance700.r, max(guidance500.r, guidance300.r));
          float towerTop = 0.145 + deepAscent * 0.145;
          float towerRadius = 0.045 + deepAscent * 0.070;
          float tower = verticalLayer(point.y, towerTop, towerRadius)
            * deepAscent
            * smoothstep(0.52, 0.92, deepMoisture)
            * deepLayerSupport;
          float anvil = verticalLayer(point.y, 0.270, 0.047)
            * smoothstep(0.26, 0.82, guidance500.g)
            * smoothstep(0.48, 0.90, guidance300.r);
          // RH and ascent describe a favourable environment, not cloud itself.
          // Never let them manufacture a basin-wide wall outside model cloud.
          float guidedLayerCenter = mix(0.105, 0.165, deepLayerSupport);
          float guidedLayerRadius = mix(0.060, 0.100, deepLayerSupport);
          guidedDensity += ascent * moistSupport * columnSupport
            * verticalLayer(point.y, guidedLayerCenter, guidedLayerRadius) * 0.075;
          guidedDensity += tower * columnSupport * 0.14
            + anvil * columnSupport * (0.10 + highCoverage * 0.08);
          guidedDensity += pressureCloudSupport * highCoverage
            * verticalLayer(point.y, 0.235, 0.066) * 0.09;
          density = max(mix(density, guidedDensity, 0.86), 0.0);
        }

        // Vertical development is a local exception, not the default shape.
        // Strong rain and deep ascent are the only signals allowed to raise
        // a tower above the broad low/middle/high cloud layers.
        float rainCore = smoothstep(0.035, 0.62, rain);
        // Heavy observed precipitation is itself evidence of a deep cloud
        // column. Requiring the coarser GFS TCDC cell as a second gate erased
        // narrow JMA cumulonimbus cells between model grid points.
        float rainConvection = rainCore
          * mix(0.68, 1.0, max(deepLayerSupport, totalCoverage));
        float guidedConvection = deepAscent
          * smoothstep(0.54, 0.92, deepMoisture)
          * max(totalCoverage, lowCoverage)
          * smoothstep(0.025, 0.26, rain)
          * mix(0.16, 1.0, deepLayerSupport);
        float convectiveSupport = clamp(max(rainConvection, guidedConvection), 0.0, 1.0);
        float convectiveTop = 0.145 + convectiveSupport * 0.120;
        float convectiveRadius = 0.040 + convectiveSupport * 0.055;
        float convectiveVerticalProfile = verticalLayer(
          point.y,
          convectiveTop,
          convectiveRadius
        );
        // Keep a small amount in the broad model body so neighbouring anvils
        // can connect.  The visually dominant tower is added again below only
        // after it has passed a genuinely three-dimensional cellular mask.
        density += convectiveVerticalProfile * convectiveSupport * 0.10;

        // Warp the procedural shape in X/Z while keeping the meteorological
        // UV fixed. The low-frequency component joins neighbouring cells into
        // horizontal masses; higher-frequency noise only erodes their edges.
        // Keep the broad footprint nearly two-dimensional, like a weather
        // system seen from an aircraft, then let smaller 3-D billows sculpt
        // its top and edge. A low-frequency Y term here split one cloud deck
        // into a row of soft vertical capsules when viewed near the base.
        float broadDetailScale = sqrt(horizontalDetailScale);
        float3 warpCoordinate = float3(
          point.x * 3.2 * broadDetailScale,
          3.4 + point.y * 2.5,
          point.z * 3.2 * broadDetailScale
        );
        float2 warp = float2(
          cloudFBM(warpCoordinate + float3(2.1, 4.7, 9.3)),
          cloudValueNoise(warpCoordinate + float3(8.4, 1.9, 3.2))
        ) - 0.5;
        float localWarpDistance = 0.020 / max(horizontalDetailScale, 1.0);
        float3 shapedPoint = float3(
          point.x + warp.x * localWarpDistance,
          point.y,
          point.z + warp.y * localWarpDistance
        );
        float macroNoise = cloudFBM(float3(
          shapedPoint.x * 5.4 * broadDetailScale,
          2.8 + shapedPoint.y * 2.0,
          shapedPoint.z * 5.4 * broadDetailScale
        ));
        float billowNoise = cloudBillowNoise(float3(
          shapedPoint.x * 78.0 * horizontalDetailScale + 2.7,
          shapedPoint.y * 9.0 + 5.1,
          shapedPoint.z * 78.0 * horizontalDetailScale - 1.8
        ));
        float detailNoise = cloudValueNoise(float3(
          shapedPoint.x * 210.0 * horizontalDetailScale + 4.7,
          shapedPoint.y * 28.0,
          shapedPoint.z * 210.0 * horizontalDetailScale - 7.1
        ));
        float sourceCoverage = max(
          max(totalCoverage, max(lowCoverage, max(middleCoverage, highCoverage))),
          max(
            infraredCloud * clamp(infraredGuidance, 0.0, 1.0),
            rainConvection * 0.92
          )
        );
        float massThreshold = mix(
          0.68,
          0.30,
          clamp(sourceCoverage + convectiveSupport * 0.16, 0.0, 1.0)
        );
        float horizontalMass = smoothstep(
          massThreshold - 0.10,
          massThreshold + 0.12,
          macroNoise
        );
        // Coverage decides how many cells survive, never the shape of every
        // vertical column.  Even a 100% grid cell therefore remains a joined
        // field of 3-D billows instead of an opaque horizontal slab.
        float puffThreshold = mix(0.62, 0.50, clamp(sourceCoverage, 0.0, 1.0));
        float billowShape = smoothstep(
          puffThreshold - 0.10,
          puffThreshold + 0.11,
          billowNoise + macroNoise * 0.06
        );
        float detailShape = smoothstep(
          0.40,
          0.70,
          detailNoise + sourceCoverage * 0.035
        );
        float joinedPuffs = billowShape
          * mix(0.38, 1.0, detailShape)
          * mix(0.58, 1.0, horizontalMass);

        float stratiformDensity = density
          * fractionalColumnMask
          * joinedPuffs
          * 1.58;

        // Strong, moist rain cells receive their own narrower three-dimensional
        // body.  Rain and ascent still choose where a cumulonimbus may exist;
        // procedural noise only breaks that observed footprint into turrets.
        float convectiveBillow = cloudBillowNoise(float3(
          shapedPoint.x * 136.0 * horizontalDetailScale + 19.3,
          shapedPoint.y * 6.5 + 3.7,
          shapedPoint.z * 136.0 * horizontalDetailScale - 11.8
        ));
        float convectiveDetail = cloudValueNoise(float3(
          shapedPoint.x * 310.0 * horizontalDetailScale - 6.4,
          shapedPoint.y * 20.0 + 8.2,
          shapedPoint.z * 310.0 * horizontalDetailScale + 14.6
        ));
        float convectiveCell = smoothstep(
          0.49,
          0.71,
          convectiveBillow
            + convectiveSupport * 0.10
            + sourceCoverage * 0.025
        ) * mix(0.46, 1.0, smoothstep(0.36, 0.72, convectiveDetail));
        float precipitationColumnMask = max(
          fractionalColumnMask,
          smoothstep(0.018, 0.42, rain)
        );
        float convectiveDensity = convectiveVerticalProfile
          * convectiveSupport
          * precipitationColumnMask
          * convectiveCell
          * 1.20;
        float anvilProfile = verticalLayer(point.y, 0.285, 0.036)
          * smoothstep(0.48, 0.88, convectiveSupport);
        float anvilSpread = smoothstep(
          0.43,
          0.67,
          billowNoise + rainConvection * 0.10
        ) * mix(0.52, 1.0, detailShape);
        convectiveDensity += anvilProfile
          * precipitationColumnMask
          * anvilSpread
          * 0.78;
        density = max(stratiformDensity, convectiveDensity);
        float signedDetail = detailNoise * 2.0 - 1.0;
        float modelBody = smoothstep(0.055, 0.44, density + signedDetail * 0.07)
          * smoothstep(0.014, 0.15, density);
        float visibleBody = modelBody;
        if (infraredGuidance > 0.001) {
          float infraredVertical = verticalLayer(point.y, 0.138, 0.100);
          float infraredTextureDetail = mix(0.72, 1.06, horizontalMass)
            * joinedPuffs;
          float observedDensity = infraredCloud
            * infraredVertical
            * infraredTextureDetail
            * 1.52;
          observedDensity = max(observedDensity, convectiveDensity);
          float observedBody = smoothstep(
            0.11,
            0.58,
            observedDensity + signedDetail * 0.12
          ) * smoothstep(0.030, 0.23, observedDensity);
          // Blend after each source has passed its nonlinear visibility curve.
          // This prevents broad regions from popping on at +9/+12 hours.
          visibleBody = mix(modelBody, observedBody, clamp(infraredGuidance, 0.0, 1.0));
        }
        // The cyclone marker is informational only. Cloud density must come
        // from Himawari at +0h or from the selected forecast frame thereafter;
        // adding a fixed analytic vortex made the same cloud mass wander for days.
        // A noisy ten-percent transition hides the rectangular data domain.
        // The tiny hard guard still guarantees zero alpha at the exact edge.
        float edgeFade = cloudDomainFade(uv);
        // Fade before the ray-march box ceiling. A hard 0.34 cutoff leaves a
        // flat white lid which reads as a cylinder when the camera approaches.
        float verticalEdgeFade = smoothstep(0.010, 0.032, point.y)
          * (1.0 - smoothstep(0.285, 0.338, point.y));
        return visibleBody * edgeFade * verticalEdgeFade * stormEyeClear;
      }

      fragment float4 regional_volume_fragment(
        VertexOut in [[stage_in]],
        constant Uniforms &uniforms [[buffer(0)]],
        texture2d<float> lowTexture [[texture(0)]],
        texture2d<float> middleTexture [[texture(1)]],
        texture2d<float> highTexture [[texture(2)]],
        texture2d<float> rainTexture [[texture(3)]],
        texture2d<float> mapTexture [[texture(4)]],
        texture2d<float> vertical700Texture [[texture(5)]],
        texture2d<float> vertical500Texture [[texture(6)]],
        texture2d<float> vertical300Texture [[texture(7)]],
        texture2d<float> infraredTexture [[texture(8)]],
        texture2d<float> totalTexture [[texture(9)]],
        texture2d<float> surfaceRainTexture [[texture(10)]],
        texture3d<float> cloudNoiseTexture [[texture(11)]],
        sampler linearSampler [[sampler(0)]],
        sampler cloudNoiseSampler [[sampler(1)]]) {
        float2 resolution = uniforms.resolutionAndPlane.xy;
        float2 plane = uniforms.resolutionAndPlane.zw;
        float3 origin = uniforms.cameraPositionAndFov.xyz;
        float fov = uniforms.cameraPositionAndFov.w;
        float3 forward = uniforms.cameraForwardAndMode.xyz;
        float3 right = uniforms.cameraRightAndClouds.xyz;
        float3 up = uniforms.cameraUpAndRain.xyz;
        float2 screen = in.uv * 2.0 - 1.0;
        screen.x *= resolution.x / max(resolution.y, 1.0);
        float3 direction = normalize(forward + right * screen.x * fov + up * screen.y * fov);
        bool atmosphereOverlay = uniforms.verticalParameters.w > 0.5;

        float3 background = float3(0.035, 0.090, 0.165)
          + max(direction.y, 0.0) * float3(0.055, 0.080, 0.110);
        float3 result = atmosphereOverlay ? float3(0.0) : background;
        float mapDistance = 1e5;
        float3 groundMapPoint = float3(0.0);
        float2 groundUV = float2(-1.0);
        bool hitsGround = false;
        if (direction.y < -0.0001) {
          mapDistance = -origin.y / direction.y;
          float3 mapPoint = origin + direction * mapDistance;
          float2 mapUV = float2(mapPoint.x / plane.x + 0.5, mapPoint.z / plane.y + 0.5);
          hitsGround = mapDistance > 0.0
            && all(mapUV >= 0.0)
            && all(mapUV <= 1.0);
          groundMapPoint = mapPoint;
          groundUV = mapUV;
          if (!atmosphereOverlay
              && hitsGround) {
            float3 mapColor = mapTexture.sample(linearSampler, mapUV).rgb;
            float mapLuma = dot(mapColor, float3(0.2126, 0.7152, 0.0722));
            mapColor = clamp((mapColor - 0.5) * 1.18 + 0.5, 0.0, 1.0);
            mapColor = mix(float3(mapLuma), mapColor, 1.16);
            mapColor *= float3(0.96, 0.99, 1.04);
            float rain = surfaceRainTexture.sample(linearSampler, mapUV).r
              * uniforms.cameraUpAndRain.w;
            mapColor = mix(mapColor, float3(0.02, 0.42, 0.86), smoothstep(0.08, 0.82, rain) * 0.68);
            if (uniforms.stormParameters.w > 0.5
                && uniforms.stormParameters.w < 3.5) {
              float2 stormUV = float2(
                uniforms.stormParameters.x / plane.x + 0.5,
                uniforms.stormParameters.y / plane.y + 0.5
              );
              float markerDistance = length((mapUV - stormUV) * float2(plane.x / plane.y, 1.0));
              float ring = 1.0 - smoothstep(0.003, 0.006, abs(markerDistance - 0.030));
              float centerBeacon = smoothstep(0.004, 0.001, markerDistance);
              float marker = max(ring, centerBeacon);
              mapColor = mix(mapColor, float3(1.0, 0.70, 0.12), marker * 0.88);

              if (uniforms.cloudParameters.z > 0.5) {
                float3 debugPoint = float3(mapPoint.x, 0.17, mapPoint.z);
                float4 debugShape = stormShape(debugPoint, uniforms.stormParameters);
                float3 debugColor = debugShape.x * float3(1.0, 0.12, 0.10)
                  + debugShape.y * float3(0.15, 1.0, 0.18)
                  + debugShape.z * float3(0.10, 0.32, 1.0);
                float debugAmount = clamp(
                  max(debugShape.x, max(debugShape.y, debugShape.z)) * 0.88,
                  0.0,
                  0.88
                );
                mapColor = mix(mapColor, debugColor, debugAmount);
              }
            }
            result = mapColor;
          }
        }

        if (uniforms.cloudParameters.z > 0.5) {
          return atmosphereOverlay ? float4(0.0) : float4(result, 1.0);
        }

        if (uniforms.cameraRightAndClouds.w < 0.5) {
          return atmosphereOverlay ? float4(0.0) : float4(result, 1.0);
        }

        float verticalScale = max(uniforms.verticalParameters.x, 1.0);
        float cameraVerticalCompression = clamp(uniforms.verticalParameters.z, 0.008, 1.0);
        // Leave transparent traversal space above the 0.34 density ceiling.
        // Starting the ray exactly on that ceiling exposed a straight box edge
        // when the ArcGIS camera flew near a 13 km cumulonimbus top.
        float volumeCeiling = 0.40 * cameraVerticalCompression * verticalScale;
        float volumeFloor = cameraVerticalCompression < 0.08
          ? 0.010 * cameraVerticalCompression * verticalScale
          : 0.010;
        float2 hit = boxIntersection(
          origin,
          direction,
          float3(-plane.x * 0.5, volumeFloor, -plane.y * 0.5),
          float3(
            plane.x * 0.5,
            volumeCeiling,
            plane.y * 0.5
          )
        );
        float start = max(hit.x, 0.0);
        float finish = min(hit.y, mapDistance);
        bool syntheticStormTower = uniforms.stormParameters.w > 3.5
          && uniforms.stormParameters.w < 4.5;
        if (syntheticStormTower) {
          // Spend every showcase sample inside the authored storm rather than
          // across the full regional visibility corridor. The physically
          // round lobes now occupy a roughly 70 km box including clear entry
          // space, so each step remains near two kilometres instead of turning
          // one turret into a few dusty hits.
          float2 authoredStormHit = boxIntersection(
            origin,
            direction,
            float3(
              uniforms.stormParameters.x - 0.012,
              volumeFloor,
              uniforms.stormParameters.y - 0.012
            ),
            float3(
              uniforms.stormParameters.x + 0.012,
              volumeCeiling,
              uniforms.stormParameters.y + 0.012
            )
          );
          float authoredStart = max(authoredStormHit.x, 0.0);
          float authoredFinish = authoredStormHit.y;
          if (authoredFinish <= authoredStart) {
            return atmosphereOverlay ? float4(0.0) : float4(result, 1.0);
          }
          start = max(start, authoredStart);
          finish = min(finish, authoredFinish);
        }
        // Build Week cloud now follows the same map-wide frame as its orbital
        // ImageFrame. Do not clip traversal to the single analytic showcase
        // tower; the bounded local-visibility range below keeps cost stable.
        float visibilityFadeStart = 1e5;
        float visibilityFadeFinish = 1e5;
        if (cameraVerticalCompression < 0.08) {
          // A near-horizontal ray otherwise crosses most of the 7,000 km
          // regional domain. Sampling that path a few dozen times produces
          // zebra-like distant slabs. Flight visibility is local; expand it
          // only as the camera climbs into a true regional overview.
          float heightAboveDeck = origin.y / max(volumeCeiling, 0.0001);
          // Keep expensive volume integration near the aircraft.  At flight
          // altitude this is roughly 30--70 km; the range expands only for a
          // true regional overview.  Shorter steps reveal kilometre-scale
          // billows and leave enough budget for coherent self-shadowing.
          float localVisibility = mix(
            0.0120,
            0.12,
            smoothstep(1.10, 10.0, heightAboveDeck)
          );
          bool extendedStormReach = (
            uniforms.stormParameters.w < -0.5
              && uniforms.stormParameters.w > -1.5
          );
          if (extendedStormReach) {
            localVisibility = max(
              localVisibility,
              0.052
            );
          }
          if (syntheticStormTower) {
            localVisibility = max(localVisibility, 0.050);
          }
          float cappedFinish = start + localVisibility;
          if (cappedFinish < finish) {
            finish = cappedFinish;
            visibilityFadeStart = start + localVisibility * 0.78;
            visibilityFadeFinish = cappedFinish;
          }
        }
        if (finish <= start) {
          return atmosphereOverlay ? float4(0.0) : float4(result, 1.0);
        }
        int requestedSteps = int(uniforms.cloudParameters.x);
        if (cameraVerticalCompression < 0.08) {
          // At a shallow flight angle a physically thin cloud layer can span
          // a long view ray. Too few samples turn stochastic density hits into
          // alternating horizontal bars, so keep a modest ArcGIS-only floor.
          if (requestedSteps >= 20) {
            float physicalCameraHeight = origin.y / max(volumeCeiling, 0.0001);
            int settledStepFloor = int(mix(
              28.0,
              38.0,
              smoothstep(0.25, 1.0, physicalCameraHeight)
            ));
            requestedSteps = max(requestedSteps, settledStepFloor);
          } else {
            requestedSteps = max(requestedSteps, 24);
          }
        }
        if (uniforms.stormParameters.w < -0.5
              && uniforms.stormParameters.w > -1.5) {
          requestedSteps = 64;
        } else if (syntheticStormTower) {
          // The showcase used to force forty full density evaluations even
          // while ArcGIS was also streaming terrain during camera motion.
          // The unused map-wide parent was removed from this path, so spend
          // that recovered work on enough samples to preserve round lobes on
          // iPhone 13 instead of dissolving them during upscaling.
          requestedSteps = max(requestedSteps, 40);
        }
        float stepLength = (finish - start) / max(float(requestedSteps), 1.0);
        float transmittance = 1.0;
        float3 accumulated = float3(0.0);
        float layerMode = uniforms.cameraForwardAndMode.w;
        float verticalGuidance = uniforms.cloudParameters.y > 1.5
          ? uniforms.cloudParameters.y - 2.0
          : uniforms.cloudParameters.y;
        float densityShadowQuality = uniforms.verticalParameters.y;
        // A physically thin ArcGIS atmosphere covers far fewer world units
        // than the schematic RealityKit volume. Increase only its horizontal
        // procedural frequency so nearby clouds retain kilometre-scale
        // billows instead of becoming one low-frequency striped slab.
        float horizontalDetailScale = clamp(
          pow(0.26 / max(cameraVerticalCompression, 0.008), 0.32),
          1.0,
          3.05
        );
        // When the camera itself crosses an occupied part of the density
        // field, the overlay must affect the whole terrain view.  Ray
        // integration alone starts at the near plane and can leave the ground
        // unnaturally crisp, which feels like passing through a transparent
        // card rather than entering cloud.
        float cameraFogAmount = 0.0;
        float3 cameraDensityPoint = origin;
        cameraDensityPoint.y /= cameraVerticalCompression * verticalScale;
        if (atmosphereOverlay
            && origin.y >= volumeFloor
            && origin.y <= volumeCeiling
            && uniforms.stormParameters.w > -0.5) {
          float cameraDensity = sampleDensity(
            cameraDensityPoint,
            plane,
            layerMode,
            verticalGuidance,
            uniforms.cloudParameters.w,
            horizontalDetailScale,
            uniforms.stormParameters,
            lowTexture,
            middleTexture,
            highTexture,
            totalTexture,
            rainTexture,
            vertical700Texture,
            vertical500Texture,
            vertical300Texture,
            infraredTexture,
            surfaceRainTexture,
            cloudNoiseTexture,
            linearSampler,
            cloudNoiseSampler
          );
          float2 cameraWeatherUV = float2(
            cameraDensityPoint.x / plane.x + 0.5,
            cameraDensityPoint.z / plane.y + 0.5
          );
          float cameraFogSupport = 0.20;
          if (all(cameraWeatherUV >= 0.0) && all(cameraWeatherUV <= 1.0)) {
            // Volume shape uses the deliberately expanded moisture texture,
            // but full-screen fog must not inherit that 20--30 km dilation.
            // Gate it with the original JMA rain core and, more softly, with
            // a very cold Himawari cloud top. This leaves an approaching
            // silhouette visible and reserves whiteout for genuine entry.
            float cameraSurfaceRain = surfaceRainTexture.sample(
              linearSampler,
              cameraWeatherUV
            ).r;
            float cameraInfrared = infraredTexture.sample(
              linearSampler,
              cameraWeatherUV
            ).r;
            float rainFogSupport = smoothstep(0.035, 0.45, cameraSurfaceRain);
            float infraredFogSupport = smoothstep(
              0.55,
              0.95,
              cameraInfrared
            ) * 0.62;
            cameraFogSupport = max(
              cameraFogSupport,
              max(rainFogSupport, infraredFogSupport)
            );
          }
          if (syntheticStormTower) {
            // Below cloud base the aircraft must see the modeled underside,
            // not full-screen fog. Whiteout is reserved for entering a rainy
            // occupied core, matching the same gate used by the live path.
            float syntheticRainSupport = 0.0;
            if (all(cameraWeatherUV >= 0.0) && all(cameraWeatherUV <= 1.0)) {
              syntheticRainSupport = smoothstep(
                0.018,
                0.38,
                surfaceRainTexture.sample(linearSampler, cameraWeatherUV).r
              );
            }
            cameraFogSupport = 0.06 + syntheticRainSupport * 0.38;
          }
          // The expanded JMA moisture envelope deliberately reaches beyond
          // the raining pixel so the tower has a realistic footprint. Do not
          // treat that faint outer erosion band as "inside cloud": doing so
          // covered the whole screen with fog 20+ km before the visible body.
          // Full-camera extinction now begins only after entering a genuinely
          // occupied core; the regular ray march remains visible on approach.
          float cameraFogStart = syntheticStormTower ? 0.52 : 0.18;
          float cameraFogFinish = syntheticStormTower ? 0.92 : 0.62;
          cameraFogAmount = smoothstep(
            cameraFogStart,
            cameraFogFinish,
            cameraDensity
          )
            * cameraFogSupport;
        }
        // Swift supplies a frame-valid solar direction. It costs no extra
        // density samples, yet keeps the bright rim, underside and projected
        // terrain shadow coherent as the weather timeline changes.
        float3 lightDirection = normalize(uniforms.animationParameters.yzw);
        // March light in uncompressed density space. With a near-horizontal
        // camera, the view-ray step spans a large world distance; deriving a
        // shadow offset from it jumped straight outside the thin atmosphere
        // and falsely lit the entire cloud wall pure white.
        float3 densityLightDirection = normalize(float3(
          lightDirection.x,
          lightDirection.y / max(cameraVerticalCompression * verticalScale, 0.08),
          lightDirection.z
        ));
        // ArcGIS uses real-world vertical scale. Its previous 0.018 offset
        // jumped tens of kilometres and often sampled clear air, lighting a
        // dense cumulonimbus like white fog. Sample the neighbouring billow.
        float densityLightOffset = cameraVerticalCompression < 0.08
          ? 0.0032 / horizontalDetailScale
          : 0.018 / horizontalDetailScale;
        if (syntheticStormTower) {
          // Sample across the neighbouring lobe rather than only its surface
          // grain. A wider light chord gives each 10--30 km showcase turret a
          // coherent bright face and dark core like the reference cloud wall.
          densityLightOffset *= 1.72;
        }
        float forwardScatter = clamp(
          cloudPhase(dot(lightDirection, -direction), 0.55) * 0.09,
          0.0,
          0.78
        );
        // Stratified entry offsets break up the remaining horizontal sample
        // contours without adding more density evaluations. The value is
        // screen-stable, so it does not crawl when the weather is stationary.
        float jitterAmount = cameraVerticalCompression < 0.08 ? 0.38 : 0.35;
        float rayJitter = 0.5
          + (cloudHash(float3(floor(in.position.xy), 7.3)) - 0.5) * jitterAmount;
        // Automatic/constrained quality already has a coherent two-sample
        // low-frequency light field. Skip the additional full density lookup
        // for the authored showcase unless Detailed quality explicitly asks
        // for it; this preserves form contrast without nearly doubling the
        // first occupied step's work during the flight.
        bool evaluatedEntryShadow = syntheticStormTower
          && densityShadowQuality <= 0.5;
        for (int index = 0; index < 64; ++index) {
          if (index >= requestedSteps || transmittance < 0.018) { break; }
          float distance = start + (float(index) + rayJitter) * stepLength;
          float3 point = origin + direction * distance;
          float3 densityPoint = point;
          densityPoint.y /= cameraVerticalCompression * verticalScale;
          float density = sampleDensity(
            densityPoint,
            plane,
            layerMode,
            verticalGuidance,
            uniforms.cloudParameters.w,
            horizontalDetailScale,
            uniforms.stormParameters,
            lowTexture,
            middleTexture,
            highTexture,
            totalTexture,
            rainTexture,
            vertical700Texture,
            vertical500Texture,
            vertical300Texture,
            infraredTexture,
            surfaceRainTexture,
            cloudNoiseTexture,
            linearSampler,
            cloudNoiseSampler
          );
          if (visibilityFadeFinish < 1e4) {
            density *= 1.0 - smoothstep(
              visibilityFadeStart,
              visibilityFadeFinish,
              distance
            );
          }
          if (density < 0.008) { continue; }
          // Automatic/light quality estimates self-shadowing from the local
          // density and one cheap noise lookup. Detailed quality adds one
          // density-space light sample. The former implementation evaluated
          // the complete procedural volume twice more at every occupied step.
          float shadingHorizontalScale = cameraVerticalCompression < 0.08
            ? 68.0 * sqrt(horizontalDetailScale)
            : 2.0;
          float shadingVerticalScale = cameraVerticalCompression < 0.08
            ? 4.8
            : 4.2;
          float3 shadingCoordinate = fract(float3(
            densityPoint.x * shadingHorizontalScale + 0.31,
            densityPoint.y * shadingVerticalScale + 0.67,
            densityPoint.z * shadingHorizontalScale + 0.13
          ));
          float4 shadingNoise = cloudNoiseTexture.sample(
            cloudNoiseSampler,
            shadingCoordinate
          );
          // Broad illumination is more important than grain at the iPhone
          // atmosphere resolution. Keep medium billows as relief, but anchor
          // the light/dark split to the macro cloud body so the result reads
          // as one lit cumulus rather than many independent gray particles.
          float shadowVariation = shadingNoise.r * 0.68
            + shadingNoise.g * 0.32;
          float3 noiseLightOffset = normalize(float3(
            densityLightDirection.x * shadingHorizontalScale,
            densityLightDirection.y * shadingVerticalScale,
            densityLightDirection.z * shadingHorizontalScale
          )) * 0.18;
          float4 lightwardNoise = cloudNoiseTexture.sample(
            cloudNoiseSampler,
            fract(shadingCoordinate + noiseLightOffset)
          );
          float lightwardVariation = lightwardNoise.r * 0.68
            + lightwardNoise.g * 0.32;
          float formLighting = clamp(
            (shadowVariation - lightwardVariation) * 3.2 + 0.46,
            0.0,
            1.0
          );
          float shadowDensity = density * mix(0.54, 1.08, lightwardVariation);
          // Even the constrained iPhone path evaluates one true lightward
          // density sample at the first visible cloud surface. Later samples
          // reuse cheap noise unless Detailed quality is selected, giving the
          // large lit ridge/dark core cue without doubling the whole march.
          if (!evaluatedEntryShadow || densityShadowQuality > 0.5) {
            float3 shadowPoint = densityPoint
              + densityLightDirection * densityLightOffset;
            shadowDensity = sampleDensity(
              shadowPoint,
              plane,
              layerMode,
              verticalGuidance,
              uniforms.cloudParameters.w,
              horizontalDetailScale,
              uniforms.stormParameters,
              lowTexture,
              middleTexture,
              highTexture,
              totalTexture,
              rainTexture,
              vertical700Texture,
              vertical500Texture,
              vertical300Texture,
              infraredTexture,
              surfaceRainTexture,
              cloudNoiseTexture,
              linearSampler,
              cloudNoiseSampler
            );
            evaluatedEntryShadow = true;
            formLighting = max(
              formLighting,
              clamp((density - shadowDensity) * 4.7 + 0.34, 0.0, 1.0)
            );
          }
          float sunlight = exp(-shadowDensity * 5.25);
          float edgeLighting = max(
            formLighting,
            clamp((density - shadowDensity) * 3.8 + 0.30, 0.0, 1.0)
          );
          float altitudeLight = clamp(densityPoint.y / 0.30, 0.0, 1.0);
          float underside = 1.0 - smoothstep(0.050, 0.175, densityPoint.y);
          float powder = 1.0 - exp(-density * 4.2);
          float topViewScatter = smoothstep(0.10, 0.68, -direction.y)
            * altitudeLight;
          float lighting = clamp(
            0.12
              + sunlight * (0.40 + forwardScatter * 0.27)
              + edgeLighting * 0.36
              + powder * sunlight * 0.065
              + altitudeLight * 0.12
              + topViewScatter * 0.39
              - density * 0.10
              - underside * (0.075 + (1.0 - sunlight) * 0.14),
            0.09,
            1.07
          );
          // A physically thin ArcGIS cloud deck traverses a much shorter
          // world-space distance than the schematic RealityKit volume. Restore
          // equivalent optical mass without adding ray steps.
          float opticalThicknessCompensation = clamp(
            pow(0.26 / cameraVerticalCompression, 0.25),
            1.0,
            3.0
          );
          float extinction = cameraVerticalCompression < 0.08
            ? (18.0 + density * 72.0)
            : (10.0 + density * 16.0);
          float opticalDepth = density
            * stepLength
            * extinction
            * opticalThicknessCompensation;
          if (uniforms.stormParameters.w < -0.5
              && uniforms.stormParameters.w > -1.5) {
            opticalDepth *= 2.60;
          } else if (uniforms.stormParameters.w > 3.5
              && uniforms.stormParameters.w < 4.5) {
            opticalDepth *= 2.25;
          }
          float alpha = 1.0 - exp(-opticalDepth);
          float silverLining = clamp(
            (density - shadowDensity) * 3.1 + forwardScatter * 0.32,
            0.0,
            0.44
          );
          float3 cloudColor = mix(
            float3(0.135, 0.150, 0.175),
            float3(1.015, 1.000, 0.965),
            pow(clamp(lighting, 0.0, 1.0), 1.38)
          );
          if (uniforms.stormParameters.w > 3.5
              && uniforms.stormParameters.w < 4.5) {
            // Do not let the top-view scatter wash the whole showcase white.
            // Direct light, the lightward density difference and broad form
            // noise now create bright cauliflower rims separated by deep
            // blue-gray valleys, while the rain-bearing underside remains
            // charcoal. This changes form contrast rather than adding grain.
            float sculptedLight = clamp(
              0.055
                + sunlight * 0.42
                + edgeLighting * 0.58
                + altitudeLight * 0.075
                + topViewScatter * 0.08
                + (shadowVariation - lightwardVariation) * 1.16
                + (shadowVariation - 0.50) * 0.34
                - density * 0.13,
              0.0,
              1.0
            );
            cloudColor = mix(
              float3(0.045, 0.062, 0.092),
              float3(1.135, 1.115, 1.070),
              pow(sculptedLight, 1.12)
            );
          }
          cloudColor += silverLining * float3(0.23, 0.21, 0.17);
          cloudColor *= 0.80 + density * 0.20;
          // Reuse the already-computed self-shadow variation as visible
          // billow contrast. Keep it broad and restrained: high-frequency
          // black/white modulation turned the otherwise continuous body into
          // a screen full of dust grains after the atmosphere was upscaled.
          cloudColor *= cameraVerticalCompression < 0.08
            ? mix(0.78, 1.17, shadowVariation)
            : mix(0.94, 1.04, shadowVariation);
          if (uniforms.stormParameters.w > 3.5
              && uniforms.stormParameters.w < 4.5) {
            cloudColor *= mix(0.68, 1.34, shadowVariation);
          }
          accumulated += transmittance * alpha * cloudColor;
          transmittance *= 1.0 - alpha;
        }
        if (atmosphereOverlay
            && cameraVerticalCompression < 0.08
            && uniforms.stormParameters.w > -0.5
            && !(uniforms.stormParameters.w > 3.5
              && uniforms.stormParameters.w < 4.5)
            && abs(direction.y) > 0.001
            && transmittance > 0.018) {
          // Three map-registered horizontal density slices carry the weather
          // system from the local ray-march boundary toward the horizon. They
          // are not image cards: each layer independently derives occupancy,
          // edge breakup and lighting from the meteorological mask.  Once a
          // slice enters the local integration range it fades out, handing the
          // same cloud column to the true volume without a visible switch.
          const float sliceAltitudes[3] = { 0.245, 0.168, 0.098 };
          for (int sliceIndex = 0; sliceIndex < 3; ++sliceIndex) {
            int orderedIndex = direction.y < 0.0 ? sliceIndex : 2 - sliceIndex;
            float normalizedAltitude = sliceAltitudes[orderedIndex];
            float worldAltitude = normalizedAltitude
              * cameraVerticalCompression
              * verticalScale;
            float sliceDistance = (worldAltitude - origin.y) / direction.y;
            if (sliceDistance <= 0.0
                || sliceDistance > 0.15
                || sliceDistance >= mapDistance) {
              continue;
            }
            float3 slicePoint = origin + direction * sliceDistance;
            float2 sliceUV = float2(
              slicePoint.x / plane.x + 0.5,
              slicePoint.z / plane.y + 0.5
            );
            if (any(sliceUV < 0.0) || any(sliceUV > 1.0)) { continue; }

            float infrared = infraredTexture.sample(linearSampler, sliceUV).r;
            float observedCoverage = pow(
              smoothstep(0.12, 0.86, infrared),
              0.94
            );
            float layerCoverage;
            if (orderedIndex == 0) {
              layerCoverage = highTexture.sample(linearSampler, sliceUV).r;
            } else if (orderedIndex == 1) {
              layerCoverage = middleTexture.sample(linearSampler, sliceUV).r;
            } else {
              layerCoverage = lowTexture.sample(linearSampler, sliceUV).r;
            }
            float totalCoverage = totalTexture.sample(linearSampler, sliceUV).r;
            float modelCoverage = max(layerCoverage, totalCoverage * 0.72);
            // Himawari describes the visible cloud top. Replicating the same
            // observed mask at all three carrier altitudes stacked three
            // nearly identical sheets and crushed the terrain to solid white.
            // Keep one dominant observed top with only faint depth support;
            // model layer cover still supplies genuine middle/low cloud.
            float observedLayerWeight = orderedIndex == 0
              ? 1.0
              : (orderedIndex == 1 ? 0.34 : 0.12);
            float coverage = mix(
              modelCoverage,
              observedCoverage * observedLayerWeight,
              clamp(uniforms.cloudParameters.w, 0.0, 1.0)
            );
            float convectiveCoverage = smoothstep(
              0.025,
              0.62,
              surfaceRainTexture.sample(linearSampler, sliceUV).r
            );
            float convectiveLayerWeight = orderedIndex == 0
              ? 1.0
              : (orderedIndex == 1 ? 0.88 : 0.58);
            // At regional altitude the satellite/model canopy defines the
            // visible horizontal system. Promoting the compact JMA rain mask
            // to 100% coverage produced a single smooth 20--30 km oval. Rain
            // only reinforces an otherwise weak canopy here; the real tower
            // appears after the hand-off to the local 3-D ray march.
            coverage = max(
              coverage,
              convectiveCoverage * convectiveLayerWeight * 0.42
            );
            if (coverage < 0.025) { continue; }

            // A low-frequency mass decides the outline of the weather
            // system. Finer noise only modulates that mass. Thresholding the
            // fine noise directly produced isolated 8--15 km cotton balls
            // which became enormous when the camera approached the layer.
            float sliceShapeScale = sqrt(horizontalDetailScale);
            float farNoiseFrequency = (12.0 + float(orderedIndex) * 2.4)
              * sliceShapeScale;
            float3 farNoiseCoordinate = fract(float3(
              slicePoint.x * farNoiseFrequency + float(orderedIndex) * 0.17,
              normalizedAltitude * 2.6 + float(orderedIndex) * 0.23,
              slicePoint.z * farNoiseFrequency + float(orderedIndex) * 0.31
            ));
            float4 farVolumeNoise = cloudNoiseTexture.sample(
              cloudNoiseSampler,
              farNoiseCoordinate
            );
            float macroNoise = farVolumeNoise.r;
            float broadNoise = farVolumeNoise.g;
            float fineNoise = farVolumeNoise.b;
            float edgeSignal = broadNoise * 0.78 + fineNoise * 0.22;
            float edgeDetail = smoothstep(
              mix(0.62, 0.46, coverage),
              mix(0.78, 0.64, coverage),
              edgeSignal + convectiveCoverage * 0.020
            );
            float coverageMass = pow(
              smoothstep(0.055, 0.88, coverage),
              0.92
            );
            float farShapeSignal = macroNoise * 0.68
              + broadNoise * 0.25
              + fineNoise * 0.07;
            float farEdgeThreshold = mix(0.66, 0.34, coverageMass);
            float erodedFarEdge = smoothstep(
              farEdgeThreshold - 0.13,
              farEdgeThreshold + 0.12,
              farShapeSignal
            );
            float connectedFarCore = smoothstep(
              0.27,
              0.74,
              coverageMass
            ) * mix(0.74, 1.0, macroNoise);
            float occupancy = coverageMass
              * max(erodedFarEdge, connectedFarCore)
              * mix(0.84, 1.0, edgeDetail);
            // The horizontal carrier belongs beyond the local volume. Keep a
            // narrow overlap, but fade it almost completely before its noise
            // cells can be magnified into close-range billboard-like blobs.
            float localHandoff = mix(
              0.08,
              1.0,
              smoothstep(
                finish - 0.010,
                finish + 0.018,
                sliceDistance
              )
            );
            float rangeFade = 1.0 - smoothstep(0.105, 0.15, sliceDistance);
            float sliceAlpha = occupancy
              * mix(0.08, 0.34, coverageMass)
              * localHandoff
              * rangeFade
              * cloudDomainFade(sliceUV);
            if (sliceAlpha < 0.004) { continue; }

            float topSide = direction.y < 0.0 ? 1.0 : 0.0;
            float2 planarLight = normalize(
              lightDirection.xz + float2(0.0001, 0.0001)
            );
            float4 farLightwardNoise = cloudNoiseTexture.sample(
              cloudNoiseSampler,
              fract(farNoiseCoordinate + float3(
                planarLight.x * 0.18,
                0.055,
                planarLight.y * 0.18
              ))
            );
            float lightwardBroad = farLightwardNoise.g;
            float farRelief = clamp(
              (broadNoise - lightwardBroad) * 3.8 + 0.48,
              0.0,
              1.0
            );
            float farLighting = clamp(
              0.34
                + max(lightDirection.y, 0.0) * 0.22
                + topSide * 0.20
                + (macroNoise - 0.5) * 0.14
                + (farRelief - 0.5) * 0.44
                + (broadNoise - fineNoise) * 0.18
                + float(2 - orderedIndex) * 0.035,
              0.18,
              0.94
            );
            float3 farCloudColor = mix(
              float3(0.19, 0.22, 0.27),
              float3(1.00, 0.99, 0.96),
              pow(farLighting, 1.08)
            );
            accumulated += transmittance * sliceAlpha * farCloudColor;
            transmittance *= 1.0 - sliceAlpha;
          }
        }
        if (atmosphereOverlay) {
          if (cameraFogAmount > 0.001) {
            // Directional low-frequency structure keeps the cloud interior
            // from becoming a flat white UI veil.  Density controls the
            // visibility loss, while sunlight leaves a brighter exit-facing
            // side like the reference flight sequence.
            float3 fogNoiseCoordinate = fract(
              cameraDensityPoint * float3(18.0, 1.9, 18.0)
                + direction * 0.08
                + float3(0.37, 0.19, 0.71)
            );
            float4 fogVolumeNoise = cloudNoiseTexture.sample(
              cloudNoiseSampler,
              fogNoiseCoordinate
            );
            float fogBroad = fogVolumeNoise.r;
            float fogDetail = fogVolumeNoise.g * 0.68
              + fogVolumeNoise.b * 0.32;
            float fogStructure = fogBroad * 0.82 + fogDetail * 0.18;
            float fogAlpha = clamp(
              cameraFogAmount * mix(0.14, 0.84, smoothstep(
                0.20,
                0.80,
                fogStructure
              )),
              0.0,
              0.88
            );
            float fogLight = clamp(
              0.18 + max(lightDirection.y, 0.0) * 0.24
                + fogStructure * 0.54,
              0.0,
              1.0
            );
            float3 interiorFog = mix(
              float3(0.29, 0.33, 0.38),
              float3(0.80, 0.83, 0.85),
              fogLight
            );
            accumulated = interiorFog * fogAlpha
              + accumulated * (1.0 - fogAlpha);
            transmittance *= 1.0 - fogAlpha;
          }
          // Haze sits behind the volume and gently separates distant terrain
          // from the horizon without replacing RealityKit's sharp foreground.
          float horizonWeight = 1.0 - smoothstep(0.18, 0.72, abs(direction.y));
          float hazeAlpha = hitsGround
            ? smoothstep(0.62, 3.4, mapDistance)
              * horizonWeight
              * cloudDomainFade(groundUV)
              * 0.11
            : 0.0;
          accumulated += transmittance * hazeAlpha * float3(0.46, 0.55, 0.64);
          transmittance *= 1.0 - hazeAlpha;

          // Keep the live path to cloud self-shadow plus distance haze. A
          // second full-screen terrain-shadow lookup produced dark strips at
          // shallow camera angles and was too expensive for automatic mode.
          float atmosphereAlpha = 1.0 - transmittance;
          if (uniforms.stormParameters.w < -1.5) {
            return float4(
              atmosphereAlpha,
              0.0,
              0.0,
              atmosphereAlpha
            );
          }
          return float4(accumulated, atmosphereAlpha);
        }
        return float4(accumulated + result * transmittance, 1.0);
      }

      float precipitationHash(float2 value) {
        value = fract(value * float2(0.1031, 0.1030));
        value += dot(value, value.yx + 33.33);
        return fract((value.x + value.y) * value.x);
      }

      float precipitationValueNoise(float2 value) {
        float2 cell = floor(value);
        float2 amount = fract(value);
        amount = amount * amount * (3.0 - 2.0 * amount);
        float topLeft = precipitationHash(cell);
        float topRight = precipitationHash(cell + float2(1.0, 0.0));
        float bottomLeft = precipitationHash(cell + float2(0.0, 1.0));
        float bottomRight = precipitationHash(cell + float2(1.0, 1.0));
        return mix(
          mix(topLeft, topRight, amount.x),
          mix(bottomLeft, bottomRight, amount.x),
          amount.y
        );
      }

      fragment float4 regional_precipitation_fragment(
        VertexOut in [[stage_in]],
        constant Uniforms &uniforms [[buffer(0)]],
        texture2d<float> sceneTexture [[texture(0)]],
        texture2d<float> rainTexture [[texture(1)]],
        texture2d<float> windTexture [[texture(2)]],
        sampler linearSampler [[sampler(0)]]) {
        // Metal render targets and sampled textures use opposite vertical
        // conventions in this two-pass path. Flip only the cached scene here;
        // the screen ray and precipitation lookup must keep the original UV.
        float2 sceneUV = float2(in.uv.x, 1.0 - in.uv.y);
        float4 scene = sceneTexture.sample(linearSampler, sceneUV);
        bool atmosphereOverlay = uniforms.verticalParameters.w > 0.5;
        if (uniforms.cameraUpAndRain.w < 0.5) {
          return scene;
        }

        float2 resolution = uniforms.resolutionAndPlane.xy;
        float2 plane = uniforms.resolutionAndPlane.zw;
        float3 origin = uniforms.cameraPositionAndFov.xyz;
        float fov = uniforms.cameraPositionAndFov.w;
        float3 forward = uniforms.cameraForwardAndMode.xyz;
        float3 right = uniforms.cameraRightAndClouds.xyz;
        float3 up = uniforms.cameraUpAndRain.xyz;
        float2 screen = in.uv * 2.0 - 1.0;
        screen.x *= resolution.x / max(resolution.y, 1.0);
        float3 ray = normalize(forward + right * screen.x * fov + up * screen.y * fov);

        // Associate the rain volume with both the viewed air column and the
        // aircraft position. Looking upward used to project the sample far
        // outside the map and return clear air, even while the camera was
        // underneath a raining cloud.
        float sampleHeight = 0.060
          * max(uniforms.verticalParameters.x, 1.0)
          * clamp(uniforms.verticalParameters.z, 0.008, 1.0);
        float distance = (sampleHeight - origin.y) / min(ray.y, -0.0001);
        if (distance <= 0.0) {
          distance = -origin.y / min(ray.y, -0.0001);
        }
        float3 samplePoint = origin + ray * distance;
        float2 mapUV = float2(
          samplePoint.x / plane.x + 0.5,
          samplePoint.z / plane.y + 0.5
        );
        float2 cameraUV = float2(
          origin.x / plane.x + 0.5,
          origin.z / plane.y + 0.5
        );
        bool cameraIsInDomain = all(cameraUV >= 0.0) && all(cameraUV <= 1.0);
        bool rayIsInDomain = all(mapUV >= 0.0) && all(mapUV <= 1.0);
        if (!cameraIsInDomain && !rayIsInDomain) {
          return scene;
        }
        float2 precipitationUV = rayIsInDomain ? mapUV : cameraUV;
        float rayRain = rainTexture.sample(linearSampler, precipitationUV).r;
        float cameraRain = cameraIsInDomain
          ? rainTexture.sample(linearSampler, cameraUV).r
          : 0.0;
        float rain = max(rayRain, cameraRain * 0.94);
        bool syntheticStorm = uniforms.stormParameters.w > 3.5
          && uniforms.stormParameters.w < 4.5;
        if (syntheticStorm) {
          // The public flight route crosses the analytic developed-low core.
          // Its visible rain must follow that same map-locked 3-D body even
          // when the coarse modeled precipitation texel is sampled between
          // grid points during a nearly horizontal camera pitch.
          float syntheticCoreRain = 1.0 - smoothstep(
            0.012,
            0.046,
            length(origin.xz - uniforms.stormParameters.xy)
          );
          rain = max(rain, syntheticCoreRain * 0.94);
        }
        float rainStrength = smoothstep(0.006, 0.44, rain);
        if (rainStrength < 0.012) {
          return scene;
        }
        float2 wind = windTexture.sample(linearSampler, precipitationUV).rg;
        float windSpeed = length(wind);
        float windStrength = smoothstep(5.0, 30.0, windSpeed);
        float3 fallingWorld = normalize(float3(
          wind.x * 0.035,
          -1.0,
          -wind.y * 0.035
        ));
        float2 fallingScreen = float2(
          dot(fallingWorld, right),
          dot(fallingWorld, up)
        );
        if (length(fallingScreen) < 0.001) {
          fallingScreen = float2(0.0, -1.0);
        } else {
          fallingScreen = normalize(fallingScreen);
        }
        float2 acrossScreen = float2(-fallingScreen.y, fallingScreen.x);
        float2 pixel = in.uv * resolution;
        float time = uniforms.animationParameters.x;
        float fallSpeed = mix(76.0, 142.0, rainStrength)
          * (1.0 + windStrength * 0.16);

        // Flight-simulator rain reads primarily as a moving translucent air
        // mass and loss of contrast, not as a lattice of long white lines.
        // Two large, wind-advected hash fields form soft rain curtains.
        float2 curtainCoordinate = (
          pixel
            + fallingScreen * time * fallSpeed * 0.31
            + acrossScreen * time * windStrength * 18.0
        ) / float2(72.0, 96.0);
        float curtainA = precipitationValueNoise(
          curtainCoordinate + precipitationUV * 8.3
        );
        float curtainB = precipitationValueNoise(
          curtainCoordinate * 0.53 + precipitationUV * 4.7 + 17.3
        );
        float flowingWave = 0.5 + 0.5 * sin(
          curtainCoordinate.x * 2.4
            + curtainCoordinate.y * 1.1
            + time * (0.75 + windStrength * 0.55)
        );
        float curtain = smoothstep(
          0.31,
          0.82,
          curtainA * 0.46 + curtainB * 0.34 + flowingWave * 0.20
        );

        // Nearby drops are short, soft beads with different depths and speeds.
        // Their round/elliptical footprint avoids the synthetic falling-line
        // appearance while still making motion unmistakable.
        float2 dropCoordinate = (
          pixel
            + fallingScreen * time * fallSpeed
            + acrossScreen * time * windStrength * 24.0
        ) / float2(15.0, 20.0);
        float2 dropCell = floor(dropCoordinate);
        float dropSeed = precipitationHash(
          dropCell + floor(precipitationUV * 109.0)
        );
        float dropSize = precipitationHash(dropCell * 1.37 + 4.2);
        float2 dropJitter = float2(
          precipitationHash(dropCell + 23.7),
          precipitationHash(dropCell * 1.91 + 8.4)
        ) - 0.5;
        float2 dropLocal = fract(dropCoordinate) - 0.5 - dropJitter * 0.62;
        dropLocal = float2(
          dot(dropLocal, acrossScreen),
          dot(dropLocal, fallingScreen) * mix(0.58, 0.90, dropSize)
        );
        float dropRadius = mix(0.075, 0.27, dropSize * dropSize);
        float dropShape = 1.0 - smoothstep(
          dropRadius * 0.42,
          dropRadius,
          length(dropLocal)
        );
        float dropOccupancy = step(
          dropSeed,
          min(0.08 + rainStrength * 0.23, 0.32)
        );
        float depthPulse = 0.58 + 0.42 * precipitationHash(dropCell * 1.73 + 9.2);
        float nearDrops = dropShape * dropOccupancy * depthPulse;

        float lowerAir = smoothstep(-1.0, 0.72, screen.y);
        float mistAlpha = rainStrength
          * (0.052 + curtain * 0.128)
          * mix(0.78, 1.0, lowerAir);
        float dropAlpha = nearDrops
          * rainStrength
          * mix(0.060, 0.17, rainStrength);
        float alpha = clamp(mistAlpha + dropAlpha, 0.0, 0.34);
        float3 rainColor = mix(
          float3(0.24, 0.31, 0.38),
          float3(0.56, 0.62, 0.67),
          rainStrength
        );
        if (atmosphereOverlay) {
          // Keep the result premultiplied for composition over ArcGIS terrain.
          // Rain remains perceptible inside translucent cloud through a small
          // contrast loss, but never paints opaque gray over the whole view.
          float clearSupport = 1.0 - scene.a;
          float rainAlpha = alpha * (0.42 + clearSupport * 0.58);
          float outputAlpha = scene.a + rainAlpha * clearSupport;
          float3 outputColor = scene.rgb * (1.0 - rainAlpha * 0.20)
            + rainColor * rainAlpha * (0.34 + clearSupport * 0.66);
          return float4(
            outputColor,
            outputAlpha
          );
        }
        return float4(mix(scene.rgb, rainColor, alpha), 1.0);
      }
      """

      let library: MTLLibrary
      do {
        library = try device.makeLibrary(source: source, options: nil)
      } catch {
        print("Regional3D Metal shader compilation failed: \(error)")
        return nil
      }
      guard let vertex = library.makeFunction(name: "regional_volume_vertex"),
            let fragment = library.makeFunction(name: "regional_volume_fragment") else {
        print("Regional3D Metal shader functions are missing")
        return nil
      }
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = vertex
      descriptor.fragmentFunction = fragment
      descriptor.colorAttachments[0].pixelFormat = pixelFormat
      let volumePipeline: MTLRenderPipelineState?
      do {
        volumePipeline = try device.makeRenderPipelineState(descriptor: descriptor)
      } catch {
        print("Regional3D Metal volume pipeline failed: \(error)")
        volumePipeline = nil
      }
      if let precipitationFragment = library.makeFunction(name: "regional_precipitation_fragment") {
        let precipitationDescriptor = MTLRenderPipelineDescriptor()
        precipitationDescriptor.vertexFunction = vertex
        precipitationDescriptor.fragmentFunction = precipitationFragment
        precipitationDescriptor.colorAttachments[0].pixelFormat = pixelFormat
        do {
          precipitationPipeline = try device.makeRenderPipelineState(
            descriptor: precipitationDescriptor
          )
        } catch {
          print("Regional3D Metal precipitation pipeline failed: \(error)")
          precipitationPipeline = nil
        }
      }
      return volumePipeline
    }

    private func makeSampler(device: MTLDevice) -> MTLSamplerState? {
      let descriptor = MTLSamplerDescriptor()
      descriptor.minFilter = .linear
      descriptor.magFilter = .linear
      descriptor.mipFilter = .linear
      descriptor.maxAnisotropy = 4
      descriptor.sAddressMode = .clampToEdge
      descriptor.tAddressMode = .clampToEdge
      return device.makeSamplerState(descriptor: descriptor)
    }

    private func makeCloudNoiseSampler(device: MTLDevice) -> MTLSamplerState? {
      let descriptor = MTLSamplerDescriptor()
      descriptor.minFilter = .linear
      descriptor.magFilter = .linear
      descriptor.mipFilter = .notMipmapped
      descriptor.sAddressMode = .repeat
      descriptor.tAddressMode = .repeat
      descriptor.rAddressMode = .repeat
      return device.makeSamplerState(descriptor: descriptor)
    }

    private func makeCloudNoiseTexture(device: MTLDevice) -> MTLTexture? {
      let size = Self.cloudNoiseTextureSize
      let descriptor = MTLTextureDescriptor()
      descriptor.textureType = .type3D
      descriptor.pixelFormat = .rgba8Unorm
      descriptor.width = size
      descriptor.height = size
      descriptor.depth = size
      descriptor.mipmapLevelCount = 1
      descriptor.usage = [.shaderRead]
      descriptor.storageMode = .shared
      guard let texture = device.makeTexture(descriptor: descriptor) else {
        return nil
      }
      Self.cloudNoiseVolumeBytes.withUnsafeBytes { bytes in
        guard let baseAddress = bytes.baseAddress else { return }
        texture.replace(
          region: MTLRegionMake3D(0, 0, 0, size, size, size),
          mipmapLevel: 0,
          slice: 0,
          withBytes: baseAddress,
          bytesPerRow: size * 4,
          bytesPerImage: size * size * 4
        )
      }
      return texture
    }

    private static func makeCloudNoiseVolume(size: Int) -> [UInt8] {
      guard size > 1 else { return [128, 128, 128, 128] }
      var pixels = [UInt8](repeating: 0, count: size * size * size * 4)
      let inverseSize = 1 / Float(size)

      func quantized(_ value: Float) -> UInt8 {
        UInt8(min(max(Int((min(max(value, 0), 1) * 255).rounded()), 0), 255))
      }

      for z in 0..<size {
        let nz = Float(z) * inverseSize
        for y in 0..<size {
          let ny = Float(y) * inverseSize
          for x in 0..<size {
            let nx = Float(x) * inverseSize
            let broadValue = periodicValueNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 3,
              seed: 0x1A2B_3C4D
            ) * 0.62 + periodicValueNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 7,
              seed: 0x51D7_A921
            ) * 0.38
            let broadCell = 1 - periodicWorleyNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 4,
              seed: 0xA341_316C
            )
            let mediumValue = periodicValueNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 9,
              seed: 0xC801_3EA4
            )
            let mediumCell = 1 - periodicWorleyNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 8,
              seed: 0xAD90_777D
            )
            let fineValue = periodicValueNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 15,
              seed: 0x7E95_761E
            )
            let fineCell = 1 - periodicWorleyNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 14,
              seed: 0x9E37_79B9
            )
            let heightWarp = periodicValueNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 5,
              seed: 0x3C6E_F372
            ) * 0.72 + periodicValueNoise(
              x: nx,
              y: ny,
              z: nz,
              cells: 11,
              seed: 0xBB67_AE85
            ) * 0.28

            let macro = broadValue * 0.55 + broadCell * 0.45
            let billow = mediumValue * 0.38 + mediumCell * 0.62
            let detail = fineValue * 0.30 + fineCell * 0.70
            let index = ((z * size + y) * size + x) * 4
            pixels[index] = quantized(macro)
            pixels[index + 1] = quantized(billow)
            pixels[index + 2] = quantized(detail)
            pixels[index + 3] = quantized(heightWarp)
          }
        }
      }
      return pixels
    }

    private static func periodicValueNoise(
      x: Float,
      y: Float,
      z: Float,
      cells: Int,
      seed: UInt32
    ) -> Float {
      let px = x * Float(cells)
      let py = y * Float(cells)
      let pz = z * Float(cells)
      let x0 = Int(floor(px))
      let y0 = Int(floor(py))
      let z0 = Int(floor(pz))
      let tx = px - Float(x0)
      let ty = py - Float(y0)
      let tz = pz - Float(z0)
      let sx = tx * tx * (3 - 2 * tx)
      let sy = ty * ty * (3 - 2 * ty)
      let sz = tz * tz * (3 - 2 * tz)

      func value(_ dx: Int, _ dy: Int, _ dz: Int) -> Float {
        cloudNoiseRandom(
          x: positiveModulo(x0 + dx, cells),
          y: positiveModulo(y0 + dy, cells),
          z: positiveModulo(z0 + dz, cells),
          seed: seed,
          component: 0
        )
      }
      func mix(_ a: Float, _ b: Float, _ amount: Float) -> Float {
        a + (b - a) * amount
      }

      let z00 = mix(value(0, 0, 0), value(1, 0, 0), sx)
      let z10 = mix(value(0, 1, 0), value(1, 1, 0), sx)
      let z01 = mix(value(0, 0, 1), value(1, 0, 1), sx)
      let z11 = mix(value(0, 1, 1), value(1, 1, 1), sx)
      return mix(mix(z00, z10, sy), mix(z01, z11, sy), sz)
    }

    private static func periodicWorleyNoise(
      x: Float,
      y: Float,
      z: Float,
      cells: Int,
      seed: UInt32
    ) -> Float {
      let px = x * Float(cells)
      let py = y * Float(cells)
      let pz = z * Float(cells)
      let cellX = Int(floor(px))
      let cellY = Int(floor(py))
      let cellZ = Int(floor(pz))
      var nearestSquared = Float.greatestFiniteMagnitude

      for offsetZ in -1...1 {
        for offsetY in -1...1 {
          for offsetX in -1...1 {
            let unwrappedX = cellX + offsetX
            let unwrappedY = cellY + offsetY
            let unwrappedZ = cellZ + offsetZ
            let wrappedX = positiveModulo(unwrappedX, cells)
            let wrappedY = positiveModulo(unwrappedY, cells)
            let wrappedZ = positiveModulo(unwrappedZ, cells)
            let featureX = Float(unwrappedX) + cloudNoiseRandom(
              x: wrappedX,
              y: wrappedY,
              z: wrappedZ,
              seed: seed,
              component: 0
            )
            let featureY = Float(unwrappedY) + cloudNoiseRandom(
              x: wrappedX,
              y: wrappedY,
              z: wrappedZ,
              seed: seed,
              component: 1
            )
            let featureZ = Float(unwrappedZ) + cloudNoiseRandom(
              x: wrappedX,
              y: wrappedY,
              z: wrappedZ,
              seed: seed,
              component: 2
            )
            let dx = featureX - px
            let dy = featureY - py
            let dz = featureZ - pz
            nearestSquared = min(nearestSquared, dx * dx + dy * dy + dz * dz)
          }
        }
      }
      return min(sqrt(nearestSquared) / 1.15, 1)
    }

    private static func cloudNoiseRandom(
      x: Int,
      y: Int,
      z: Int,
      seed: UInt32,
      component: UInt32
    ) -> Float {
      var value = UInt32(truncatingIfNeeded: x &* 73_856_093)
      value ^= UInt32(truncatingIfNeeded: y &* 19_349_663)
      value ^= UInt32(truncatingIfNeeded: z &* 83_492_791)
      value ^= seed &+ component &* 0x9E37_79B9
      value ^= value >> 16
      value &*= 0x7FEB_352D
      value ^= value >> 15
      value &*= 0x846C_A68B
      value ^= value >> 16
      return Float(value & 0x00FF_FFFF) / Float(0x0100_0000)
    }

    private static func positiveModulo(_ value: Int, _ modulus: Int) -> Int {
      let remainder = value % modulus
      return remainder >= 0 ? remainder : remainder + modulus
    }

    private func rebuildTextures() {
      guard let device else { return }
      let isTotalOnly = frame.cloudLayerMode == .totalOnly
      let lowValues = softenedCloudValues(
        orientFrameValues(isTotalOnly ? frame.totalCloud : frame.lowCloud),
        width: frame.width,
        height: frame.height
      )
      let middleValues = softenedCloudValues(
        orientFrameValues(isTotalOnly ? frame.totalCloud : frame.middleCloud),
        width: frame.width,
        height: frame.height
      )
      let highValues = softenedCloudValues(
        orientFrameValues(isTotalOnly ? frame.totalCloud : frame.highCloud),
        width: frame.width,
        height: frame.height
      )
      let totalValues = softenedCloudValues(
        orientFrameValues(frame.totalCloud),
        width: frame.width,
        height: frame.height
      )
      lowCloudTexture = makeFloatTexture(
        values: lowValues,
        width: frame.width,
        height: frame.height,
        device: device
      )
      middleCloudTexture = makeFloatTexture(
        values: middleValues,
        width: frame.width,
        height: frame.height,
        device: device
      )
      highCloudTexture = makeFloatTexture(
        values: highValues,
        width: frame.width,
        height: frame.height,
        device: device
      )
      totalCloudTexture = makeFloatTexture(
        values: totalValues,
        width: frame.width,
        height: frame.height,
        device: device
      )
      let rainSource = makeRainTextureSource()
      rainTexture = makeFloatTexture(
        values: rainSource.values,
        width: rainSource.width,
        height: rainSource.height,
        device: device
      )
      cloudRainTexture = makeFloatTexture(
        values: expandedConvectiveCloudValues(
          rainSource.values,
          width: rainSource.width,
          height: rainSource.height
        ),
        width: rainSource.width,
        height: rainSource.height,
        device: device
      )
      if nowcastObservationWeight > 0,
         let observation,
         observation.cloudTopSignal.count == observation.width * observation.height {
        infraredTexture = makeFloatTexture(
          // Himawari is sampled on a 0.25 degree meteorological grid.  Feeding
          // those cells directly to a nonlinear density threshold exposes the
          // grid as square clouds from regional altitude.  The IR field is a
          // placement mask, so prefilter it once while the narrow JMA rain
          // field remains responsible for isolated convective towers.
          values: softenedCloudValues(
            observation.cloudTopSignal,
            width: observation.width,
            height: observation.height
          ),
          width: observation.width,
          height: observation.height,
          device: device
        )
      } else {
        infraredTexture = nil
      }
      if infraredTexture == nil {
        infraredTexture = makeFloatTexture(values: [0], width: 1, height: 1, device: device)
      }
      let gridCount = frame.width * frame.height
      if let fields = frame.verticalCloudFields, fields.isCompatible(count: gridCount) {
        rainWindTexture = makeWindTexture(
          uWind: orientFrameValues(fields.uWind700),
          vWind: orientFrameValues(fields.vWind700),
          width: frame.width,
          height: frame.height,
          device: device
        )
        vertical700Texture = makeVerticalGuidanceTexture(
          humidity: orientFrameValues(fields.relativeHumidity700),
          verticalVelocity: orientFrameValues(fields.verticalVelocity700),
          cloudCover: orientFrameValues(fields.cloudCover700),
          width: frame.width,
          height: frame.height,
          device: device
        )
        vertical500Texture = makeVerticalGuidanceTexture(
          humidity: orientFrameValues(fields.relativeHumidity500),
          verticalVelocity: orientFrameValues(fields.verticalVelocity500),
          cloudCover: orientFrameValues(fields.cloudCover500),
          width: frame.width,
          height: frame.height,
          device: device
        )
        vertical300Texture = makeVerticalGuidanceTexture(
          humidity: orientFrameValues(fields.relativeHumidity300),
          verticalVelocity: orientFrameValues(fields.verticalVelocity300),
          cloudCover: orientFrameValues(fields.cloudCover300),
          width: frame.width,
          height: frame.height,
          device: device
        )
        hasVerticalGuidance = vertical700Texture != nil
          && vertical500Texture != nil
          && vertical300Texture != nil
      } else {
        hasVerticalGuidance = false
        rainWindTexture = nil
      }
      if !hasVerticalGuidance {
        let neutral = makeSolidGuidanceTexture(device: device)
        vertical700Texture = neutral
        vertical500Texture = neutral
        vertical300Texture = neutral
      }
      if rainWindTexture == nil {
        rainWindTexture = makeSolidWindTexture(device: device)
      }
      if let mapImage, let cgImage = mapImage.cgImage {
        mapTexture = try? MTKTextureLoader(device: device).newTexture(
          cgImage: cgImage,
          options: [
            .SRGB: true,
            .origin: MTKTextureLoader.Origin.topLeft
          ]
        )
      }
      if mapTexture == nil {
        mapTexture = makeSolidMapTexture(device: device)
      }
      generateScalarTextureMipmaps()
      logStormMapping()
      sceneIsDirty = true
    }

    /// Produces a map-registered rain field for the shader. The ArcGIS
    /// atmosphere uses the live JMA nowcast at +0h; elsewhere the model field
    /// remains the fallback. Sampling in Web-Mercator map space keeps the
    /// streaks under the same terrain point at every camera pitch.
    private func makeRainTextureSource() -> (values: [Float], width: Int, height: Int) {
      let cacheToken = "\(frame.validTime.timeIntervalSince1970)|\(frame.forecastHour)|\(nowcast?.validTime.timeIntervalSince1970 ?? 0)"
      if let cachedRainTextureSource,
         cachedRainTextureSource.token == cacheToken {
        return (
          cachedRainTextureSource.values,
          cachedRainTextureSource.width,
          cachedRainTextureSource.height
        )
      }
      let modelValues = orientFrameValues(frame.precipitationMMH)
        .map { min(max($0 / 18, 0), 1) }
      guard compositionMode == .atmosphereOverlay,
            frame.forecastHour == 0,
            let nowcast,
            nowcast.width > 1,
            nowcast.height > 1,
            nowcast.rainSignal.count == nowcast.width * nowcast.height else {
        cachedRainTextureSource = RainTextureSource(
          token: cacheToken,
          values: modelValues,
          width: frame.width,
          height: frame.height
        )
        return (modelValues, frame.width, frame.height)
      }

      // The regional weather domain spans roughly 7,000 km. 320x240 widened
      // a one-to-several-kilometre JMA cell into a 20 km fog block. This keeps
      // isolated cumulonimbus cores distinct while remaining a small texture.
      let width = 720
      let height = 540
      let mapRect = Regional3DMapDomain.mapRect
      let latitudes = (0..<height).map { row in
        let amount = Double(row) / Double(max(height - 1, 1))
        return MKMapPoint(
          x: mapRect.midX,
          y: mapRect.minY + mapRect.height * amount
        ).coordinate.latitude
      }
      let longitudes = (0..<width).map { column in
        let amount = Double(column) / Double(max(width - 1, 1))
        return MKMapPoint(
          x: mapRect.minX + mapRect.width * amount,
          y: mapRect.midY
        ).coordinate.longitude
      }
      var values = [Float](repeating: 0, count: width * height)
#if DEBUG
      var maximumRain: Float = 0
      var activePixelCount = 0
#endif
      for row in 0..<height {
        let latitude = latitudes[row]
        for column in 0..<width {
          let longitude = longitudes[column]
          let rainMMH: Float
          if let signal = nowcast.signal(
            latitude: latitude,
            longitude: longitude
          ) {
            rainMMH = pow(min(max(signal, 0), 1), 1.75) * 85
          } else {
            rainMMH = modelRainMMH(
              latitude: latitude,
              longitude: longitude
            )
          }
          let normalizedRain = min(max(rainMMH / 18, 0), 1)
          values[row * width + column] = normalizedRain
#if DEBUG
          maximumRain = max(maximumRain, normalizedRain)
          if normalizedRain > 0.01 { activePixelCount += 1 }
#endif
        }
      }
#if DEBUG
      print(String(
        format: "Regional3D Metal JMA rain texture max %.3f active %d/%d",
        maximumRain,
        activePixelCount,
        values.count
      ))
#endif
      cachedRainTextureSource = RainTextureSource(
        token: cacheToken,
        values: values,
        width: width,
        height: height
      )
      return (values, width, height)
    }

    private func modelRainMMH(latitude: Double, longitude: Double) -> Float {
      guard frame.width > 1,
            frame.height > 1,
            frame.precipitationMMH.count == frame.width * frame.height else {
        return 0
      }
      let latitudeSpan = frame.latitudeLast - frame.latitudeFirst
      let longitudeSpan = frame.longitudeLast - frame.longitudeFirst
      guard abs(latitudeSpan) > 0.000_001,
            abs(longitudeSpan) > 0.000_001 else { return 0 }
      let rowPosition = (latitude - frame.latitudeFirst) / latitudeSpan
        * Double(frame.height - 1)
      let columnPosition = (longitude - frame.longitudeFirst) / longitudeSpan
        * Double(frame.width - 1)
      guard rowPosition >= 0,
            rowPosition <= Double(frame.height - 1),
            columnPosition >= 0,
            columnPosition <= Double(frame.width - 1) else { return 0 }
      let row = min(max(Int(rowPosition.rounded()), 0), frame.height - 1)
      let column = min(max(Int(columnPosition.rounded()), 0), frame.width - 1)
      return max(frame.precipitationMMH[row * frame.width + column], 0)
    }

    private func orientFrameValues(_ values: [Float]) -> [Float] {
      guard frame.latitudeLast > frame.latitudeFirst,
            values.count == frame.width * frame.height else {
        return values
      }
      var oriented = [Float](repeating: 0, count: values.count)
      for row in 0..<frame.height {
        let sourceStart = (frame.height - 1 - row) * frame.width
        let destinationStart = row * frame.width
        oriented.replaceSubrange(
          destinationStart..<(destinationStart + frame.width),
          with: values[sourceStart..<(sourceStart + frame.width)]
        )
      }
      return oriented
    }

    private func softenedCloudValues(_ values: [Float], width: Int, height: Int) -> [Float] {
      guard values.count == width * height, width > 2, height > 2 else {
        return values
      }
      // A separable five-tap Gaussian is intentionally used instead of the
      // former neighbourhood maximum.  Max propagation preserved the exact
      // rectangular source cell and was the main cause of the checkerboard
      // visible in the physical-device recording.
      let weights: [Float] = [1, 4, 6, 4, 1]
      let radius = 2
      var horizontal = [Float](repeating: 0, count: values.count)
      for y in 0..<height {
        for x in 0..<width {
          var sum: Float = 0
          for offset in -radius...radius {
            let sampleX = min(max(x + offset, 0), width - 1)
            sum += values[y * width + sampleX] * weights[offset + radius]
          }
          horizontal[y * width + x] = sum / 16
        }
      }
      var softened = [Float](repeating: 0, count: values.count)
      for y in 0..<height {
        for x in 0..<width {
          var sum: Float = 0
          for offset in -radius...radius {
            let sampleY = min(max(y + offset, 0), height - 1)
            sum += horizontal[sampleY * width + x] * weights[offset + radius]
          }
          let blurred = sum / 16
          let original = values[y * width + x]
          softened[y * width + x] = min(max(original * 0.12 + blurred * 0.88, 0), 1)
        }
      }
      return softened
    }

    /// Expands only the cloud-generating moisture around a JMA rain core.
    /// Precipitation rendering keeps the original texture, so rain does not
    /// move or cover a larger area. At the 720x540 nowcast resolution this
    /// produces an approximately 20--30 km convective envelope.
    private func expandedConvectiveCloudValues(
      _ values: [Float],
      width: Int,
      height: Int
    ) -> [Float] {
      guard values.count == width * height, width > 2, height > 2 else {
        return values
      }
      let attenuation: [Float] = [0.62, 1.0, 0.62]
      let radius = 1
      var horizontal = [Float](repeating: 0, count: values.count)
      for y in 0..<height {
        for x in 0..<width {
          var spread: Float = 0
          for offset in -radius...radius {
            let sampleX = min(max(x + offset, 0), width - 1)
            spread = max(
              spread,
              values[y * width + sampleX] * attenuation[offset + radius]
            )
          }
          horizontal[y * width + x] = spread
        }
      }
      var expanded = [Float](repeating: 0, count: values.count)
      for y in 0..<height {
        for x in 0..<width {
          var spread: Float = 0
          for offset in -radius...radius {
            let sampleY = min(max(y + offset, 0), height - 1)
            spread = max(
              spread,
              horizontal[sampleY * width + x] * attenuation[offset + radius]
            )
          }
          let original = values[y * width + x]
          expanded[y * width + x] = min(max(max(original, spread), 0), 1)
        }
      }
      return expanded
    }

    private func generateScalarTextureMipmaps() {
      guard let commandQueue,
            let commandBuffer = commandQueue.makeCommandBuffer(),
            let encoder = commandBuffer.makeBlitCommandEncoder() else { return }
      let textures = [
        lowCloudTexture,
        middleCloudTexture,
        highCloudTexture,
        totalCloudTexture,
        rainTexture,
        cloudRainTexture,
        infraredTexture
      ]
      for texture in textures.compactMap({ $0 }) where texture.mipmapLevelCount > 1 {
        encoder.generateMipmaps(for: texture)
      }
      encoder.endEncoding()
      commandBuffer.commit()
    }

    private func logStormMapping() {
      #if DEBUG
      guard let cycloneCandidate else { return }
      let position = Regional3DMapDomain.position(
        latitude: cycloneCandidate.latitude,
        longitude: cycloneCandidate.longitude
      )
      let u = position.x / Regional3DMapDomain.planeWidth + 0.5
      let v = position.y / Regional3DMapDomain.planeDepth + 0.5
      let source = cycloneCandidate.isOfficial ? "official" : "model-vortex"
      print(String(
        format: "[ExtremeWeather][Regional3D] Metal storm source=%@ lat=%.3f lon=%.3f world=(%.4f, %.4f) uv=(%.4f, %.4f)",
        source,
        cycloneCandidate.latitude,
        cycloneCandidate.longitude,
        position.x,
        position.y,
        u,
        v
      ))
      #endif
    }

    private func makeFloatTexture(values: [Float], width: Int, height: Int, device: MTLDevice) -> MTLTexture? {
      guard values.count == width * height, width > 0, height > 0 else { return nil }
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        // R16 is filterable on every supported Apple GPU and halves weather
        // bandwidth.  Mip levels prevent a 0.25 degree source cell from
        // aliasing into a large square when viewed hundreds of kilometres up.
        pixelFormat: .r16Float,
        width: width,
        height: height,
        mipmapped: width > 1 && height > 1
      )
      descriptor.usage = [.shaderRead]
      guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
      let clamped = values.map { Float16(min(max($0, 0), 1)) }
      clamped.withUnsafeBytes { bytes in
        texture.replace(
          region: MTLRegionMake2D(0, 0, width, height),
          mipmapLevel: 0,
          withBytes: bytes.baseAddress!,
          bytesPerRow: width * MemoryLayout<Float16>.stride
        )
      }
      return texture
    }

    private func makeVerticalGuidanceTexture(
      humidity: [Float],
      verticalVelocity: [Float],
      cloudCover: [Float],
      width: Int,
      height: Int,
      device: MTLDevice
    ) -> MTLTexture? {
      let count = width * height
      guard humidity.count == count,
            verticalVelocity.count == count,
            cloudCover.count == count,
            count > 0 else {
        return nil
      }
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba32Float,
        width: width,
        height: height,
        mipmapped: false
      )
      descriptor.usage = [.shaderRead]
      guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
      var pixels = [Float](repeating: 0, count: count * 4)
      for index in 0..<count {
        pixels[index * 4] = min(max(humidity[index], 0), 1)
        pixels[index * 4 + 1] = min(max(-verticalVelocity[index] / 1.5, 0), 1)
        pixels[index * 4 + 2] = min(max(cloudCover[index], 0), 1)
        pixels[index * 4 + 3] = 1
      }
      pixels.withUnsafeBytes { bytes in
        texture.replace(
          region: MTLRegionMake2D(0, 0, width, height),
          mipmapLevel: 0,
          withBytes: bytes.baseAddress!,
          bytesPerRow: width * MemoryLayout<Float>.stride * 4
        )
      }
      return texture
    }

    private func makeWindTexture(
      uWind: [Float],
      vWind: [Float],
      width: Int,
      height: Int,
      device: MTLDevice
    ) -> MTLTexture? {
      let count = width * height
      guard uWind.count == count, vWind.count == count, count > 0 else { return nil }
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rg32Float,
        width: width,
        height: height,
        mipmapped: false
      )
      descriptor.usage = [.shaderRead]
      guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
      var pixels = [Float](repeating: 0, count: count * 2)
      for index in 0..<count {
        pixels[index * 2] = uWind[index]
        pixels[index * 2 + 1] = vWind[index]
      }
      pixels.withUnsafeBytes { bytes in
        texture.replace(
          region: MTLRegionMake2D(0, 0, width, height),
          mipmapLevel: 0,
          withBytes: bytes.baseAddress!,
          bytesPerRow: width * MemoryLayout<Float>.stride * 2
        )
      }
      return texture
    }

    private func makeSolidWindTexture(device: MTLDevice) -> MTLTexture? {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rg32Float,
        width: 1,
        height: 1,
        mipmapped: false
      )
      guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
      var pixel: [Float] = [0, 0]
      texture.replace(
        region: MTLRegionMake2D(0, 0, 1, 1),
        mipmapLevel: 0,
        withBytes: &pixel,
        bytesPerRow: MemoryLayout<Float>.stride * 2
      )
      return texture
    }

    private func makeSolidGuidanceTexture(device: MTLDevice) -> MTLTexture? {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba32Float,
        width: 1,
        height: 1,
        mipmapped: false
      )
      guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
      var pixel: [Float] = [0.5, 0, 0.5, 1]
      texture.replace(
        region: MTLRegionMake2D(0, 0, 1, 1),
        mipmapLevel: 0,
        withBytes: &pixel,
        bytesPerRow: MemoryLayout<Float>.stride * 4
      )
      return texture
    }

    private func makeSolidMapTexture(device: MTLDevice) -> MTLTexture? {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba8Unorm,
        width: 1,
        height: 1,
        mipmapped: false
      )
      guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
      var pixel: [UInt8] = [10, 82, 142, 255]
      texture.replace(
        region: MTLRegionMake2D(0, 0, 1, 1),
        mipmapLevel: 0,
        withBytes: &pixel,
        bytesPerRow: 4
      )
      return texture
    }

    private func makeUniforms(drawableSize: CGSize) -> Uniforms {
      let target = cameraMode == .overview
        ? SIMD3<Float>(overviewFocus.x, 0.04, overviewFocus.y)
        : SIMD3<Float>(focus.x, 0.09, focus.y)
      let horizontal = cos(pitch) * distance
      let fallbackCameraPosition = target + SIMD3<Float>(
        sin(yaw) * horizontal,
        sin(pitch) * distance,
        cos(yaw) * horizontal
      )
      let fallbackForward = simd_normalize(target - fallbackCameraPosition)
      let worldUp = SIMD3<Float>(0, 1, 0)
      let fallbackRight = simd_normalize(simd_cross(fallbackForward, worldUp))
      let fallbackUp = simd_normalize(simd_cross(fallbackRight, fallbackForward))
      let fallbackFov: Float = switch cameraMode {
      case .overview: 0.42
      case .flight: 0.52
      case .cloud: 0.66
      }
      let compositeSnapshot = compositeCameraState?.snapshot()
      let usesCompositeCamera = compositionMode == .atmosphereOverlay
        && compositeSnapshot?.isValid == true
      let cameraPosition = usesCompositeCamera
        ? compositeSnapshot!.position
        : fallbackCameraPosition
      let forward = usesCompositeCamera
        ? compositeSnapshot!.forward
        : fallbackForward
      let right = usesCompositeCamera
        ? compositeSnapshot!.right
        : fallbackRight
      let up = usesCompositeCamera
        ? compositeSnapshot!.up
        : fallbackUp
      let drawableAspect = Float(drawableSize.width / max(drawableSize.height, 1))
      let fov: Float
      if usesCompositeCamera {
        let snapshot = compositeSnapshot!
        // ArcGIS reports horizontal FOV, whereas the shader expects the
        // vertical tan-half-angle and derives horizontal FOV from aspect.
        fov = snapshot.usesHorizontalFov
          ? snapshot.fovScale / max(drawableAspect, 0.1)
          : snapshot.fovScale
      } else {
        fov = fallbackFov
      }
      let cameraDistance = usesCompositeCamera
        ? compositeSnapshot!.distance
        : distance
      let budget = renderBudget
      let steps = budget.raySteps
      let usesVerticalGuidance = quality == .detailed
        && budget.usesDensityShadow
        && hasVerticalGuidance
      // The wide-area map spans thousands of kilometres while the cloud
      // volume represents only the lower atmosphere. Keep the visual
      // exaggeration useful from overview, then reduce it as the camera moves
      // close so cloud tops do not become kilometre-wide vertical walls.
      let defaultCameraVerticalCompression: Float = switch cameraMode {
      case .overview:
        0.34
      case .flight, .cloud:
        min(max(cameraDistance / 4.2, 0.14), 0.38)
      }
      // Preserve the old 0.26 floor for RealityKit. ArcGIS supplies a much
      // thinner physical-height override so its clouds remain registered to
      // the globe while zooming through regional and high-altitude views.
      let cameraVerticalCompression = if usesCompositeCamera,
        let override = compositeSnapshot!.verticalCompressionOverride {
        override
      } else {
        max(defaultCameraVerticalCompression, 0.26)
      }
      let stormParameters: SIMD4<Float>
#if DEBUG
      let debugArguments = ProcessInfo.processInfo.arguments
      let debugStormParameters: SIMD4<Float>?
      if debugArguments.contains("--regional3d-density-alpha-debug") {
        debugStormParameters = SIMD4<Float>(0, 0, 0, -2)
      } else if debugArguments.contains("--regional3d-density-debug") {
        // Keep the whole diagnostic cumulonimbus inside the frame. At the
        // former distance the camera was effectively inside its crown, which
        // made even a correctly sculpted volume look like a flat fog bank.
        let diagnosticCenter = cameraPosition + forward * 0.040
        debugStormParameters = SIMD4<Float>(
          diagnosticCenter.x,
          diagnosticCenter.z,
          0.105,
          -1
        )
      } else {
        debugStormParameters = nil
      }
      let stormDebugFlag: Float = debugArguments.contains("--regional3d-storm-debug") ? 1 : 0
#else
      let debugStormParameters: SIMD4<Float>? = nil
      let stormDebugFlag: Float = 0
#endif
      if let debugStormParameters {
        stormParameters = debugStormParameters
      } else if let cycloneCandidate {
        let stormPosition = Regional3DMapDomain.position(
          latitude: cycloneCandidate.latitude,
          longitude: cycloneCandidate.longitude
        )
        // The public Build Week route passes this flag explicitly. Relying on
        // a marker-title prefix made the Release renderer silently fall back
        // to ordinary model clouds when presentation state was rebuilt.
        let isBuildWeekStorm = usesBuildWeekStormVolume
          || cycloneCandidate.markerTitle?.hasPrefix("BuildWeek") == true
        stormParameters = SIMD4<Float>(
          stormPosition.x,
          stormPosition.y,
          // Analytic storm geometry uses Z as its vertical center; ordinary
          // cyclone markers continue to carry confidence in this slot.
          isBuildWeekStorm ? 0.105 : cycloneCandidate.confidence,
          isBuildWeekStorm
            ? 4
            : (cycloneCandidate.markerTitle?.hasPrefix("デモ") == true
              ? 3
              : (cycloneCandidate.isOfficial ? 2 : 1))
        )
      } else {
        stormParameters = .zero
      }
      return Uniforms(
        resolutionAndPlane: SIMD4<Float>(
          Float(drawableSize.width),
          Float(drawableSize.height),
          Regional3DMapDomain.planeWidth,
          Regional3DMapDomain.planeDepth
        ),
        cameraPositionAndFov: SIMD4<Float>(cameraPosition.x, cameraPosition.y, cameraPosition.z, fov),
        cameraForwardAndMode: SIMD4<Float>(
          forward.x,
          forward.y,
          forward.z,
          frame.cloudLayerMode == .totalOnly ? 1 : 0
        ),
        cameraRightAndClouds: SIMD4<Float>(right.x, right.y, right.z, showsClouds ? 1 : 0),
        cameraUpAndRain: SIMD4<Float>(up.x, up.y, up.z, showsPrecipitation ? 1 : 0),
        cloudParameters: SIMD4<Float>(
          steps,
          (usesVerticalGuidance ? 1 : 0) + (cameraMode == .overview ? 2 : 0),
          stormDebugFlag,
          nowcastObservationWeight
        ),
        stormParameters: stormParameters,
        verticalParameters: SIMD4<Float>(
          verticalScale.multiplier,
          budget.usesDensityShadow ? 1 : 0,
          cameraVerticalCompression,
          compositionMode == .atmosphereOverlay ? 1 : 0
        ),
        animationParameters: SIMD4<Float>(
          Float(CACurrentMediaTime() - animationStart),
          lightDirection.x,
          lightDirection.y,
          lightDirection.z
        )
      )
    }

    private static func solarLightDirection(for date: Date) -> SIMD3<Float> {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
      let components = calendar.dateComponents(
        [.hour, .minute, .second, .day, .month, .year],
        from: date
      )
      let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 172
      let utcHour = Double(components.hour ?? 3)
        + Double(components.minute ?? 0) / 60
        + Double(components.second ?? 0) / 3_600
      let radians = Double.pi / 180
      let latitude = 35.0 * radians
      let declination = 23.44
        * sin(2 * Double.pi * Double(284 + dayOfYear) / 365)
        * radians
      // The 100E...170E domain is visually centred near Japan (135E).
      let localSolarHour = utcHour + 135.0 / 15.0
      let hourAngle = (localSolarHour - 12) * 15 * radians
      let east = -cos(declination) * sin(hourAngle)
      let north = cos(latitude) * sin(declination)
        - sin(latitude) * cos(declination) * cos(hourAngle)
      let solarUp = sin(latitude) * sin(declination)
        + cos(latitude) * cos(declination) * cos(hourAngle)
      // The public terrain imagery is a daylight basemap. A below-horizon
      // direction would create kilometre-long black fins across that daytime
      // scene, so night frames use a stable editorial daylight key. Actual
      // daylight frames retain their time-dependent direction.
      if solarUp <= 0.08 {
        return simd_normalize(SIMD3<Float>(-0.48, 0.72, -0.30))
      }
      let visualUp = max(solarUp, 0.38)
      return simd_normalize(SIMD3<Float>(
        Float(east),
        Float(visualUp),
        Float(-north)
      ))
    }

    private static func presentationDaylightDate(for date: Date) -> Date {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3_600) ?? .gmt
      var components = calendar.dateComponents([.year, .month, .day], from: date)
      components.hour = 12
      components.minute = 15
      components.second = 0
      return calendar.date(from: components) ?? date
    }

    private func makeRenderToken() -> String {
      let rainNowcastToken = nowcast.map {
        String($0.validTime.timeIntervalSince1970)
      } ?? "no-rain-nowcast"
      let infraredToken = observation.map {
        String($0.validTime.timeIntervalSince1970)
      } ?? "no-ir"
      let flightCoordinateToken = preferredFlightCoordinate.map {
        "\($0.latitude),\($0.longitude)"
      } ?? "no-flight-coordinate"
      let cycloneToken = cycloneCandidate.map {
        "\($0.latitude),\($0.longitude),\($0.isOfficial)"
      } ?? "no-cyclone"
      let mapToken = mapImage.map {
        String(ObjectIdentifier($0).hashValue)
      } ?? "no-map"
      let components: [String] = [
        String(frame.forecastHour),
        String(frame.validTime.timeIntervalSince1970),
        frame.cloudLayerMode == .totalOnly ? "total" : "layers",
        quality.rawValue,
        showsClouds ? "cloud" : "no-cloud",
        showsObservation ? "observation" : "no-observation",
        showsPrecipitation ? "rain" : "no-rain",
        String(format: "nowcast-%.3f", nowcastObservationWeight),
        rainNowcastToken,
        frame.verticalCloudFields == nil ? "no-vertical" : "vertical",
        verticalScale.rawValue,
        infraredToken,
        flightCoordinateToken,
        cycloneToken,
        usesBuildWeekStormVolume ? "buildweek-volume" : "standard-volume",
        mapToken
      ]
      return components.joined(separator: "|")
    }

    private func resetCamera() {
      switch cameraMode {
      case .overview:
        distance = 3.25
        yaw = 0
        pitch = 0.56
        overviewFocus = .zero
      case .flight:
        distance = 1.05
        yaw = 0.48
        pitch = 0.30
      case .cloud:
        distance = 0.16
        yaw = 0.48
        pitch = 0.05
      }
      publishCameraState()
      publishMapDetailPreference()
      updateAutomaticZoomActivity(resetMotion: true)
    }

    private func installAutomaticZoom() {
      let displayLink = CADisplayLink(target: self, selector: #selector(advanceAutomaticZoom(_:)))
      displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
      displayLink.isPaused = true
      displayLink.add(to: .main, forMode: .common)
      automaticZoomDisplayLink = displayLink
    }

    private func updateAutomaticZoomActivity(resetMotion: Bool = false) {
      let shouldRun = !renderingIsSuspended
        && cameraMode == .flight
        && preferredFlightCoordinate != nil
      if shouldRun, resetMotion || !automaticZoomIsActive {
        let timestamp = CACurrentMediaTime()
        automaticZoomMotion.reset(distance: distance, at: timestamp)
        automaticOrbitMotion.reset(at: timestamp)
        #if DEBUG
        print(String(
          format: "[ExtremeWeather][Regional3D] Metal GPS flight orbit speed=%.3f rad/s",
          automaticOrbitMotion.angularVelocity
        ))
        #endif
      }
      automaticZoomIsActive = shouldRun
      automaticZoomDisplayLink?.isPaused = !shouldRun
    }

    @objc private func advanceAutomaticZoom(_ displayLink: CADisplayLink) {
      guard automaticZoomIsActive else { return }
      let yawDelta = automaticOrbitMotion.yawDelta(at: displayLink.timestamp)
      if yawDelta != 0 {
        yaw += yawDelta
      }
      let step = automaticZoomMotion.step(
        at: displayLink.timestamp,
        currentDistance: distance
      )
      distance = step.distance
      #if DEBUG
      if let target = step.startedTarget, let duration = step.duration {
        print(String(
          format: "[ExtremeWeather][Regional3D] Metal GPS flight zoom target=%.2f duration=%.1fs",
          target,
          duration
        ))
      }
      #endif
      requestSceneRedraw()
    }

    private func installGestures(in view: MTKView) {
      let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
      pan.minimumNumberOfTouches = 1
      pan.maximumNumberOfTouches = 1
      pan.delegate = self
      view.addGestureRecognizer(pan)
      let tilt = UIPanGestureRecognizer(target: self, action: #selector(handleTilt(_:)))
      tilt.minimumNumberOfTouches = 2
      tilt.maximumNumberOfTouches = 2
      tilt.delegate = self
      view.addGestureRecognizer(tilt)
      let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
      pinch.delegate = self
      view.addGestureRecognizer(pinch)
      let rotation = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))
      rotation.delegate = self
      view.addGestureRecognizer(rotation)
      let reset = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
      reset.numberOfTapsRequired = 2
      reset.delegate = self
      view.addGestureRecognizer(reset)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
      guard let view else { return }
      let translation = recognizer.translation(in: view)
      recognizer.setTranslation(.zero, in: view)
      if automaticZoomIsActive {
        automaticOrbitMotion.pause(at: CACurrentMediaTime(), duration: 3.5)
      }
      let scale = max(distance, cameraMode == .overview ? 1.0 : 0.38) * 0.00085
      let right = SIMD2<Float>(cos(yaw), -sin(yaw))
      let forward = SIMD2<Float>(sin(yaw), cos(yaw))
      if cameraMode == .overview {
        overviewFocus -= right * Float(translation.x) * scale
        overviewFocus -= forward * Float(translation.y) * scale
        overviewFocus.x = min(
          max(overviewFocus.x, -Regional3DMapDomain.planeWidth * 0.44),
          Regional3DMapDomain.planeWidth * 0.44
        )
        overviewFocus.y = min(
          max(overviewFocus.y, -Regional3DMapDomain.planeDepth * 0.44),
          Regional3DMapDomain.planeDepth * 0.44
        )
      } else {
        focus -= right * Float(translation.x) * scale
        focus -= forward * Float(translation.y) * scale
        focus.x = min(
          max(focus.x, -Regional3DMapDomain.planeWidth * 0.44),
          Regional3DMapDomain.planeWidth * 0.44
        )
        focus.y = min(
          max(focus.y, -Regional3DMapDomain.planeDepth * 0.44),
          Regional3DMapDomain.planeDepth * 0.44
        )
      }
      requestSceneRedraw()
    }

    @objc private func handleTilt(_ recognizer: UIPanGestureRecognizer) {
      guard let view else { return }
      let translation = recognizer.translation(in: view)
      recognizer.setTranslation(.zero, in: view)
      if automaticZoomIsActive {
        automaticOrbitMotion.pause(at: CACurrentMediaTime(), duration: 3.5)
      }
      yaw -= Float(translation.x) * 0.0032
      let minimumPitch: Float = cameraMode == .overview ? 0.20 : 0.025
      let maximumPitch: Float = cameraMode == .overview ? 1.22 : 1.20
      pitch = min(max(pitch - Float(translation.y) * 0.0035, minimumPitch), maximumPitch)
      if recognizer.state == .ended || recognizer.state == .cancelled {
        publishCameraState()
      }
      requestSceneRedraw()
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
      let minimum: Float = cameraMode == .overview ? 1.20 : 0.10
      distance = min(max(distance / Float(recognizer.scale), minimum), 5.8)
      recognizer.scale = 1
      if recognizer.state == .ended || recognizer.state == .cancelled {
        publishCameraState()
        publishMapDetailPreference()
      }
      if automaticZoomIsActive {
        let timestamp = CACurrentMediaTime()
        automaticZoomMotion.reset(
          distance: distance,
          at: timestamp,
          delay: 3.5
        )
        automaticOrbitMotion.pause(at: timestamp, duration: 3.5)
      }
      requestSceneRedraw()
    }

    @objc private func handleRotation(_ recognizer: UIRotationGestureRecognizer) {
      if automaticZoomIsActive {
        automaticOrbitMotion.pause(at: CACurrentMediaTime(), duration: 3.5)
      }
      yaw -= Float(recognizer.rotation)
      recognizer.rotation = 0
      if recognizer.state == .ended || recognizer.state == .cancelled {
        publishCameraState()
      }
      requestSceneRedraw()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      resetCamera()
      requestSceneRedraw()
    }

    private func applyZoom(direction: Float) {
      let minimum: Float = cameraMode == .overview ? 1.20 : 0.10
      let maximum: Float = cameraMode == .overview ? 5.8 : 2.4
      let factor: Float = direction > 0 ? 0.78 : 1.28
      distance = min(max(distance * factor, minimum), maximum)
      publishCameraState()
      publishMapDetailPreference()
      requestSceneRedraw()
    }

    private func requestSceneRedraw() {
      sceneIsDirty = true
      view?.setNeedsDisplay()
    }

    private func publishMapDetailPreference() {
      let shouldUseDetail = cameraMode == .overview && distance < 2.25
      let generation = publicationGeneration
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        guard self.publicationGeneration == generation else { return }
        if self.detailedMapBinding.wrappedValue != shouldUseDetail {
          self.detailedMapBinding.wrappedValue = shouldUseDetail
        }
      }
    }

    private func publishCameraState() {
      let publishedYaw = yaw
      let publishedDistance = distance
      let generation = publicationGeneration
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        guard self.publicationGeneration == generation else { return }
        if self.cameraYawBinding.wrappedValue != publishedYaw {
          self.cameraYawBinding.wrappedValue = publishedYaw
        }
        if self.cameraDistanceBinding.wrappedValue != publishedDistance {
          self.cameraDistanceBinding.wrappedValue = publishedDistance
        }
      }
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      let isPinchRotationPair =
        (gestureRecognizer is UIPinchGestureRecognizer
          && otherGestureRecognizer is UIRotationGestureRecognizer)
        || (gestureRecognizer is UIRotationGestureRecognizer
          && otherGestureRecognizer is UIPinchGestureRecognizer)
      return isPinchRotationPair
    }

    private static func makeCloudFocus(
      frame: RegionalWeatherFrame,
      cycloneFocus: RegionalTropicalCycloneCandidate?,
      preferredCoordinate: CLLocationCoordinate2D?
    ) -> SIMD2<Float> {
      if let preferredCoordinate {
        return Regional3DMapDomain.position(
          latitude: preferredCoordinate.latitude,
          longitude: preferredCoordinate.longitude
        )
      }
      if let cyclone = cycloneFocus {
        return Regional3DMapDomain.position(
          latitude: cyclone.latitude,
          longitude: cyclone.longitude
        )
      }
      let values = frame.totalCloud
      guard values.count == frame.width * frame.height else {
        return Regional3DMapDomain.position(latitude: 35.5, longitude: 136.0)
      }
      var bestScore: Float = -1
      var bestRow = frame.height / 2
      var bestColumn = frame.width / 2
      let rowStep = max(frame.height / 36, 1)
      let columnStep = max(frame.width / 44, 1)
      for row in stride(from: 0, to: frame.height, by: rowStep) {
        for column in stride(from: 0, to: frame.width, by: columnStep) {
          let cloud = min(max(values[row * frame.width + column], 0), 1)
          let latitude = frame.latitude(forRow: row)
          let tropicalBias: Float = (5...32).contains(latitude) ? 0.08 : 0
          let rain = frame.precipitationMMH.count == values.count
            ? min(frame.precipitationMMH[row * frame.width + column] / 8, 1) * 0.16
            : 0
          let score = cloud + tropicalBias + rain
          if score > bestScore {
            bestScore = score
            bestRow = row
            bestColumn = column
          }
        }
      }
      return Regional3DMapDomain.position(
        latitude: frame.latitude(forRow: bestRow),
        longitude: frame.longitude(forColumn: bestColumn)
      )
    }
  }
}

struct Regional3DMetalAtmosphereOverlay: UIViewRepresentable {
  var frame: RegionalWeatherFrame
  var cycloneFocus: RegionalTropicalCycloneCandidate?
  var observation: RegionalHimawariObservation?
  var nowcast: RegionalJMANowcastObservation?
  var quality: Regional3DRenderQuality
  var showsClouds: Bool
  var showsObservation: Bool
  var showsPrecipitation: Bool
  var cameraMode: Regional3DCameraMode
  var verticalScale: Regional3DVerticalScale
  var nowcastObservationWeight: Float
  var usesBuildWeekStormVolume = false
  var interactionIsActive = false
  var isRenderingSuspended = false
  var compositeCameraState: Regional3DCompositeCameraState

  func makeCoordinator() -> Regional3DMetalVolumeView.Renderer {
    Regional3DMetalVolumeView.Renderer(
      frame: frame,
      cycloneFocus: cycloneFocus,
      observation: observation,
      nowcast: nowcast,
      mapImage: nil,
      quality: quality,
      showsClouds: showsClouds,
      showsObservation: showsObservation,
      showsPrecipitation: showsPrecipitation,
      cameraMode: cameraMode,
      preferredFlightCoordinate: nil,
      cameraResetToken: 0,
      cameraZoomCommand: 0,
      cameraZoomDirection: 0,
      verticalScale: verticalScale,
      nowcastObservationWeight: nowcastObservationWeight,
      usesBuildWeekStormVolume: usesBuildWeekStormVolume,
      cameraYawBinding: .constant(0),
      cameraDistanceBinding: .constant(0),
      detailedMapBinding: .constant(false),
      compositionMode: .atmosphereOverlay,
      compositeCameraState: compositeCameraState
    )
  }

  func makeUIView(context: Context) -> MTKView {
    let view = MTKView()
    view.device = MTLCreateSystemDefaultDevice()
    view.colorPixelFormat = .bgra8Unorm
    view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    view.isOpaque = false
    view.backgroundColor = .clear
    view.layer.isOpaque = false
    view.isAccessibilityElement = false
    view.accessibilityElementsHidden = true
    view.accessibilityViewIsModal = false
    view.framebufferOnly = true
    view.isPaused = isRenderingSuspended
    view.isHidden = isRenderingSuspended
    view.enableSetNeedsDisplay = false
    view.preferredFramesPerSecond = 15
    view.layer.magnificationFilter = .linear
    view.layer.minificationFilter = .linear
    view.delegate = context.coordinator
    context.coordinator.configure(view: view)
    context.coordinator.setRenderingSuspended(isRenderingSuspended, view: view)
    return view
  }

  func updateUIView(_ uiView: MTKView, context: Context) {
    // This explicit input makes SwiftUI refresh the renderer budget when an
    // external ArcGIS camera settles, even though the camera snapshot itself
    // is a lock-protected reference rather than Observable state.
    _ = interactionIsActive
    context.coordinator.setRenderingSuspended(isRenderingSuspended, view: uiView)
    guard !isRenderingSuspended else { return }
    context.coordinator.update(
      frame: frame,
      cycloneFocus: cycloneFocus,
      observation: observation,
      nowcast: nowcast,
      mapImage: nil,
      quality: quality,
      showsClouds: showsClouds,
      showsObservation: showsObservation,
      showsPrecipitation: showsPrecipitation,
      cameraMode: cameraMode,
      preferredFlightCoordinate: nil,
      cameraResetToken: 0,
      cameraZoomCommand: 0,
      cameraZoomDirection: 0,
      verticalScale: verticalScale,
      nowcastObservationWeight: nowcastObservationWeight,
      usesBuildWeekStormVolume: usesBuildWeekStormVolume,
      view: uiView
    )
  }

  static func dismantleUIView(
    _ uiView: MTKView,
    coordinator: Regional3DMetalVolumeView.Renderer
  ) {
    uiView.delegate = nil
    coordinator.dismantle()
  }
}
