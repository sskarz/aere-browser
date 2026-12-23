import CoreGraphics
// Prints on-screen windows of system dialog owners (exit 0 if any, 1 if none).
let owners: Set<String> = ["UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "universalAccessAuthWarn"]
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
var found = false
for w in list {
  let owner = w[kCGWindowOwnerName as String] as? String ?? ""
  if owners.contains(owner) {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    print(owner, w[kCGWindowOwnerPID as String] ?? "", b["Width"] ?? "", b["Height"] ?? "")
    found = true
  }
}
exit(found ? 0 : 1)
