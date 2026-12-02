#!/usr/bin/env python3
"""Host regression test for the real Live Activity snapshot store.

Framework stubs allow running with macOS Command Line Tools. They do not
simulate iOS suspension, ActivityKit delivery, or a real VPN connection.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
ACTIVITY_KIT = """
import Foundation
public protocol ActivityAttributes { associatedtype ContentState: Codable & Hashable }
public struct ActivityContent<S> { public var state:S; public init(state:S, staleDate:Date?, relevanceScore:Double = 0) { self.state=state } }
public enum ActivityState { case active, stale, ended, dismissed }
public enum ActivityUIDismissalPolicy { case immediate, `default` }
public struct ActivityAuthorizationInfo { public init() {}; public var areActivitiesEnabled:Bool { true } }
public final class Activity<A: ActivityAttributes> {
 public var attributes:A; public let id=UUID().uuidString; public var activityState:ActivityState = .active
 public static var activities:[Activity<A>] { [] }
 init(_ a:A) { attributes=a }
 public static func request(attributes:A, content:ActivityContent<A.ContentState>, pushType:String?) throws -> Activity<A> { Activity(attributes) }
 public func update(_ content:ActivityContent<A.ContentState>) async {}
 public func end(_ content:ActivityContent<A.ContentState>?, dismissalPolicy:ActivityUIDismissalPolicy) async {}
}
"""
WIDGET_KIT = """
public struct WidgetCenter { public static let shared = WidgetCenter(); public func reloadTimelines(ofKind:String) {} }
"""

with tempfile.TemporaryDirectory(prefix="vbridge-live-tests-") as directory:
    work = Path(directory)
    for name, source in [("ActivityKit", ACTIVITY_KIT), ("WidgetKit", WIDGET_KIT)]:
        path = work / f"{name}.swift"
        path.write_text(source)
        subprocess.run([
            "swiftc", "-emit-module", "-emit-module-path", str(work / f"{name}.swiftmodule"),
            "-emit-library", "-module-name", name, str(path),
            "-o", str(work / f"lib{name}.dylib"),
        ], check=True, cwd=work)
    (work / "main.swift").write_text((ROOT / "script/tests/LiveActivityStateTests.swift").read_text())
    subprocess.run([
        "swiftc", "-I", directory, "-L", directory, "-lActivityKit", "-lWidgetKit",
        "-Xlinker", "-rpath", "-Xlinker", directory,
        str(ROOT / "TurnBridge/VBridgeLiveActivity.swift"),
        str(ROOT / "TurnBridge/BypassTunnelControl.swift"),
        str(ROOT / "TurnBridge/PendingShortcutActionStore.swift"), str(work / "main.swift"),
        "-o", str(work / "test"),
    ], check=True, cwd=work)
    subprocess.run([str(work / "test")], check=True, cwd=work)
