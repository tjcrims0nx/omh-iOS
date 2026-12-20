#!/usr/bin/env python3
import argparse, json, re
from pathlib import Path

def identifiers(p, environment=False,receipt=None):
    if environment and (not isinstance(receipt,dict) or receipt.get("pins") != p or set(receipt.get("simulator_acceptance",{})) != {"iPhone","iPad"}):
        raise ValueError("Cross-job receipt mismatch")
    def hexval(value, n):
        if not isinstance(value,str) or not re.fullmatch(f"[a-f0-9]{{{n}}}",value): raise ValueError("Invalid fixed identifier")
        return value
    def number(value):
        if type(value) is not int or value <= 0: raise ValueError("Invalid GitHub ID")
        return value
    g=p["guest"]
    if not environment:
        return {"source":hexval(p["workflow_commit"],40),"guest_run":number(g["run"]),"guest_id":number(g["artifact_id"])}
    values={"EMBEDDED_BASE_SHA":hexval(p["base"],40),"EMBEDDED_APP_TREE":hexval(p["app_tree"],40),"EMBEDDED_CLEAN_TREE":hexval(p["clean_tree"],40),"EMBEDDED_OVERLAY_SHA256":hexval(p["overlay_sha256"],64),"EMBEDDED_GUEST_SHA256":hexval(g["sha256"],64),"EMBEDDED_GUEST_SOURCE_TREE":hexval(g["source_tree"],40),"EMBEDDED_GUEST_WORKFLOW_SHA":hexval(g["workflow_commit"],40),"SIM_RUN":number(p["run"])}
    if p.get("schema")==3:
        values["EMBEDDED_ENGINE_TREE"]=hexval(p["engine_tree"],40)
        values["RETAINED_RUN"]=number(p["retention"]["run"])
    return values

if __name__ == "__main__":
    ap=argparse.ArgumentParser()
    ap.add_argument("pins",type=Path)
    ap.add_argument("--environment",action="store_true")
    ap.add_argument("--receipt",type=Path)
    a=ap.parse_args()
    p=json.loads(a.pins.read_text())
    for key,value in identifiers(p,a.environment,json.loads(a.receipt.read_text()) if a.receipt else None).items():
        print(f"{key}={value}")
