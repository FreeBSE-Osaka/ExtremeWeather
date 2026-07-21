import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications

@main
struct ExtremeWeatherApp: App {
  @UIApplicationDelegateAdaptor(ExtremeWeatherAppDelegate.self) private var appDelegate

  var body: some Scene {
    WindowGroup {
      AppView()
        .environment(\.weatherAPIClient, .standalone)
    }
  }
}

final class ExtremeWeatherAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    ExtremeWeatherBackgroundRefresh.register()
    ExtremeWeatherBackgroundRefresh.schedule()
    return true
  }

  func applicationDidEnterBackground(_ application: UIApplication) {
    ExtremeWeatherBackgroundRefresh.schedule()
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound]
  }
}

enum ExtremeWeatherBackgroundRefresh {
  static let identifier = "com.freebse.ExtremeWeather.monitoring-refresh"

  static func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
      guard let refreshTask = task as? BGAppRefreshTask else {
        task.setTaskCompleted(success: false)
        return
      }
      handle(refreshTask)
    }
  }

  static func schedule() {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    let request = BGAppRefreshTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
    try? BGTaskScheduler.shared.submit(request)
  }

  private static func handle(_ backgroundTask: BGAppRefreshTask) {
    schedule()
    let work = Task {
      let succeeded = await ExtremeWeatherNotificationCoordinator.reevaluateAtLaunch()
      guard !Task.isCancelled else {
        backgroundTask.setTaskCompleted(success: false)
        return
      }
      backgroundTask.setTaskCompleted(success: succeeded)
    }
    backgroundTask.expirationHandler = {
      work.cancel()
    }
  }
}
