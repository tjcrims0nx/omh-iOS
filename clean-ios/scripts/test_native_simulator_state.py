"""Local fault-injection checks for the read-only simulator inventory gate.

These tests never invoke Xcode, simctl, boot a device, or stand in for UI acceptance.
"""
import json
import subprocess
import unittest

from native_simulator_state import (
    COMMAND, InventoryError, MAX_QUERY_TIMEOUTS, QUERY_TIMEOUT, STATE_DEADLINE,
    require_state,
)

WORKSPACE = "11111111-1111-1111-1111-111111111111"
PICKER = "22222222-2222-2222-2222-222222222222"
OTHER = "33333333-3333-3333-3333-333333333333"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-26-0"


def snapshot(*devices):
    return json.dumps({"devices": {RUNTIME: [
        {"udid": udid, "state": state} for udid, state in devices
    ]}}).encode()


PICKER_ONLY = snapshot((WORKSPACE, "Shutdown"), (PICKER, "Booted"))
WORKSPACE_ONLY = snapshot((WORKSPACE, "Booted"), (PICKER, "Shutdown"))
NONE = snapshot((WORKSPACE, "Shutdown"), (PICKER, "Shutdown"))
BOTH = snapshot((WORKSPACE, "Booted"), (PICKER, "Booted"))


class Scenario:
    """Inject real TimeoutExpired instances and a controlled monotonic clock."""

    def __init__(self, effects, *, repeat=None):
        self.effects = list(effects)
        self.repeat = repeat
        self.elapsed = 0.0
        self.limits = []
        self.notices = []

    def clock(self):
        return self.elapsed

    def pause(self, seconds):
        self.elapsed += seconds

    def query(self, command, *, timeout):
        if command != COMMAND:
            raise AssertionError("Unexpected inventory command")
        self.limits.append(timeout)
        if self.effects:
            effect = self.effects.pop(0)
        elif self.repeat is not None:
            effect = self.repeat
        else:
            raise AssertionError("Unexpected additional inventory query")
        if effect == "timeout":
            self.elapsed += timeout
            # Even a complete-looking result is untrusted on timeout.
            raise subprocess.TimeoutExpired(command, timeout, output=PICKER_ONLY)
        if effect == "command-error":
            raise subprocess.CalledProcessError(1, command)
        duration, payload = effect
        self.elapsed += duration
        return payload

    def run(self, expected="picker"):
        require_state(WORKSPACE, PICKER, expected, query=self.query, clock=self.clock,
                      pause=self.pause, report=self.notices.append)

    def verified(self):
        return any(message.startswith("Verified exclusive simulator state:") for message in self.notices)


class InventoryGuardTests(unittest.TestCase):
    def assert_rejected(self, scenario, regex, expected="picker"):
        with self.assertRaisesRegex(InventoryError, regex):
            scenario.run(expected)
        self.assertFalse(scenario.verified())

    def test_read_takes_longer_than_old_eight_second_limit(self):
        scenario = Scenario([(12, PICKER_ONLY)])
        scenario.run()
        self.assertTrue(scenario.verified())
        self.assertEqual(scenario.limits, [QUERY_TIMEOUT])

    def test_timeout_then_fresh_delayed_success(self):
        scenario = Scenario(["timeout", (18, PICKER_ONLY)])
        scenario.run()
        self.assertTrue(scenario.verified())
        self.assertEqual(scenario.limits, [QUERY_TIMEOUT, QUERY_TIMEOUT])
        self.assertEqual(scenario.elapsed, QUERY_TIMEOUT + 2 + 18)

    def test_all_queries_timeout_and_partial_output_does_not_pass(self):
        scenario = Scenario([], repeat="timeout")
        self.assert_rejected(scenario, "timeout budget exhausted")
        self.assertEqual(len(scenario.limits), MAX_QUERY_TIMEOUTS)
        self.assertLessEqual(scenario.elapsed, STATE_DEADLINE)
        self.assertLessEqual(scenario.limits[-1], QUERY_TIMEOUT)

    def test_timeout_then_wrong_state_then_success(self):
        scenario = Scenario(["timeout", (0, WORKSPACE_ONLY), (0, PICKER_ONLY)])
        scenario.run()
        self.assertTrue(scenario.verified())
        self.assertEqual(len(scenario.limits), 3)

    def test_read_timeout_is_trimmed_to_remaining_shared_budget(self):
        # Four fresh wrong-state inventories each consumed most of one read.
        scenario = Scenario([(40, WORKSPACE_ONLY)] * 4, repeat="timeout")
        self.assert_rejected(scenario, "timeout budget exhausted")
        self.assertEqual(scenario.elapsed, STATE_DEADLINE)
        self.assertEqual(scenario.limits[-1], STATE_DEADLINE - (40 + 1) * 4)

    def test_late_success_is_rejected(self):
        scenario = Scenario([(STATE_DEADLINE, PICKER_ONLY)])
        self.assert_rejected(scenario, "arrived after deadline")

    def test_fresh_read_cannot_pass_if_validation_crosses_deadline(self):
        scenario = Scenario([(0, PICKER_ONLY)])
        ticks = iter([0.0, 0.0, STATE_DEADLINE - 0.1, STATE_DEADLINE])
        with self.assertRaisesRegex(InventoryError, "validation exceeded deadline"):
            require_state(WORKSPACE, PICKER, "picker", query=scenario.query,
                          clock=lambda: next(ticks), pause=scenario.pause, report=scenario.notices.append)
        self.assertFalse(scenario.verified())

    def test_timeout_then_malformed_json_is_not_retried(self):
        scenario = Scenario(["timeout", (0, b'{"devices": ')])
        self.assert_rejected(scenario, "Malformed simulator inventory JSON")
        self.assertEqual(len(scenario.limits), 2)

    def test_cmd_failure_is_not_retried(self):
        scenario = Scenario(["command-error"])
        self.assert_rejected(scenario, "command failed")
        self.assertEqual(len(scenario.limits), 1)

    def test_both_booted_never_satisfy_any_expected_state(self):
        for expected in ("picker", "workspace", "none"):
            with self.subTest(expected=expected):
                scenario = Scenario([], repeat=(10, BOTH))
                self.assert_rejected(scenario, "deadline", expected)

    def test_valid_shutdown_and_workspace_states(self):
        for expected, raw in (("workspace", WORKSPACE_ONLY), ("none", NONE)):
            with self.subTest(expected=expected):
                scenario = Scenario([(0, raw)])
                scenario.run(expected)
                self.assertTrue(scenario.verified())

    def test_extra_active_device_rejects_without_retry(self):
        for state in ("Booted", "Booting", "Shutting Down", "Creating", "Deleting"):
            with self.subTest(state=state):
                raw = snapshot((PICKER, "Booted"), (WORKSPACE, "Shutdown"), (OTHER, state))
                scenario = Scenario([(0, raw)])
                self.assert_rejected(scenario, "Unexpected active simulator")
                self.assertEqual(len(scenario.limits), 1)

    def test_timeout_then_extra_active_device_rejects(self):
        raw = snapshot((PICKER, "Booted"), (WORKSPACE, "Shutdown"), (OTHER, "Booted"))
        self.assert_rejected(Scenario(["timeout", (0, raw)]), "Unexpected active simulator")

    def test_extra_shutdown_device_allowed(self):
        raw = snapshot((PICKER, "Booted"), (WORKSPACE, "Shutdown"), (OTHER, "Shutdown"))
        scenario = Scenario([(0, raw)])
        scenario.run()
        self.assertTrue(scenario.verified())

    def test_missing_device_rejects(self):
        self.assert_rejected(Scenario([(0, snapshot((PICKER, "Booted")))]), "identity is missing")

    def test_duplicate_uuid_across_runtime_groups_rejects(self):
        raw = b'{"devices":{"r1":[{"udid":"' + PICKER.encode() + b'","state":"Booted"}], "r2":[{"udid":"' + PICKER.encode() + b'","state":"Shutdown"}]}}'
        self.assert_rejected(Scenario([(0, raw)]), "identity is ambiguous")

    def test_unknown_state_rejects_even_on_unrelated_device(self):
        raw = snapshot((PICKER, "Booted"), (WORKSPACE, "Shutdown"), (OTHER, "Bogus"))
        self.assert_rejected(Scenario([(0, raw)]), "unknown simulator state")

    def test_malformed_inventory_rejects(self):
        for raw in (b'{"devices":[]}', b'{"devices":{"r":{}}}', b'{"devices":{"r":[1]}}',
                    snapshot(("invalid", "Shutdown")), snapshot((PICKER, None)),
                    b'{"devices":{},"devices":{}}', b'{"devices":{},"junk":NaN}', b'\xff'):
            with self.subTest(raw=raw):
                self.assert_rejected(Scenario([(0, raw)]), "Malformed")

    def test_boot_transition_cannot_pass_until_proven_settled(self):
        transitional = snapshot((PICKER, "Booting"), (WORKSPACE, "Shutdown"))
        scenario = Scenario([(0, transitional), (0, PICKER_ONLY)])
        scenario.run()
        self.assertTrue(scenario.verified())
        self.assertEqual(len(scenario.limits), 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
