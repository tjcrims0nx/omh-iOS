#!/usr/bin/env python3
"""Offline fail-closed contract tests; not Apple or simulator acceptance."""
import copy, hashlib, io, json, tarfile, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
from acceptance import BRANCH, COUNT, FAMILIES, GUEST_PROOFS, REPO, ROOTFS, STEPS, WORKFLOW, artifact_meta, gh, guest, log_receipt, metadata, pictures
from identifiers import identifiers

HERE=Path(__file__).resolve().parent
P=json.loads((HERE/"candidate.json").read_text())
E=json.loads((HERE.parent/"embedded-ios/native-expanded/expected-tests.json").read_text())

def fixture():
    r={"id":P["run"],"run_attempt":P["attempt"],"repository":{"full_name":REPO},"head_repository":{"full_name":REPO},"path":WORKFLOW,"event":"push","head_branch":BRANCH,"head_sha":P["workflow_commit"],"status":"completed","conclusion":"success"}
    js={"total_count":2,"jobs":[{"id":pin["job"],"name":"Expanded embedded native / "+f,"head_sha":P["workflow_commit"],"run_id":P["run"],"run_attempt":P["attempt"],"status":"completed","conclusion":"success","steps":[{"name":s,"status":"completed","conclusion":"success"} for s in sorted(STEPS)]} for f,pin in P["families"].items()]}
    return r,js

def log(family="iPhone"):
    tests=[f"Test Case '-[OpenMindEmbedded{'UI' if cls.startswith('Embedded') else 'Unit'}Tests.{cls} {method}]' passed (0.1 seconds)." for cls,method in (v.split("/") for v in E)]
    return ("\n".join(tests+[COUNT,f"Verified {FAMILIES[family]} required simulator screenshots on {family}; test assertions checked visible chrome pixels.","Custom SSE TLS request and cancellation journal passed.","Complete JSON provider remained compatible; its genuine held HTTP response was cancelled."])+"\n").encode()

class Gate(unittest.TestCase):
    def test_valid(self):
        metadata(P,*fixture())
        for family in FAMILIES: self.assertEqual(log_receipt(log(family),E,family)["passed_ids"],sorted(E))
    def test_red_or_unfinished(self):
        for key,value in (("conclusion","failure"),("status","in_progress"),("event","pull_request"),("head_sha","b"*40),("run_attempt",2**16)):
            r,j=fixture();r[key]=value
            with self.assertRaises(ValueError): metadata(P,r,j)
    def test_matrix(self):
        for change in ("skip","omit","other","wrong job"):
            r,j=fixture()
            if change=="skip": j["jobs"][0]["steps"][0]["conclusion"]="skipped"
            if change=="omit": j["jobs"].pop()
            if change=="other": j["jobs"][1]["head_sha"]="c"*40
            if change=="wrong job": j["jobs"][1]["id"]=0
            with self.assertRaises(ValueError): metadata(P,r,j)
    def test_xctest_results(self):
        for s in (log().replace(b"passed (",b"skipped (",1),b"\n".join(log().splitlines()[1:]),log()+log().splitlines()[0]+b"\n",log().replace(COUNT.encode(),b"unconfirmed"),log("iPad")):
            with self.assertRaises(ValueError): log_receipt(s,E,"iPhone")
    def test_sealed_receipt_and_values(self):
        receipt={"pins":P,"simulator_acceptance":dict.fromkeys(FAMILIES,{})}
        self.assertEqual(identifiers(P,True,receipt)["SIM_RUN"],P["run"])
        bad=copy.deepcopy(P);bad["workflow_commit"]="1\nanything"
        with self.assertRaises(ValueError):identifiers(bad)
        with self.assertRaises(ValueError):identifiers(bad,True,receipt)
    def test_artifact_identity(self):
        g=P["guest"]
        a={"id":g["artifact_id"],"name":"embedded-ios-guest","expired":False,"digest":g["digest"],"workflow_run":{"id":g["run"],"head_sha":g["workflow_commit"],"head_branch":BRANCH,"repository_id":1,"head_repository_id":1},"size_in_bytes":202}
        def verify(d): artifact_meta(d,g["artifact_id"],g["digest"],"embedded-ios-guest",g["run"],g["workflow_commit"])
        verify(a)
        for key,value in (("expired",True),("digest","sha256:"+"0"*64),("name","wrong")):
            b=copy.deepcopy(a);b[key]=value
            with self.assertRaises(ValueError):verify(b)
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/"zip";path.write_bytes(b"wrong")
            with self.assertRaises(ValueError):pictures(path,Path(tmp),P,"iPhone",HERE)
    def test_raw_console_sequences_kept_only_in_exact_in_memory_log_fetch(self):
        payload=b"\x1b[31mnever sent to terminal\x1b[0m"
        routes=("actions/jobs/123/logs","actions/jobs/123/logs/","actions/artifacts/123/zip","actions/runs/123")
        with patch("acceptance.subprocess.check_output",return_value=payload) as run:
            for i,route in enumerate(routes):
                self.assertEqual(gh(route),payload)
                argv,=run.call_args.args
                self.assertEqual("--allow-escape-sequences" in argv,i==0)
    def test_guest_requires_two_fixed_receipts_and_installed_runtime(self):
        runtime=b"known test bytes; not an executable"
        g=copy.deepcopy(P["guest"])
        g["runtime_sha256"]=hashlib.sha256(runtime).hexdigest()
        with tempfile.TemporaryDirectory() as tmp:
            d=Path(tmp)
            with tarfile.open(d / ROOTFS,"w:gz") as archive:
                info=tarfile.TarInfo("./opt/omh/mobile-runtime.mjs")
                info.size=len(runtime)
                archive.addfile(info,io.BytesIO(runtime))
            g["sha256"]=hashlib.sha256((d / ROOTFS).read_bytes()).hexdigest()
            for name, content in (("embedded-app-source.txt",g["source_tree"]),("embedded-workflow-source.txt",g["workflow_commit"]),(ROOTFS+".sha256",g["sha256"]),("embedded-runtime-source.sha256",g["runtime_sha256"]),(ROOTFS+".proof","\n".join(GUEST_PROOFS))):
                (d / name).write_text(content+"\n")
            self.assertEqual(guest(g,d)["v2_completion_markers"],list(GUEST_PROOFS))
            liar=copy.deepcopy(g);liar["runtime_sha256"]="e"*64
            (d / "embedded-runtime-source.sha256").write_text(liar["runtime_sha256"]+"\n")
            with self.assertRaisesRegex(ValueError,"Installed Harness runtime checksum mismatch"):
                guest(liar,d)
            (d / "embedded-runtime-source.sha256").write_text(g["runtime_sha256"]+"\n")
            for bad in (GUEST_PROOFS[:1], GUEST_PROOFS[::-1], (*GUEST_PROOFS,GUEST_PROOFS[0])):
                (d / (ROOTFS+".proof")).write_text("\n".join(bad)+"\n")
                with self.assertRaisesRegex(ValueError,"proof markers"):
                    guest(g,d)
if __name__ == "__main__": unittest.main()
