#!/usr/bin/env python3
"""Verify a pinned public Actions run, the 22 distinct XCTest cases/leg and screenshot receipts.
Use GH_TOKEN with actions:read only for this step. No credential or raw job log is written to the receipt.
"""
from collections import Counter
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile
import argparse
import tarfile
import io
import json
import re
import subprocess
import sys

GUEST_PROOFS = ("OMH_GUEST_STATUS_PROOF_V2_PASS", "OMH_GUEST_RUNTIME_SMOKE_V2_PASS")
ROOTFS = "omh-mobile-root.tar.gz"
GUEST_MEMBERS = {ROOTFS, ROOTFS + ".sha256", ROOTFS + ".proof", "embedded-runtime-source.sha256", "embedded-app-source.txt", "embedded-workflow-source.txt"}
FAMILIES = {"iPhone": 47, "iPad": 48}
MANAGED_PICTURES = {"iPhone": 50, "iPad": 51}
MANAGED_MARKERS = ("Embedded-06-native-relaunch", "Embedded-08-idle-listener-still-ready",
                   "Embedded-09-authenticated-read-after-idle", "Embedded-10-explicit-stop-after-idle")
REPO = "tjcrims0nx/omh-iOS"
BRANCH = "test/ios-native-chat"
WORKFLOW = ".github/workflows/native-embedded-ios-expanded-proof.yml"
STEPS = {
    "Materialize and verify the exact app and test inputs",
    "Verify original guest image and build the exact simulator app",
    "Create one clean simulator of the requested family",
    "Exercise pinned hostless Harness, native controls, real JSON and real held SSE",
    "Export visible simulator screenshots",
    "Require real proof screenshots and motion frames",
}
CASES = re.compile(r"^Test Case '-\[(OpenMindEmbedded(?:Unit|UI)Tests)\.(\w+) (\w+)\]' (passed|failed|skipped)\b")
COUNT = "Verified every exact native test ID exactly once: 17 hosted tests and 5 real iOS UI tests across the normal and system large-text runs."

def check(ok, why):
    if not ok:
        raise ValueError(why)

def gh(route):
    argv = ["gh", "api", "--hostname", "github.com"]
    if re.fullmatch(r"actions/jobs/[1-9][0-9]*/logs", route):
        # Raw GitHub console logs contain SGR attributes. Capture only in memory;
        # never print them to a terminal, report, or artifact.
        argv.append("--allow-escape-sequences")
    return subprocess.check_output([*argv, f"repos/{REPO}/{route}"])

def obj(route):
    return json.loads(gh(route))

def metadata(p, run, jobs):
    check(p["repository"] == REPO and p["branch"] == BRANCH and p["workflow_path"] == WORKFLOW and p["schema"] in (2, 3), "Unsupported scope")
    check(set(p["families"]) == set(FAMILIES) and run["repository"]["full_name"] == REPO and run["head_repository"]["full_name"] == REPO, "Wrong owner or family")
    check(run["id"] == p["run"] and run["run_attempt"] == p["attempt"] and run["path"] == WORKFLOW and run["event"] == "push" and run["head_branch"] == BRANCH and run["head_sha"] == p["workflow_commit"], "Wrong run/attempt or source")
    check(run["status"] == "completed" and run["conclusion"] == "success", "Both simulator jobs must already be green")
    check(jobs["total_count"] == len(jobs["jobs"]) == 2, "Unexpected matrix size")
    for family, pin in p["families"].items():
        matches = [j for j in jobs["jobs"] if j["id"] == pin["job"] and j["name"] == f"Expanded embedded native / {family}"]
        check(len(matches) == 1, "Wrong matrix job")
        j = matches[0]
        check(j["head_sha"] == p["workflow_commit"] and j["run_id"] == p["run"] and j["run_attempt"] == p["attempt"] and j["status"] == "completed" and j["conclusion"] == "success", "Incomplete matrix leg")
        values = j["steps"]
        check(bool(values) and all(v["status"] == "completed" and v["conclusion"] == "success" for v in values) and STEPS <= {v["name"] for v in values}, "Skipped or absent simulator acceptance step")

def log_receipt(raw, expected, family, managed=False):
    check(len(expected) == 22 and len(set(expected)) == 22, "Expected exactly 22 distinct test IDs")
    lines = [re.sub(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+Z ", "", l) for l in raw.decode("utf-8-sig").splitlines()]
    found = Counter()
    for l in lines:
        m = CASES.match(l)
        if m:
            module, cls, name, result = m.groups()
            check(result == "passed", "Non-passing XCTest in job log")
            found[(module, cls + "/" + name)] += 1
    check(Counter(test for _, test in found.elements()) == Counter(expected) and Counter(mod for mod, _ in found.elements()) == {"OpenMindEmbeddedUnitTests":17, "OpenMindEmbeddedUITests":5}, "Missing, extra, repeated, or wrong XCTest")
    pics=MANAGED_PICTURES if managed else FAMILIES
    screenshot_summary = f"Verified {pics[family]} required simulator screenshots on {family}; test assertions checked visible chrome pixels."
    for marker in (COUNT, screenshot_summary, "Custom SSE TLS request and cancellation journal passed.", "Complete JSON provider remained compatible; its genuine held HTTP response was cancelled."):
        check(lines.count(marker) == 1, "Missing or duplicated verifier output: " + marker)
    receipt={"passed_ids":sorted(expected),"hosted":17,"ui":5,"skipped":0,"test_verifier":COUNT,"screenshot_verifier":screenshot_summary}
    if managed:
        timeline=[]
        for marker in MANAGED_MARKERS:
            times=[float(m[1]) for l in lines if (m:=re.fullmatch(
                r"\s*t =\s*([0-9.]+)s Added attachment named '"+re.escape(marker)+"'",l))]
            check(len(times)==1,"Missing or repeated native runtime evidence: "+marker)
            timeline.append(times[0])
        check(timeline==sorted(timeline) and timeline[1]-timeline[0]>=215,"Idle proof was shorter than 215 seconds")
        receipt["idle_read_stop_timeline_seconds"]=timeline
    return receipt


def artifact_meta(meta, pin_id, digest, name, run_id, head):
    check(meta["id"] == pin_id and meta["name"] == name and meta["expired"] is False and meta.get("digest") == digest and re.fullmatch(r"sha256:[0-9a-f]{64}",digest), "Wrong or expired artifact")
    check(meta["workflow_run"]["id"] == run_id and meta["workflow_run"]["head_sha"] == head and meta["workflow_run"]["head_branch"] == BRANCH and meta["workflow_run"]["repository_id"] == meta["workflow_run"]["head_repository_id"], "Artifact not from pinned repository/run")
    check(0 < meta["size_in_bytes"] < 512 * 1024**2, "Unexpected artifact size")

def guest(g, folder):
    check(all((folder / name).is_file() and not (folder / name).is_symlink() for name in GUEST_MEMBERS), "Missing or unsafe guest artifact member")
    check((folder / "embedded-app-source.txt").read_text() == g["source_tree"] + "\n", "Wrong guest source tree")
    check((folder / "embedded-workflow-source.txt").read_text() == g["workflow_commit"] + "\n", "Wrong guest workflow source")
    check((folder / (ROOTFS + ".sha256")).read_text() == g["sha256"] + "\n", "Wrong pinned guest tar checksum")
    check((folder / "embedded-runtime-source.sha256").read_text() == g["runtime_sha256"] + "\n", "Wrong runtime receipt checksum")
    check((folder / (ROOTFS + ".proof")).read_text() == "\n".join(GUEST_PROOFS) + "\n", "Missing, reordered or repeated V2 guest proof markers")
    with (folder / ROOTFS).open("rb") as f:
        check(sha256(f.read()).hexdigest() == g["sha256"], "Wrong downloaded guest image")
    # Never extract or execute the tar. Read the one regular installed runtime member.
    with tarfile.open(folder / ROOTFS, "r:gz") as tar:
        members = [member for member in tar if member.name in {"./opt/omh/mobile-runtime.mjs","opt/omh/mobile-runtime.mjs"}]
        check(len(members) == 1 and members[0].isfile() and 0 < members[0].size <= 1024 * 1024, "Missing or unsafe installed Harness runtime")
        with tar.extractfile(members[0]) as file:
            check(sha256(file.read()).hexdigest() == g["runtime_sha256"], "Installed Harness runtime checksum mismatch")
    return {"v2_completion_markers":list(GUEST_PROOFS),"rootfs_sha256":g["sha256"],"installed_runtime_sha256":g["runtime_sha256"]}

def guest_zip(g, archive, folder):
    check("sha256:" + sha256(archive).hexdigest() == g["digest"], "Guest artifact ZIP digest mismatch")
    with ZipFile(io.BytesIO(archive)) as z:
        infos = z.infolist()
        check(len(infos) == len(GUEST_MEMBERS) and set(z.namelist()) == GUEST_MEMBERS, "Unexpected guest evidence member")
        for i in infos:
            limit = 64 * 1024**2 if i.filename == ROOTFS else 1024
            check(0 < i.file_size <= limit and not i.flag_bits & 1, "Invalid guest artifact size")
            (folder / i.filename).write_bytes(z.read(i))
    return guest(g, folder)

def pictures(path, dest, p, family, proof):
    pin = p["families"][family]
    check("sha256:" + sha256(path.read_bytes()).hexdigest() == pin["digest"], "Screenshot ZIP digest mismatch")
    with ZipFile(path) as z:
        infos = z.infolist()
        check(1 <= len(infos) <= 180 and sum(i.file_size for i in infos) <= 256 * 1024**2, "Invalid evidence size")
        check(len(infos) == len(set(z.namelist())), "Duplicate evidence paths")
        for i in infos:
            n = i.filename
            check(n in {"SOURCE.txt","SCREENSHOT-SHA256SUMS"} or re.fullmatch(r"Embedded-[A-Za-z0-9-]{1,220}\.(?:jpg|jpeg|png)", n), "Unexpected evidence member")
            check(0 < i.file_size <= 12 * 1024**2 and not i.flag_bits & 1, "Invalid evidence member")
            (dest / n).write_bytes(z.read(i))
    source = (dest/"SOURCE.txt").read_text()
    check(source == f"app-tree={p['app_tree']}\nguest-sha256={p['guest']['sha256']}\nworkflow={p['workflow_commit']}\nfamily={family}\n", "Simulator evidence does not match exact candidate")
    sums = (dest/"SCREENSHOT-SHA256SUMS").read_bytes()
    found = subprocess.check_output([sys.executable,str(proof/"verify-proof.py"),"require",str(dest),family],text=True).strip()
    check(sums == (dest/"SCREENSHOT-SHA256SUMS").read_bytes(), "Sealed screenshot manifest mismatch")
    return {"screenshot_manifest_sha256":sha256(sums).hexdigest(),"replayed_screenshot_verifier":found}

def validate_managed(p,managed):
    check(isinstance(managed,dict) and set(managed)=={"retained","guest_audit","sources"},"absent managed provenance")
    g=p["guest"]
    expect={"original_guest_source_tree":g["source_tree"],"original_audit_wrapper":g["audit_wrapper"],
            "original_guest_host_engine":g["audit_engine_tree"],"candidate_app_tree":p["app_tree"],
            "candidate_guest_host_engine":p["engine_tree"],"identical_payload_git_objects":p["payload_inputs"],
            "runtime_source_sha256":g["runtime_sha256"]}
    check(managed["sources"]==expect and managed["guest_audit"]=={"run":g["run"],"job":g["job"],"completion_markers":list(GUEST_PROOFS)},
          "guest audit, engine, or payload source provenance changed")
    check(set(managed["retained"])==set(FAMILIES),"retained family evidence missing")
    for family,v in p["retention"]["families"].items():
        row=managed["retained"][family]
        check((row["run"],row["job"],row["artifact"],row["digest"],row["skipped"])==
            (p["retention"]["run"],v["job"],v["id"],v["digest"],0),"wrong retained lane receipt")

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("pins",type=Path)
    ap.add_argument("proof",type=Path)
    ap.add_argument("output",type=Path)
    ap.add_argument("--verify-guest-dir",type=Path)
    ap.add_argument("--require-receipt",type=Path)
    ap.add_argument("--managed-receipt",type=Path)
    args=ap.parse_args()
    p=json.loads(args.pins.read_text())
    if args.verify_guest_dir:
        check(args.require_receipt is not None, "A sealed simulator receipt is required")
        original=json.loads(args.require_receipt.read_text())
        result=guest(p["guest"],args.verify_guest_dir)
        check(original.get("pins") == p and original.get("guest_acceptance") == result, "Guest proof does not match sealed acceptance receipt")
        if p["schema"]==3:
            validate_managed(p,original.get("managed"))
        args.output.write_text(json.dumps(result,indent=2,sort_keys=True)+"\n")
        print("Both V2 guest receipts and the installed Harness runtime match the exact accepted image.")
        return
    route=f"actions/runs/{p['run']}"
    metadata(p,obj(route),obj(f"{route}/attempts/{p['attempt']}/jobs?per_page=100"))
    expected=json.loads((args.proof/"expected-tests.json").read_text())
    g=p["guest"]
    if p["schema"]==2:
        check(g["source_tree"] == p["app_tree"], "V2 guest must come from the exact accepted app tree")
        managed=None
    else:
        check(args.managed_receipt is not None,"managed archive requires the independent source/retention receipt")
        managed=json.loads(args.managed_receipt.read_text())
        validate_managed(p,managed)
    artifact_meta(obj(f"actions/artifacts/{g['artifact_id']}"),g["artifact_id"],g["digest"],"embedded-ios-guest",g["run"],g["workflow_commit"])
    guest_run=obj(f"actions/runs/{g['run']}")
    check(guest_run["id"] == g["run"] and guest_run["head_sha"] == g["workflow_commit"] and guest_run["head_branch"] == BRANCH and guest_run["path"] == ".github/workflows/native-embedded-status-guest.yml" and guest_run["event"] == "push" and guest_run["status"] == "completed" and guest_run["conclusion"] == "success", "Guest source run is not green")
    with TemporaryDirectory() as folder:
        guest_receipt=guest_zip(g,gh(f"actions/artifacts/{g['artifact_id']}/zip"),Path(folder))
    receipts={}
    for family, pin in p["families"].items():
        receipt=log_receipt(gh(f"actions/jobs/{pin['job']}/logs"),expected,family,managed is not None)
        artifact_meta(obj(f"actions/artifacts/{pin['id']}"),pin["id"],pin["digest"],f"embedded-expanded-{family}-screenshots",p["run"],p["workflow_commit"])
        with TemporaryDirectory() as folder:
            d=Path(folder)
            archive=d/"proof.zip"
            archive.write_bytes(gh(f"actions/artifacts/{pin['id']}/zip"))
            evidence=d/"screens";evidence.mkdir()
            receipt.update(pictures(archive,evidence,p,family,args.proof.resolve()))
        receipts[family]=receipt
    report={"pins":p,"simulator_acceptance":receipts,"guest_acceptance":guest_receipt}
    if managed is not None:
        report["managed"]=managed
    args.output.write_text(json.dumps(report,indent=2,sort_keys=True)+"\n")
    print("Both pinned simulator legs, all 44 XCTest results, both sealed screenshot manifests, and the exact V2 guest passed.")

if __name__ == "__main__":
    main()
