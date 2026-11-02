import Foundation
// Use an isolated process domain; no installed app's defaults are touched.
UserDefaults.standard.removeObject(forKey: "vbridge.live.activity.snapshot")
VBridgeLiveActivityStore.update(profileName:"test", phase:.connected, activeConnections:2, totalConnections:4)
VBridgeLiveActivityStore.update(downloadSpeedMbps:42, uploadSpeedMbps:7)
DispatchQueue.concurrentPerform(iterations: 100) { index in
 if index % 2 == 0 { VBridgeLiveActivityStore.update(activeConnections:3, totalConnections:4) }
 else { VBridgeLiveActivityStore.update(relayIP:"192.0.2.1") }
}
let state=VBridgeLiveActivityStore.load()!.content
precondition(state.downloadSpeedMbps == 42 && state.uploadSpeedMbps == 7)
precondition(state.activeConnections == 3 && state.relayIP == "192.0.2.1")
precondition(state.downloadSpeedText == "42.0 Mbps")
VBridgeLiveActivityStore.update(phase:.disconnected)
precondition(VBridgeLiveActivityStore.load()!.content.downloadSpeedMbps == nil)
VBridgeLiveActivityStore.clear()
print("PASS: concurrent progress updates preserve measured speeds; formatting; disconnect clears telemetry")
