#if !canImport(ArcGIS)
import SwiftUI

/// iOS 16 device-build fallback. ArcGIS Maps SDK for Swift 200.8 requires
/// iOS 17, while the integrated Unity ArcGIS runtime remains available.
struct Regional3DArcGISSceneView: View {
  let target: Regional3DAppleMapTarget
  let frame: RegionalWeatherFrame
  let cycloneFocus: RegionalTropicalCycloneCandidate?
  let observation: RegionalHimawariObservation?
  let nowcast: RegionalJMANowcastObservation?
  let quality: Regional3DRenderQuality
  let showsClouds: Bool
  let showsPrecipitation: Bool
  let nowcastObservationWeight: Float
  let isDemoWeather: Bool
  let usesBuildWeekStormVolume: Bool
  let demoTitle: String?

  @Environment(\.dismiss) private var dismiss

  var body: some View {
    ZStack {
      LinearGradient(
        colors: [.black, Color(red: 0.05, green: 0.12, blue: 0.20)],
        startPoint: .top,
        endPoint: .bottom
      )
      .ignoresSafeArea()

      VStack(spacing: 18) {
        Image(systemName: "globe.asia.australia.fill")
          .font(.system(size: 54))
          .foregroundStyle(.cyan)
        Text("Unity ArcGIS 3Dを使用してください")
          .font(.title3.bold())
        Text("この端末のiOS 16.2ではSwift版ArcGIS 200.8を利用できません。3D操作からUnity Live 3D／荒天リプレイを開くと、地形・俯瞰・雲中飛行を確認できます。")
          .font(.subheadline)
          .multilineTextAlignment(.center)
          .foregroundStyle(.secondary)
      }
      .padding(32)
    }
    .overlay(alignment: .topLeading) {
      Button {
        dismiss()
      } label: {
        Image(systemName: "xmark")
          .font(.title2.bold())
          .padding(16)
          .background(.ultraThinMaterial, in: Circle())
      }
      .padding()
      .accessibilityLabel("ArcGIS案内を閉じる")
    }
  }
}
#endif
