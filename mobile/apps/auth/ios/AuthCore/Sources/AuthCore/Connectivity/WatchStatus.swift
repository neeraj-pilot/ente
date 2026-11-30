import Foundation

private let contextVersion = 2

struct WatchStatus {
  let data: Data

  init(_ data: Data) {
    self.data = data
  }

  init?(_ context: [String: Any]) {
    guard let data = context["status"] as? Data else { return nil }
    self.data = data
  }

  var context: [String: Any] { ["version": contextVersion, "status": data] }
}

struct PhoneContext: Sendable {
  static var request: [String: Any] { ["version": contextVersion] }

  let snapshot: Data?

  init(snapshot: Data?) {
    self.snapshot = snapshot
  }

  init?(_ context: [String: Any]) {
    guard context["version"] as? Int == contextVersion else { return nil }
    snapshot = context["snapshot"] as? Data
  }

  var context: [String: Any] {
    var context: [String: Any] = ["version": contextVersion]
    context["snapshot"] = snapshot
    return context
  }
}
