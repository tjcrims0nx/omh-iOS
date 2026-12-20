"""Check exact paired payload before transfer. Does not authorize redistribution or install anything."""
from pathlib import Path, PurePosixPath as PP
import csv, hashlib, json, os, re, sys, tarfile, subprocess, tempfile
names=("build/omh-operator-linux.img","build/OperatorLinuxImagePin.swift","omh-operator-corresponding-source.tar.gz")
kernel={"COPYING":"fb5a425bd3b3cd6071a3a9aff9909a859e7c1158d54d32e07658398cd67eb6a0","LICENSES/preferred/GPL-2.0":"8780e78a1a737e127f25a65f6d95269bffd36158dc261114de7859b490bfc5aa","LICENSES/exceptions/Linux-syscall-note":"8e378ab93586eb55135d3bc119cce787f7324f48394777d00c34fa3d0be3303f"}
emulator={"mini-rv32ima.h":"049b916d9ad628fbe9f67fd3401412c0100b0369efc93acdf81c0c0d51293dc1","default64mbdtc.h":"1ba7a0af834dfbd4e5c24260e33f05779feea897b8f963c84ac4c81a0ea03745"}
def need(b,m):
    if not b:raise SystemExit(m)
def rel(s):
    need(s and not PP(s).is_absolute() and '..' not in PP(s).parts and not any(c in s for c in '\n\r\\\0'),f'Invalid path {s!r}');return s
def hd(f):
    h=hashlib.sha256()
    for b in iter(lambda:f.read(1048576),b''): h.update(b)
    return h.hexdigest()
def hf(p):
    need(p.is_file() and not p.is_symlink(),f'Missing regular file {p}')
    with p.open('rb') as f:return hd(f)
def sums(p,base):
    out={}
    for line in p.read_text().splitlines():
        m=re.fullmatch(r'([0-9a-f]{64}) [ *](.+)',line);need(m,f'Invalid sum {line}')
        v,n=m.groups();rel(n);need(n not in out and hf(base/n)==v,f'Sum mismatch {n}');out[n]=v
    return out
def put(d,files):
    with tarfile.open(d/'capsule.tar','x') as t:
        for n,p in files.items():t.add(p,arcname=n,recursive=False)
def audit(d,app,known_br_digest):
    d=d.resolve(); src=d/'source';leg=src/'legal-info'
    own=sums(d/'SHA256SUMS',d);need(set(own)==set(names),'Unexpected candidate files')
    image=d/names[0];need(262144<=image.stat().st_size<=24*1024*1024 and hf(image)!='5f596134705d5aa8e7c8c406695a560d08faaff4a86bc715659e53cbebba6c7e','Invalid or private demo image')
    with tempfile.TemporaryDirectory() as td:
        regenerated=Path(td)/'pin'
        subprocess.run([sys.executable,str(app/'clean-ios/operator-source/make-pin.py'),str(image),str(regenerated)],check=True)
        need(regenerated.read_bytes()==(d/names[1]).read_bytes(),'Swift image pin not generated from these bytes')
    for blob,digest in {'sources/linux-6.18.7/linux-6.18.7.tar.xz':'b726a4d15cf9ae06219b56d87820776e34d89fbc137e55fb54a9b9c3015b8f1e','sources/busybox-1.38.0/busybox-1.38.0.tar.bz2':'34f9ea6ff8636f2c9241153b9114eefa9e65674a45318ae1ef95bb5f31c53bb2','sources/uclibc-1.0.59/uClibc-ng-1.0.59.tar.xz':'86c6f15971bfb14156850f2e36906dac5a69df7b3e688216d1aea09d2db54174','licenses/busybox-1.38.0/LICENSE':'bbfc9843646d483c334664f651c208b9839626891d8f17604db2146962f43548','licenses/busybox-1.38.0/archival/libarchive/bz/LICENSE':'b5a136ed67798e51fe2e0ca0b2a21cb01b904ff0c9f7d563a6292e276607e58f','licenses/uclibc-1.0.59/COPYING.LIB':'ec60b993835e2c6b79e6d9226345f4e614e686eb57dc13b6420c15a33a8996e5'}.items():
        need(hf(leg/blob)==digest,'Unverified corresponding input '+blob)
    copies=sums(leg/'legal-info.sha256',leg)
    need(set(copies)=={p.relative_to(leg).as_posix() for p in leg.rglob('*') if p.is_file() and p.name!='legal-info.sha256'},'Incomplete license inventory')
    warnings=[s for s in (leg/'README').read_text().splitlines() if s.startswith('WARNING:')]
    need(warnings==['WARNING: the Buildroot source code has not been saved'],f'Uncompensated source warnings: {warnings}')
    need(hf(src/'buildroot.tar.gz')==known_br_digest,'Incomplete or modified archive of pinned Buildroot tree')
    need((src/'omh-config'/'build.sh').read_bytes()==(app/'clean-ios/operator-source/build.sh').read_bytes(),'Missing build recipe')
    for n,v in emulator.items():need(hf(src/'emulator'/n)==v,'Wrong emulator component '+n)
    for n,v in kernel.items():need(hf(leg/'licenses/linux-6.18.7'/n)==v,'Wrong Linux notice '+n)
    want={'linux','busybox','uclibc'}; known=set(); notices=['Apple operator terminal: private simulator proof\n'+(src/'emulator/MINIRV32-LICENSE.txt').read_text()]
    for host in ('','host-'):
        with (leg/(host+'manifest.csv')).open(newline='') as fp:rows=list(csv.DictReader(fp))
        need(rows,'Empty manifest '+host)
        for row in rows:
            pkg=row['PACKAGE']; ver=row['VERSION']; license_=row['LICENSE']; source=row['SOURCE ARCHIVE']; texts=row['LICENSE FILES'].split()
            need(license_ and license_.lower() not in ('unknown','not saved') and texts and all(t not in ('unknown','not') for t in texts),f'Incomplete {pkg} notices')
            if not host:known.add(pkg)
            if host and pkg=='buildroot':folder=leg/'host-licenses/buildroot'
            else:
                # Some packages build from a differently named upstream archive.
                branches=list((leg/(host+'sources')).glob('*'))
                match=[b for b in branches if b.name==pkg+'-'+ver and (b/rel(source)).is_file()]
                if not match:match=[b for b in branches if b.name.startswith(pkg+'-') and (b/rel(source)).is_file()]
                need(len(match)==1,'Missing/ambiguous package source: '+pkg+' '+ver)
                folder=leg/(host+'licenses')/match[0].name
            notices.append(f'\n{host}{pkg} {ver}\nLicense: {license_}\nSource: {row["SOURCE SITE"]} / {source}')
            for s in texts:
                text=(folder/rel(s)).read_bytes();need(text.strip(),f'Empty notice {s}');notices.append(text.decode('utf-8',errors='replace'))
    need(want<=known,'Main guest components not accounted for')
    # Confirm every source, recipe and notice inventoried on disk is also the exact
    # content in the actual corresponding-source archive that crosses the boundary.
    expected={p.relative_to(d).as_posix():hf(p) for p in src.rglob('*') if p.is_file()}
    got={}
    with tarfile.open(d/names[-1],'r|gz') as t:
        for m in t:
            n=rel(m.name)
            if m.isdir():continue
            need(n in expected and n not in got,'Unexpected/duplicate source member '+n)
            if m.isreg():got[n]=hd(t.extractfile(m))
            elif m.islnk():got[n]=got.get(rel(m.linkname),'')
            else:raise SystemExit('Unsupported source member '+n)
    need(got==expected,'Source archive content mismatch')
    (d/'NOTICES.txt').write_text('\n\n'.join(notices)+'\n')
    (d/'SOURCE.json').write_text(json.dumps({'buildroot':'28a9639599778b052b72ac15045f42f96d917743','app_tree':os.environ['EMBEDDED_APP_TREE'],'base_guest':os.environ['EMBEDDED_GUEST_SHA256'],'run':os.environ['GITHUB_RUN_ID'],'attempt':os.environ['GITHUB_RUN_ATTEMPT'],'wrapper':os.environ['GITHUB_SHA'],'files':{n:{'size':(d/n).stat().st_size,'sha256':hf(d/n)} for n in (*names,'NOTICES.txt')}},sort_keys=True,indent=2)+'\n')
    put(d,{n:d/n for n in (*names,'SOURCE.json','NOTICES.txt')})
    print((d/'SOURCE.json').read_text())
def receive(targ,d,record):
    """No path traversal or auxiliary code executes; all bytes tied to sender's CI output."""
    need(re.fullmatch(r'[0-9a-f]{64}',record),'Non-hash sender provenance')
    expected=set(names)|{'SOURCE.json','NOTICES.txt'}
    need(not d.exists(),'Destination must be new');d.mkdir();seen=set()
    with tarfile.open(targ,'r|') as a:
        for m in a:
            n=m.name;need(n in expected and n not in seen and m.isreg() and 0<m.size<1610612736,'Unexpected capsule entry')
            p=d/n;p.parent.mkdir(exist_ok=True);seen.add(n)
            with p.open('xb') as out:
                import shutil;shutil.copyfileobj(a.extractfile(m),out,1048576)
    need(seen==expected and hf(d/'SOURCE.json')==record,'Cross-job source record mismatch')
    provenance=json.loads((d/'SOURCE.json').read_text())
    for k,e in [('app_tree','EMBEDDED_APP_TREE'),('base_guest','EMBEDDED_GUEST_SHA256'),('run','GITHUB_RUN_ID'),('attempt','GITHUB_RUN_ATTEMPT'),('wrapper','GITHUB_SHA')]:need(provenance[k]==os.environ[e],'Wrong '+k)
    need(provenance['buildroot']=='28a9639599778b052b72ac15045f42f96d917743' and set(provenance['files'])==set(names)|{'NOTICES.txt'},'Unexpected provenance')
    for n,rec in provenance['files'].items():need(rec=={'size':(d/n).stat().st_size,'sha256':hf(d/n)},'Transferred bytes differ: '+n)
    print((d/'SOURCE.json').read_text())
if __name__=='__main__':
    if sys.argv[1]=='audit':audit(Path(sys.argv[2]),Path(sys.argv[3]),sys.argv[4])
    elif sys.argv[1]=='receive':receive(Path(sys.argv[2]),Path(sys.argv[3]),sys.argv[4])
    else:raise SystemExit('Expected audit or receive')
