"""Fail the native acceptance run unless the real companion, model TLS and bridge were exercised."""
from hashlib import sha256
from pathlib import Path
import json
import sys


def verify(root):
    events = [json.loads(row) for row in (root / "observed.jsonl").read_text().splitlines()]
    def by(kind):
        return [item for item in events if item["kind"] == kind]
    requests = by("native-runtime")
    assert sum(r["route"] == "/api/chat" and r["status"] == 401 and r["hasAuthorization"] for r in requests) >= 4, "Bad credential, explicit retry and rejected replacements not observed"
    assert sum(r["route"] == "/api/chat" and r["status"] == 200 and r["hasAuthorization"] for r in requests) >= 5, "Initial, restored, and explicitly recovered authenticated catalogs missing"
    # The five existing runtime prompts each require one authenticated CSRF
    # session request. Model-order, history and edit taps must not send another.
    runtime_sessions = [r for r in requests if r["route"] == "/api/session"]
    assert runtime_sessions == [{"kind": "native-runtime", "route": "/api/session",
                                 "method": "GET", "status": 200, "hasAuthorization": True}] * 5, \
        "Unexpected runtime chat initiation or missing authenticated session request"
    assert not by("native-upstream-rejected"), "Unexpected or duplicate fixture prompt sent upstream"
    assert not any(r["route"] == "/" and r["status"] == 200 for r in requests), "A web workspace document was opened"
    assert not any(r["route"] == "/assets" for r in by("openui")), "Web assets were loaded"
    assert {e["account"] for e in by("standalone-catalog")} == {"first", "second"}, "Both standalone accounts must be observed"
    assert by("personal-catalog") and all(e == {"kind":"personal-catalog","bearer":True} for e in by("personal-catalog")), "Authenticated model discovery missing"
    assert by("replacement-catalog") and all(e == {"kind":"replacement-catalog","bearer":True} for e in by("replacement-catalog")), "Second account catalog was never requested"
    assert by("personal-provider") == [{"kind": "personal-provider", "model": "fixture/model", "bearer": True}], "Missing or duplicate model request"
    assert by("mcp-call") == [{"kind": "mcp-call", "tool": "omjb_status"}], "Wrong read-only approval call count"
    assert by("mcp-status") == [{"kind": "mcp-status", "configured": True, "runs": 2, "observations": 3, "read_only": True}], "Real read-only SQLite result mismatch"
    assert by("native-card") == [{"kind": "native-card", "format": "pinned-harness-table"}], "Missing native table program response"
    assert by("native-card-progress") == [{"kind": "native-card-progress", "phase": phase} for phase in ("prefix", "released")], "Native OpenUI prefix was not held and explicitly released"
    motion = by("motion")
    if len(motion) != 14:
        raise ValueError("Unexpected number of real upstream lifecycle events")
    for mode in ["full", "reduced"]:
        for request, final in [("complete", "finish"), ("stop", "cancelled")]:
            steps = [e["step"] for e in motion if e["key"] == mode + "-" + request]
            expected = ["accepted", "first"] + (["armed"] if request == "stop" else []) + [final]
            if steps != expected:
                raise ValueError("SSE request missing explicit finish or armed disconnect")
    assert sha256((root / "evidence.sqlite").read_bytes()).hexdigest() == (root / "evidence.sha256").read_text(), "SQLite changed"


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
    print("Native route, authenticated catalog, custom provider, approved read-only SQLite call and zero web workspace requests verified.")
