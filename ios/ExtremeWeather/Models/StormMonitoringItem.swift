import Foundation

struct StormMonitoringItem: Identifiable, Hashable {
  var id: String { summary.id }
  var summary: StormSummary
  var sourceIDs: [String]
  var sourceNames: [String]
  var mergeReason: String?

  var isMerged: Bool {
    sourceIDs.count > 1
  }

  func matches(selectionID: String) -> Bool {
    summary.id == selectionID || sourceIDs.contains(selectionID)
  }
}
