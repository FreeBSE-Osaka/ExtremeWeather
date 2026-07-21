import Foundation
import UserNotifications

enum ExtremeWeatherNotificationScheduler {
  static func schedule(
    _ events: [ExtremeWeatherNotificationEvent]
  ) async -> [UUID: ExtremeWeatherNotificationDeliveryState] {
    let deliverable = events.filter(\.shouldDeliver)
    guard !deliverable.isEmpty else { return [:] }
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()
    guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else {
      return Dictionary(uniqueKeysWithValues: deliverable.map { ($0.id, .unavailable) })
    }

    var results: [UUID: ExtremeWeatherNotificationDeliveryState] = [:]
    for event in deliverable {
      let content = UNMutableNotificationContent()
      content.title = event.title
      content.body = event.body
      content.sound = .default
      content.threadIdentifier = "extreme-weather-monitoring"
      content.userInfo = ["candidateID": event.candidateID, "change": event.change.rawValue]
      let request = UNNotificationRequest(
        identifier: "extremeweather-\(event.id.uuidString)",
        content: content,
        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
      )
      do {
        try await center.add(request)
        results[event.id] = .scheduled
      } catch {
        results[event.id] = .failed
      }
    }
    return results
  }
}
