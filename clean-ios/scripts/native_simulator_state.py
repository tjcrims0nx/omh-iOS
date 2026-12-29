#!/usr/bin/env python3
"""Require a fresh, exclusive simulator inventory before native acceptance."""
import json
import re
import subprocess
import sys
import time

STATE_DEADLINE = 180.0
QUERY_TIMEOUT = 45.0
MAX_QUERY_TIMEOUTS = 3
KNOWN_STATES = {"Shutdown", "Booting", "Booted", "Shutting Down", "Creating", "Deleting"}
COMMAND = ("xcrun", "simctl", "list", "devices", "-j")
UUID_PATTERN = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", re.I)


class InventoryError(RuntimeError):
    """No valid fresh snapshot established the requested exclusive state."""


def identity(value):
    if not isinstance(value, str) or not UUID_PATTERN.fullmatch(value):
        raise InventoryError("Malformed simulator identity")
    return value.lower()


def desired_states(workspace, picker, expected):
    workspace, picker = identity(workspace), identity(picker)
    if workspace == picker:
        raise InventoryError("Disposable simulator identities must be distinct")
    return {
        "workspace": {workspace: "Booted", picker: "Shutdown"},
        "picker": {workspace: "Shutdown", picker: "Booted"},
        "none": {workspace: "Shutdown", picker: "Shutdown"},
    }[expected]


def unique_object(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise InventoryError("Malformed simulator inventory: duplicate JSON key")
        value[key] = item
    return value


def reject_constant(_):
    raise InventoryError("Malformed simulator inventory: nonstandard JSON constant")


def match_snapshot(raw, wanted):
    try:
        inventory = json.loads(raw, object_pairs_hook=unique_object, parse_constant=reject_constant)
    except (ValueError, TypeError) as error:
        raise InventoryError("Malformed simulator inventory JSON") from error
    if not isinstance(inventory, dict) or not isinstance(inventory.get("devices"), dict):
        raise InventoryError("Malformed simulator inventory devices")
    states = {}
    for runtime, devices in inventory["devices"].items():
        if not runtime or not isinstance(devices, list):
            raise InventoryError("Malformed simulator runtime inventory")
        for device in devices:
            if not isinstance(device, dict):
                raise InventoryError("Malformed simulator device")
            udid = identity(device.get("udid"))
            state = device.get("state")
            if not isinstance(state, str) or state not in KNOWN_STATES:
                raise InventoryError("Malformed or unknown simulator state")
            if udid in states:
                raise InventoryError("Disposable simulator identity is ambiguous")
            states[udid] = state
    if not wanted.keys() <= states.keys():
        raise InventoryError("Expected disposable simulator identity is missing")
    if any(state != "Shutdown" for udid, state in states.items() if udid not in wanted):
        raise InventoryError("Unexpected active simulator; refusing concurrent native tests")
    return all(states[udid] == state for udid, state in wanted.items())


def require_state(workspace, picker, expected, *,
                  query=subprocess.check_output, clock=time.monotonic,
                  pause=time.sleep, report=print):
    wanted = desired_states(workspace, picker, expected)
    deadline = clock() + STATE_DEADLINE
    attempt = timeouts = 0
    while True:
        remaining = deadline - clock()
        if remaining <= 0:
            raise InventoryError("No fresh exclusive simulator state before deadline: " + expected)
        attempt += 1
        limit = min(QUERY_TIMEOUT, remaining)
        try:
            raw = query(COMMAND, timeout=limit)
        except subprocess.TimeoutExpired:
            # No partial stdout, old sample or cached state can satisfy this gate.
            # Only retry this read-only query, within the original deadline.
            timeouts += 1
            report(f"Simulator inventory {expected}: query {attempt} timed out after {limit:.1f}s; "
                   f"no state verified ({timeouts}/{MAX_QUERY_TIMEOUTS})")
            if timeouts >= MAX_QUERY_TIMEOUTS or clock() >= deadline:
                raise InventoryError("Simulator inventory query timeout budget exhausted: " + expected)
            pause(min(2.0, max(0.0, deadline - clock())))
            continue
        except (subprocess.CalledProcessError, OSError) as error:
            raise InventoryError("Simulator inventory command failed: " + expected) from error
        # Query may return at the boundary. A late response is not evidence.
        if clock() >= deadline:
            raise InventoryError("Simulator inventory arrived after deadline: " + expected)
        matched = match_snapshot(raw, wanted)
        if clock() >= deadline:
            raise InventoryError("Simulator inventory validation exceeded deadline: " + expected)
        if matched:
            report(f"Verified exclusive simulator state: {expected} (fresh query {attempt})")
            return
        pause(min(1.0, max(0.0, deadline - clock())))


def main():
    if len(sys.argv) != 4 or sys.argv[3] not in {"workspace", "picker", "none"}:
        sys.exit("Usage: native_simulator_state.py WORKSPACE_UDID PICKER_UDID STATE")
    try:
        require_state(*sys.argv[1:], report=lambda message: print(message, flush=True))
    except InventoryError as error:
        sys.exit(str(error))


if __name__ == "__main__":
    main()
