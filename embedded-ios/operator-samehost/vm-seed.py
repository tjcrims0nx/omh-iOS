import base64,io,json,os,re,tarfile,hashlib,sys
from pathlib import Path
phase,work,app,proof=sys.argv[1:];assert phase in ('fetch','compile')
work,app,proof=map(Path,(work,app,proof))
folder=work/('seed-'+phase);folder.mkdir()
def item(path,bs,mode='0644'):
 return dict(path=path,encoding='b64',permissions=mode,content=base64.b64encode(bs).decode())
files=[item('/usr/local/sbin/omh-stage',(proof/'vm-stage.sh').read_bytes(),'0700')]
if phase=='fetch':
 names='clean-ios/operator-source/Config.in clean-ios/operator-source/README.md clean-ios/operator-source/build.sh clean-ios/operator-source/external.desc clean-ios/operator-source/external.mk clean-ios/operator-source/linux.config clean-ios/operator-source/make-pin.py clean-ios/operator-source/omh_defconfig clean-ios/operator-source/uclibc-softfloat.fragment clean-ios/Embedded/OperatorVM/MINIRV32-LICENSE.txt clean-ios/Embedded/OperatorVM/OMHOperatorVM.c clean-ios/Embedded/OperatorVM/OMHOperatorVM.h clean-ios/Embedded/OperatorVM/default64mbdtc.h clean-ios/Embedded/OperatorVM/mini-rv32ima.h clean-ios/scripts/operator-core-test.py'.split()
 buf=io.BytesIO()
 with tarfile.open(fileobj=buf,mode='w') as arc:
  for n in names+['audit.py','local_block.py']:
   p=(app if n in names else proof)/n
   assert p.is_file() and not p.is_symlink() and p.stat().st_size<100_000
   b=p.read_bytes();i=tarfile.TarInfo(n);i.size=len(b);i.mode=0o644;i.mtime=1704067200;arc.addfile(i,io.BytesIO(b))
 assert len(buf.getvalue())<160_000
 files.append(item('/var/tmp/omh-public-input.tar',buf.getvalue()))
else:
 values=[]
 for n,pattern in [('EMBEDDED_APP_TREE','[a-f0-9]{40}'),('EMBEDDED_GUEST_SHA256','[a-f0-9]{64}'),('GITHUB_SHA','[a-f0-9]{40}'),('GITHUB_RUN_ID','[1-9][0-9]{0,18}'),('GITHUB_RUN_ATTEMPT','[1-9][0-9]{0,5}')]:
  v=os.environ[n];assert re.fullmatch(pattern,v),n; values.append(f'{n}={v}')
 files.append(item('/etc/omh-public-pins.env',('\n'.join(values)+'\n').encode()))
config={'users':[],'disable_root':True,'ssh_pwauth':False,'write_files':files,'runcmd':[['/usr/local/sbin/omh-stage',phase]]}
(folder/'user-data').write_text('#cloud-config\n'+json.dumps(config,sort_keys=True)+'\n')
(folder/'meta-data').write_text(f'instance-id: omh-samehost-{phase}-v1\nlocal-hostname: omh-local-build\n')
