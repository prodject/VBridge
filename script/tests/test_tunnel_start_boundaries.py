"""Read-only checks for startup ordering and deferred cancellation boundaries."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class TunnelStartBoundaryTests(unittest.TestCase):
    def test_preparation_remains_active_until_backend_callback(self):
        source = (ROOT / "TurnBridge/ContentView.swift").read_text()
        handoff = source.split("let seededTURN = try await prepareSeededTURNIfNeeded", 1)[1].split("} catch {", 1)[0]
        self.assertIn("attemptID: attemptID", handoff)
        self.assertNotIn("isPreparingTunnelStart = false", handoff)
        self.assertNotIn("connectionPreparationGate.cancel()", handoff)
        completion = source.split(") { isSuccess in", 1)[1].split("private func connectionFailureMessage", 1)[0]
        self.assertLess(completion.index("guard connectionPreparationGate.contains(attemptID)"), completion.index("isPreparingTunnelStart = false"))
        self.assertIn("connectionStartedAt = requestedAt", completion)
        self.assertIn("self.connectionStartedAt == requestedAt", completion)

    def test_stop_and_delayed_vpn_start_share_cancellation(self):
        source = (ROOT / "TurnBridge/TunnelBackend.swift").read_text()
        backend = source.split("final class NetworkExtensionTunnelBackend", 1)[1].split("final class MacPrivilegedHelperTunnelBackend", 1)[0]
        stop = backend.split("func stop()", 1)[1].split("private func", 1)[0]
        self.assertIn("activeStartRequest?.cancel()", stop)
        start = backend.split("private func startTunnelSession(\n", 1)[1].split("private func scheduleProviderLaunchProbe", 1)[0]
        self.assertLess(start.index("guard !request.isCancelled"), start.index("session.startVPNTunnel"))
        self.assertIn("request: request", start)
        recovery = backend.split("private func recreateAndStartTunnel", 1)[1]
        self.assertIn("request: request", recovery)
        self.assertIn("recoveryConfiguration: protocolConfiguration", recovery)

    def test_missing_app_group_does_not_trigger_startup_recovery(self):
        source = (ROOT / "TurnBridge/TunnelBackend.swift").read_text()
        recovery = source.split("private func scheduleStartRecoveryIfNeeded", 1)[1].split("private func recreateAndStartTunnel", 1)[0]
        self.assertLess(recovery.index("guard SharedLogger.isTunnelProviderLaunchMarkerAvailable"), recovery.index("session.stopVPNTunnel()"))


if __name__ == "__main__":
    unittest.main()
