import SwiftUI
import UIKit

struct AppView: View {
  @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.japanese.rawValue
  @State private var selectedTab: AppTab = {
    let startTab = ProcessInfo.processInfo.environment["EXTREMEWEATHER_DEBUG_START_TAB"]?.lowercased()
    if startTab == "analysis" { return .analysis }
    if startTab == "regional3d" || ProcessInfo.processInfo.arguments.contains("--start-regional3d") { return .regional3D }
    if startTab == "wind" || ProcessInfo.processInfo.arguments.contains("--start-wind") { return .wind }
    if startTab == "alerts" || ProcessInfo.processInfo.arguments.contains("--start-alerts") { return .alerts }
    if startTab == "briefing" || ProcessInfo.processInfo.arguments.contains("--start-briefing") { return .briefing }
    if startTab == "quality" || ProcessInfo.processInfo.arguments.contains("--start-quality") { return .quality }
    return .home
  }()

  var body: some View {
    let language = AppLanguage(rawValue: appLanguageRaw) ?? .japanese

    TabView(selection: $selectedTab) {
      ForEach(AppTab.allCases) { tab in
        NavigationStack {
          tab.content(selectedTab: $selectedTab)
        }
        .tabItem { tab.label(language: language) }
        .tag(tab)
      }
    }
    .background(MoreTabTitleLocalizer(title: language == .english ? "More" : "その他"))
    .environment(\.locale, Locale(identifier: language.localeIdentifier))
    .task {
      await ExtremeWeatherNotificationCoordinator.reevaluateAtLaunch()
    }
  }
}

enum AppLanguage: String, CaseIterable, Identifiable {
  case japanese = "ja"
  case english = "en"

  var id: String { rawValue }
  var localeIdentifier: String { rawValue }
  var displayName: String {
    switch self {
    case .japanese: "日本語"
    case .english: "English"
    }
  }
}

private struct MoreTabTitleLocalizer: UIViewControllerRepresentable {
  var title: String

  func makeUIViewController(context: Context) -> UIViewController {
    LocalizerViewController(titleText: title)
  }

  func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
    guard let controller = uiViewController as? LocalizerViewController else {
      return
    }
    controller.titleText = title
    controller.updateMoreTitle()
  }

  private final class LocalizerViewController: UIViewController {
    var titleText: String

    init(titleText: String) {
      self.titleText = titleText
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("未実装")
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      updateMoreTitle()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      updateMoreTitle()
    }

    override func didMove(toParent parent: UIViewController?) {
      super.didMove(toParent: parent)
      updateMoreTitle()
    }

    func updateMoreTitle() {
      DispatchQueue.main.async { [weak self] in
        self?.applyMoreTitle()
      }
    }

    private func applyMoreTitle() {
      for tabBarController in tabBarControllers() {
        tabBarController.tabBar.items?.last?.title = titleText
        tabBarController.moreNavigationController.title = titleText
        tabBarController.moreNavigationController.tabBarItem.title = titleText
        tabBarController.moreNavigationController.navigationBar.topItem?.title = titleText
      }
    }

    private func tabBarControllers() -> [UITabBarController] {
      var controllers: [UITabBarController] = []
      if let nearest = nearestTabBarController() {
        controllers.append(nearest)
      }

      let windowControllers = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
        .compactMap(\.rootViewController)
        .flatMap(Self.collectTabBarControllers)

      for controller in windowControllers where !controllers.contains(where: { $0 === controller }) {
        controllers.append(controller)
      }
      return controllers
    }

    private static func collectTabBarControllers(from root: UIViewController) -> [UITabBarController] {
      var controllers: [UITabBarController] = []
      if let tabBarController = root as? UITabBarController {
        controllers.append(tabBarController)
      }
      for child in root.children {
        controllers.append(contentsOf: collectTabBarControllers(from: child))
      }
      if let presented = root.presentedViewController {
        controllers.append(contentsOf: collectTabBarControllers(from: presented))
      }
      return controllers
    }

    private func nearestTabBarController() -> UITabBarController? {
      var controller: UIViewController? = self
      while let current = controller {
        if let tabBarController = current as? UITabBarController {
          return tabBarController
        }
        if let tabBarController = current.tabBarController {
          return tabBarController
        }
        controller = current.parent
      }
      return nil
    }
  }
}
enum AppTab: String, CaseIterable, Identifiable {
  case home
  case stormMonitoring
  case regional3D
  case wind
  case modelMaps
  case analysis
  case radar
  case coldWave
  case alerts
  case briefing
  case satellite
  case observation
  case quality
  case settings

  var id: String { rawValue }

  @ViewBuilder
  func content(selectedTab: Binding<AppTab>) -> some View {
    switch self {
    case .home:
      HomeView(selectedTab: selectedTab)
    case .stormMonitoring:
      StormMonitoringView(selectedTab: selectedTab)
    case .regional3D:
      Regional3DWeatherView()
    case .wind:
      WindFlowView()
    case .modelMaps:
      ModelMapsView()
    case .analysis:
      TyphoonAnalysisView()
    case .radar:
      XBandRadarView()
    case .coldWave:
      ColdWaveView()
    case .satellite:
      SatelliteView()
    case .alerts:
      AlertRulesView()
    case .briefing:
      ProfessionalForecastView()
    case .observation:
      SelfObservationView()
    case .quality:
      QualityReadinessView()
    case .settings:
      SettingsView()
    }
  }

  @ViewBuilder
  func label(language: AppLanguage) -> some View {
    let english = language == .english
    switch self {
    case .home:
      Label(english ? "Overview" : "概況", systemImage: "gauge.with.dots.needle.67percent")
    case .stormMonitoring:
      Label(english ? "Typhoon" : "台風", systemImage: "tropicalstorm")
    case .regional3D:
      Label("3D", systemImage: "cube.transparent")
    case .wind:
      Label(english ? "Wind" : "風", systemImage: "wind")
    case .modelMaps:
      Label(english ? "Tracks" : "進路", systemImage: "map")
    case .analysis:
      Label(english ? "Analysis" : "解析", systemImage: "eye")
    case .radar:
      Label(english ? "Radar" : "雨雲", systemImage: "cloud.heavyrain")
    case .coldWave:
      Label(english ? "Cold Wave" : "寒波", systemImage: "snowflake")
    case .satellite:
      Label(english ? "Satellite" : "衛星", systemImage: "cloud.sun")
    case .alerts:
      Label(english ? "Alerts" : "通知", systemImage: "bell.badge")
    case .briefing:
      Label(english ? "Briefing" : "解説", systemImage: "waveform.and.magnifyingglass")
    case .observation:
      Label(english ? "Observe" : "観測", systemImage: "waveform.path.ecg")
    case .quality:
      Label(english ? "Quality" : "品質", systemImage: "checkmark.shield")
    case .settings:
      Label(english ? "Settings" : "設定", systemImage: "gearshape")
    }
  }
}

#Preview {
  AppView()
    .environment(\.weatherAPIClient, .preview)
}
