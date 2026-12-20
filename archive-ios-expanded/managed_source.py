#!/usr/bin/env python3
"""Separate immutable V2 payload provenance from the newer verified iOS host engine."""
import argparse, hashlib, io, json, re, subprocess, uuid
from pathlib import Path
from zipfile import ZipFile

REPO="tjcrims0nx/omh-iOS"
BRANCH="test/ios-native-chat"
V2="OMH_GUEST_STATUS_PROOF_V2_PASS","OMH_GUEST_RUNTIME_SMOKE_V2_PASS"
OVERLAY="embedded-ios/native-expanded/native-expanded-overlay.patch"
RETENTION_WORKFLOW=".github/workflows/ios-retained-install.yml"
RETAINED_STEPS={"Confirm two exact earlier-run guest deliveries","Build two independently pinned simulator app products",
                "Verify a reviewed receipt survived an in-place image change without replay"}
CASES=["testSeedOneApprovedReceiptInOlderInstalledApp","testReviewSelectSaveAndReopenWithoutReexecution"]
SHOTS={"screens/Retained-"+n+".png" for n in
       ("01-seed-approved","02-reviewed","03-saved","04-saved-after-relaunch")}
PATHS=("clean-ios/local-runtime","clean-ios/scripts/build-local-runtime.sh","rootfs")

def require(b,m):
    if not b: raise ValueError(m)
def fixed(s,n=40):
    require(isinstance(s,str) and re.fullmatch("[a-f0-9]{"+str(n)+"}",s),"bad source digest")
    return s
def sha(b): return hashlib.sha256(b).hexdigest()
def git(repo,*args): return subprocess.check_output(["git","-C",str(repo),*map(str,args)])
def gh(route,log=False):
    cmd=["gh","api","--hostname","github.com"]
    if log: cmd.append("--allow-escape-sequences")
    return subprocess.check_output([*cmd,"repos/"+REPO+"/"+route])
def obj(route): return json.loads(gh(route))
def run_scope(run,n,attempt,head,workflow):
    require(run["id"]==n and run["run_attempt"]==attempt and run["head_sha"]==head
            and run["repository"]["full_name"]==REPO and run["head_repository"]["full_name"]==REPO
            and run["head_branch"]==BRANCH and run["path"]==workflow and run["event"]=="push"
            and run["status"]=="completed" and run["conclusion"]=="success","wrong run scope or non-green candidate")
def materialize(repo,dest,base,wrapper,digest,tree,clean,engine):
    for v in (base,wrapper,tree,clean,engine):fixed(v)
    git(repo,"-c","credential.helper=","fetch","--no-tags","--depth=1","origin",base,wrapper)
    patch=dest.with_suffix(".patch")
    raw=git(repo,"show",wrapper+":"+OVERLAY)
    require(sha(raw)==fixed(digest,64),"wrong pinned source overlay")
    patch.write_bytes(raw)
    git(repo,"worktree","add","--detach",dest,base)
    git(dest,"apply","--check","--index","--unidiff-zero",patch)
    git(dest,"apply","--index","--unidiff-zero",patch)
    require(git(dest,"write-tree").decode().strip()==tree,"materialized product mismatch")
    for path,want in {"clean-ios":clean,"ish-arm64":engine}.items():
        require(git(dest,"rev-parse",tree+":"+path).decode().strip()==want,"incorrect "+path+" subtree")

def relationship(p,repo,work):
    g=p["guest"];old=work/"original-v2";new=work/"simulator-candidate"
    materialize(repo,old,p["base"],g["audit_wrapper"],g["audit_overlay_sha256"],g["source_tree"],g["audit_clean_tree"],g["audit_engine_tree"])
    materialize(repo,new,p["base"],p["workflow_commit"],p["overlay_sha256"],p["app_tree"],p["clean_tree"],p["engine_tree"])
    ids={}
    require(set(p["payload_inputs"])==set(PATHS),"payload input pin set changed")
    for path in PATHS:
        old_id=git(old,"rev-parse",g["source_tree"]+":"+path).decode().strip()
        new_id=git(new,"rev-parse",p["app_tree"]+":"+path).decode().strip()
        require(old_id==new_id==fixed(p["payload_inputs"][path]),"guest payload input changed: "+path)
        ids[path]=old_id
    for src in (old,new):
        require(sha((src/"clean-ios/local-runtime/mobile-runtime.mjs").read_bytes())==g["runtime_sha256"],"guest runtime source changed")
    removed=set(git(new,"diff","--cached","--name-only").decode().splitlines())
    require(not any(re.search(r"LocalChatArchive|LocalChatHistory|Terminal",path) for path in removed),"optional separate feature present in the release source delta")
    require(g["audit_engine_tree"]!=p["engine_tree"],"newest native engine was not selected")
    return {"original_guest_source_tree":g["source_tree"],"original_audit_wrapper":g["audit_wrapper"],
            "original_guest_host_engine":g["audit_engine_tree"],"candidate_app_tree":p["app_tree"],
            "candidate_guest_host_engine":p["engine_tree"],"identical_payload_git_objects":ids,"runtime_source_sha256":g["runtime_sha256"]}

def audited_guest(g):
    route=f"actions/runs/{g['run']}"
    run_scope(obj(route),g["run"],g["attempt"],g["workflow_commit"],".github/workflows/native-embedded-status-guest.yml")
    jobs=obj(f"{route}/attempts/{g['attempt']}/jobs?per_page=100")
    pairs=[j for j in jobs["jobs"] if j["id"]==g["job"] and j["head_sha"]==g["workflow_commit"]
           and j["run_id"]==g["run"] and j["run_attempt"]==g["attempt"] and j["conclusion"]=="success"]
    require(len(pairs)==1,"wrong original V2 artifact job")
    lines=[re.sub(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+Z ","",l)
           for l in gh(f"actions/jobs/{g['job']}/logs",True).decode("utf-8-sig").splitlines()]
    require(all(lines.count(m)==1 for m in V2),"original V2 log does not have both exact receipts")
    return {"run":g["run"],"job":g["job"],"completion_markers":list(V2)}

def retained(p):
    pin=p["retention"]; route=f"actions/runs/{pin['run']}"
    run_scope(obj(route),pin["run"],pin["attempt"],p["workflow_commit"],RETENTION_WORKFLOW)
    jobs=obj(f"{route}/attempts/{pin['attempt']}/jobs?per_page=100")
    require(jobs["total_count"]==len(jobs["jobs"])==2 and set(pin["families"])=={"iPhone","iPad"},"wrong retained matrix")
    verified={}
    for family,v in pin["families"].items():
        matches=[j for j in jobs["jobs"] if j["id"]==v["job"] and j["name"]=="Retained guest update / "+family
                 and j["head_sha"]==p["workflow_commit"] and j["run_id"]==pin["run"]
                 and j["run_attempt"]==pin["attempt"] and j["status"]=="completed" and j["conclusion"]=="success"]
        require(len(matches)==1,"retained lane did not pass")
        steps=matches[0]["steps"]
        require(RETAINED_STEPS<={j["name"] for j in steps} and all(j["status"]=="completed" and j["conclusion"]=="success" for j in steps),"missing retained step")
        a=obj(f"actions/artifacts/{v['id']}")
        require(a["id"]==v["id"] and a["name"]=="retained-install-"+family and not a["expired"] and a["digest"]==v["digest"]
                and a["workflow_run"]["id"]==pin["run"] and a["workflow_run"]["head_sha"]==p["workflow_commit"]
                and a["workflow_run"]["head_branch"]==BRANCH and a["workflow_run"]["repository_id"]==a["workflow_run"]["head_repository_id"],
                "wrong retained artifact scope")
        contents=gh(f"actions/artifacts/{v['id']}/zip")
        require("sha256:"+sha(contents)==v["digest"],"wrong retained ZIP bytes")
        with ZipFile(io.BytesIO(contents)) as z:
            m=z.infolist()
            require(len(m)==6 and {i.filename for i in m}==SHOTS|{"summary.json","sources.txt"}
                    and all(0<i.file_size<=12*1024**2 and not i.flag_bits&1 for i in m),"unknown retained evidence")
            s=json.loads(z.read("summary.json"))
            want=pin["old_sources"]+"\nnew "+" ".join((p["workflow_commit"],p["app_tree"],p["overlay_sha256"],p["guest"]["sha256"]))+"\n"
            require(z.read("sources.txt").decode()==want and s["family"]==family and s["verified_tests"]==CASES
                    and s["retained_container"] is True and s["new_active_queue_empty"] is True
                    and s["old_image"]==pin["old_image"] and s["new_image"]==p["guest"]["sha256"]!=pin["old_image"],"retained source/no-replay evidence changed")
            for k in ("old_executable","new_executable","old_queue_before_and_after"):fixed(s[k],64)
            u=uuid.UUID(s["synthetic_task_id"])
            require(u.version==4 and str(u)==s["synthetic_task_id"] and s["old_executable"]!=s["new_executable"]
                    and sha((pin["old_image"]+" "+str(u)+"\n").encode())==s["archived_receipt_sha256"],"old receipt or executable identity did not match")
        verified[family]={"run":pin["run"],"job":v["job"],"artifact":v["id"],"digest":v["digest"],"cases":CASES,"skipped":0}
    return verified

if __name__=="__main__":
    a=argparse.ArgumentParser()
    a.add_argument("pins",type=Path);a.add_argument("repo",type=Path);a.add_argument("work",type=Path);a.add_argument("out",type=Path)
    args=a.parse_args();p=json.loads(args.pins.read_text())
    require(p["schema"]==3 and p["repository"]==REPO and p["branch"]==BRANCH,"unsupported managed package")
    # All candidate jobs must be green before fetching or materializing sources.
    run_scope(obj(f"actions/runs/{p['run']}"),p["run"],p["attempt"],p["workflow_commit"],p["workflow_path"])
    r=retained(p);guest=audited_guest(p["guest"])
    args.work.mkdir(exist_ok=False)
    sources=relationship(p,args.repo.resolve(),args.work.resolve())
    args.out.write_text(json.dumps({"retained":r,"guest_audit":guest,"sources":sources},sort_keys=True,indent=2)+"\n")
