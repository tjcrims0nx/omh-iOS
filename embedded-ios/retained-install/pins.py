import hashlib,re,sys,zipfile,shutil,stat,pathlib
from pathlib import Path
from gate import require, OLD, NEW
BASE='8cc285b3ffead598baae3f8536141b80ce4174c8'
GUEST={
 'old':(OLD,'1191bccf97b897c9a982fdc1e169c7ce993e07a5465efafd93353181f9328ecb','ae74f6b6e15d78111ffba5037c2caf8ac07ace97','16262178f3814e85e7df02faa5f0962c38386dee','50580575799'),
 'new':(NEW,'419ef49252e691941dc4a2f519b41c9fd30e36bdbb587a7ad1cfc4f34e8ebef8','8e9fa424f627304828946f4deb1de0d525c6aa2d','3e866b5ddd9dbf9738c188d1d90dffcba41115a1','50598119167')
}
RT='9a9924b2f69aa885225c4bd431c9fa45f0981eea6cb7e048832fd1532f37e423'
def pins(kind,raw):
    def get(name,pat):
        values=re.findall(r"^  EMBEDDED_"+name+r": '("+pat+r")'$",raw,re.M)
        require(len(values)==1,'ambiguous/missing pin '+name)
        return values[0]
    digest,_,src,wrapper,run=GUEST[kind]
    require(get('BASE_SHA','[a-f0-9]{40}')==BASE,'wrong source base')
    if kind=='new': require((get('BASE_SHA','[a-f0-9]{40}'),get('GUEST_SHA256','[a-f0-9]{64}'),get('GUEST_SOURCE_TREE','[a-f0-9]{40}'),get('GUEST_WORKFLOW_SHA','[a-f0-9]{40}'),get('GUEST_RUN','[0-9]+'))==(BASE,digest,src,wrapper,run),'different image requires independent source review and updated pins')
    patch,tree,clean=get('OVERLAY_SHA256','[a-f0-9]{64}'),get('APP_TREE','[a-f0-9]{40}'),get('CLEAN_TREE','[a-f0-9]{40}')
    if kind=='old':require((patch,tree,clean)==('d84dac1c31c8611a9e734caaf0ea07806ec463049a3802d215fc36a9724bc2c3','ae74f6b6e15d78111ffba5037c2caf8ac07ace97','212df1c828aefc6443348a299e8eb728a237e328'),'old app pin changed')
    return patch,tree,clean,digest,(RT if kind=='new' else 'not_used')
def unpack(kind,f,out):
    digest,zsha,source,wrapper,_=GUEST[kind]
    require(hashlib.sha256(f.read_bytes()).hexdigest()==zsha,'wrong artifact bytestream')
    tar='omh-mobile-root.tar.gz'
    values={'embedded-app-source.txt':source+'\n','embedded-workflow-source.txt':wrapper+'\n',tar+'.sha256':digest+'\n'}
    if kind=='new':values.update({'embedded-runtime-source.sha256':RT+'\n',tar+'.proof':'OMH_GUEST_STATUS_PROOF_V2_PASS\nOMH_GUEST_RUNTIME_SMOKE_V2_PASS\n'})
    with zipfile.ZipFile(f) as z:
        infos=z.infolist()
        require(len(infos)==len(values)+1 and {i.filename for i in infos}==set(values)|{tar},'unexpected artifact member')
        out.mkdir(exist_ok=True)
        for i in infos:
            require((i.external_attr>>16)&0o170000 in (0,stat.S_IFREG) and i.file_size<=(200<<20 if i.filename==tar else 4096),'unexpected member type/size')
            if i.filename in values:require(z.read(i).decode()==values[i.filename],'artifact marker mismatch')
            with (out/i.filename).open('xb') as fp,z.open(i) as data:shutil.copyfileobj(data,fp)
if __name__=='__main__':
    if sys.argv[1]=='unpack':unpack(sys.argv[2],Path(sys.argv[3]),Path(sys.argv[4]))
    else:print(*pins(sys.argv[1],Path(sys.argv[2]).read_text()))
