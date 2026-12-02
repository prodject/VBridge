#!/usr/bin/env python3
"""Type-check actual Swift admin models and verify bridge JSON without Xcode."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root/'TurnBridge/ServerAdminClient.swift').read_text().replace('import WireGuardKitGo','').replace('import UIKit','')
stubs = r'''
import Foundation
final class BridgeCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var request: [String: Any] = [:]
    func save(_ value: [String: Any]) { lock.lock(); defer { lock.unlock() }; request = value }
    func last() -> [String: Any] { lock.lock(); defer { lock.unlock() }; return request }
}
let capture = BridgeCapture()
enum ConfigParser { static let scheme = "vbridge://" }
func VBridgeWGServerAdmin(_ p: UnsafeMutablePointer<CChar>) -> UnsafeMutablePointer<CChar>? { nil }
func VBridgeWGSRTPAdmin(_ p: UnsafeMutablePointer<CChar>) -> UnsafeMutablePointer<CChar>? { nil }
func VBridgeWGFreeCString(_ p: UnsafeMutablePointer<CChar>) { free(p) }
func VBridgeWGCSQTTAdmin(_ p: UnsafeMutablePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let value = try! JSONSerialization.jsonObject(with: Data(String(cString:p).utf8)) as! [String:Any]
    capture.save(value)
    if value["action"] as? String == "list" {
        return strdup(#"{"ok":true,"status":"success","message":"loaded","state":{"passwords":[{"password":"pw","status":"active","ports":"46100,0,9000","workers":12,"quick_link":"csqtt://encrypted-fixture","owner":false,"vk_token":true,"active_sessions":3}]}}"#)
    }
    return strdup(#"{"ok":true,"status":"success","message":"saved","warning":"saved but reload failed"}"#)
}
'''
with tempfile.TemporaryDirectory(prefix='vbridge-admin-models-') as tmp:
    path = Path(tmp)/'main.swift'
    path.write_text(stubs+source+'\n'+(root/'script/tests/CSQTTAdminModelsTests.swift').read_text())
    binary = Path(tmp)/'tests'
    subprocess.run(['swiftc','-swift-version','5',str(path),'-o',str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
