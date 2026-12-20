"""Black-box retained iOS install: conditions are checked against an isolated synthetic simulator, never a user's phone."""
import argparse, hashlib, json, os, pathlib, plistlib, re, stat, subprocess, sys, uuid
P = pathlib.Path
BUNDLE = 'app.jackfruit686.openmind-harness.embedded'
SEED = 'testSeedOneApprovedReceiptInOlderInstalledApp'
CHECK = 'testReviewSelectSaveAndReopenWithoutReexecution'
OLD = '872a92a770031faa858ee8d5929a4ea8a7895dc1be3ce63bbb46de2d891fffae'
NEW = 'c234f3479dc2736258006128d40532d0209754497784dbfd2aae28f1b9983ec9'
RESULT = 'OpenMind Harness local workspace verified.\n'
def require(condition, why):
    if not condition: raise ValueError(why)
def file(root, rel, limit, missing=False):
    # Lstat every component below the caller-selected container; reject links or other types.
    path = P(root)
    for bit in P(rel).parts:
        require(bit not in ('..','.','/'), 'bad relative component')
        path /= bit
        try: mode=path.lstat().st_mode
        except FileNotFoundError:
            if missing: return None
            raise
        require(not stat.S_ISLNK(mode),'unexpected symlink')
        if path != root / rel: require(stat.S_ISDIR(mode),'non-directory parent')
    st=path.stat()
    require(stat.S_ISREG(st.st_mode) and st.st_size<=limit, 'unexpected proof file type/size')
    return path.read_bytes()
def sha(data): return hashlib.sha256(data).hexdigest()
def task_data(container, digest, optional=False):
    base=P('Library/Application Support/EmbeddedOpenMindGuest')/digest
    require(file(container,base/'bundled-image.sha256',256).decode()==digest, 'wrong installed image stamp')
    return file(container,base/'data/root/workspace/.omh/tasks.json',2*1024*1024,optional)
def seed(raw):
    data=json.loads(raw)
    require(type(data)==dict and data.get('version')==2 and type(data.get('tasks'))==list and len(data['tasks'])==1,'expected exactly one old task')
    t=data['tasks'][0]
    require(t.get('kind')=='workspace.read' and t.get('status')=='completed' and type(t.get('attempts'))==int and t['attempts']==1 and t.get('result')==RESULT and t.get('input')=={'path':'omh-local-workspace.txt'},'not one authentic completed bundled example')
    ident=t.get('id',''); require(str(uuid.UUID(ident))==ident and uuid.UUID(ident).version==4, 'invalid task UUID')
    return ident
def assert_empty(raw):
    if raw is not None:
        data=json.loads(raw)
        require(data.get('version')==2 and data.get('tasks')==[],'candidate active queue contains old/replayed tasks')
def run(*cmd,capture=False):
    return subprocess.run([str(s) for s in cmd],check=True,stdout=subprocess.PIPE if capture else None,text=True).stdout
def check_results(tree, target):
    leaves=[]
    def visit(node):
        if isinstance(node,dict):
            if node.get('nodeType')=='Test Case':
                leaves.append((node.get('nodeIdentifier'),node.get('result')))
            for v in node.values():visit(v)
        elif isinstance(node,list):
            for v in node: visit(v)
    visit(tree)
    require(len(leaves)==1 and leaves[0][1]=='Passed', 'unexpected, skipped, repeated, or failed test results: '+str(leaves))
    expected='RetainedHistoryTests/'+target
    name=(leaves[0][0] or '').removesuffix('()')
    require(name==expected or name.endswith('/'+expected) or name.endswith('.'+expected),'wrong test identifier')
def check_summary(s):
    for key,n in (('totalTestCount',1),('passedTests',1),('failedTests',0),('skippedTests',0),('expectedFailures',0)):
        require(type(s.get(key)) is int and s[key]==n,'unexpected XCTest summary '+key)
    require(s.get('result')=='Passed','suite summary is not passed')
def app_id(path, expected):
    p=plistlib.loads(file(path,P('Info.plist'),1<<20))
    require(p['CFBundleIdentifier']==BUNDLE and p.get('CFBundleSupportedPlatforms')==['iPhoneSimulator'],'not the expected simulator app')
    exe=p['CFBundleExecutable']; require(re.fullmatch(r'[A-Za-z0-9_.-]+',exe),'unsafe executable')
    image=file(path,P('omh-mobile-root.tar.gz'),200<<20)
    require(sha(image)==expected and file(path,P('omh-mobile-root.tar.gz.sha256'),256).decode().strip()==expected,'wrong app image')
    return sha(file(path,P(exe),100<<20))
def select_sim(family):
    opts=json.loads(run('xcrun','simctl','list','devices','available','-j',capture=True))['devices']
    key='com.apple.CoreSimulator.SimRuntime.iOS-'
    for s in sorted((a for a in opts if a.startswith(key)),key=lambda a:tuple(map(int,a[len(key):].split('-'))),reverse=True):
        for dev in opts[s]:
            if dev['isAvailable'] and dev['name'].startswith(family+' '):
                return run('xcrun','simctl','create','OMH retained '+family,dev['deviceTypeIdentifier'],s,capture=True).strip()
    raise ValueError('requested simulator family unavailable')
def capture_screens(result,target):
    directory=result.parent/('export-'+target)
    run('xcrun','xcresulttool','export','attachments','--path',result,'--output-path',directory)
    dest=result.parent/'screens';dest.mkdir(exist_ok=True)
    expected={'01-seed-approved'} if target==SEED else {'02-reviewed','03-saved','04-saved-after-relaunch'}
    found=set()
    for tests in json.loads((directory/'manifest.json').read_text()):
        for a in tests.get('attachments',[]):
            name=P(a.get('suggestedHumanReadableName') or '').stem
            matches=[key for key in expected if re.fullmatch('Retained-'+key+r'(?:_[A-Za-z0-9_-]{1,100})?',name)]
            if len(matches)!=1: continue
            key=matches[0]
            require(key not in found,'duplicate UI evidence')
            source=P(a['exportedFileName'])
            require(source.name==str(source) and source.suffix.lower() in {'.png','.jpg','.jpeg'},'unexpected attachment name or format')
            b=file(directory,source,12<<20)
            require(len(b)>50 and ((source.suffix.lower()=='.png' and b.startswith(bytes.fromhex('89504e470d0a1a0a'))) or (source.suffix.lower() in {'.jpg','.jpeg'} and b.startswith(bytes.fromhex('ffd8ff')))),'screenshot bytes invalid')
            (dest/('Retained-'+key+source.suffix.lower())).write_bytes(b);found.add(key)
    require(found==expected,'missing exact retained-install UI evidence')
def stage(udid, products, result, target, expected):
    apps=list(products.glob('Debug-iphonesimulator/OpenMindEmbedded.app'))
    configs=list(products.glob('*.xctestrun'))
    require(len(apps)==1 and len(configs)==1,'must supply real unambiguous separately built Simulator products')
    executable=app_id(apps[0], expected)
    run('xcrun','simctl','install',udid,apps[0])
    run('xcodebuild','test-without-building','-xctestrun',configs[0],'-destination','platform=iOS Simulator,id='+udid,'-parallel-testing-enabled','NO','-only-testing:OpenMindEmbeddedUITests/RetainedHistoryTests/'+target,'-resultBundlePath',result)
    tree=json.loads(run('xcrun','xcresulttool','get','test-results','tests','--path',result,capture=True))
    check_results(tree,target)
    summary=json.loads(run('xcrun','xcresulttool','get','test-results','summary','--path',result,capture=True))
    check_summary(summary)
    capture_screens(result,target)
    installed=P(run('xcrun','simctl','get_app_container',udid,BUNDLE,'app',capture=True).strip())
    require(app_id(installed,expected)==executable,'installed simulator executable differs from build')
    return P(run('xcrun','simctl','get_app_container',udid,BUNDLE,'data',capture=True).strip()), executable
def main():
    p=argparse.ArgumentParser();p.add_argument('family',choices=['iPhone','iPad']);p.add_argument('old',type=P);p.add_argument('new',type=P);p.add_argument('out',type=P);a=p.parse_args()
    require(a.old.resolve()!=a.new.resolve(),'two distinct build products required')
    a.out.mkdir(parents=True,exist_ok=False)
    sim=select_sim(a.family)
    try:
        run('xcrun','simctl','boot',sim);run('xcrun','simctl','bootstatus',sim,'-b')
        old,oldexe=stage(sim,a.old,a.out/'Seed.xcresult',SEED,OLD)
        original=task_data(old,OLD); ident=seed(original)
        token=os.urandom(32)
        marker=P('Library/Application Support')/('retention-proof-'+str(uuid.uuid4()))
        with (old/marker).open('xb') as f:f.write(token)
        marker_ino=(old/marker).stat().st_ino
        new,newexe=stage(sim,a.new,a.out/'Retain.xcresult',CHECK,NEW)
        require(file(new,marker,64)==token and (new/marker).stat().st_ino==marker_ino,'container not retained across replacement')
        require(task_data(new,OLD)==original,'old queue changed')
        assert_empty(task_data(new,NEW,optional=True))
        receipt=file(new,P('Library/Application Support/OMHWorkspaceReceipts/v1.index'),65536)
        require(receipt==(OLD+' '+ident+'\n').encode('ascii'),'archive must contain exactly original UUID and image, once, with no guest data')
        receipt_json={'family':a.family,'old_image':OLD,'new_image':NEW,'old_executable':oldexe,'new_executable':newexe,'old_queue_before_and_after':sha(original),'synthetic_task_id':ident,'archived_receipt_sha256':sha(receipt),'verified_tests':[SEED,CHECK],'retained_container':True,'new_active_queue_empty':True}
        (a.out/'summary.json').write_text(json.dumps(receipt_json,sort_keys=True,indent=2)+'\n')
    finally:
        subprocess.run(['xcrun','simctl','shutdown',sim],check=False)
        run('xcrun','simctl','delete',sim)
if __name__=='__main__': main()
