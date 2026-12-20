import os, pathlib,re,subprocess,sys,time
phase,raw,fw=sys.argv[1:];assert phase in ('fetch','compile');w=pathlib.Path(raw)
# First boot retrieves only published package sources, with no inbound port, user input, capsule disk or production data.
# Second boot compiles with NO network devices. CI credentials are never forwarded.
cmd=['qemu-system-aarch64','-accel','tcg,thread=multi','-machine','virt,gic-version=3','-cpu','cortex-a72','-smp','3','-m','3584','-bios',fw,'-display','none','-monitor','none','-serial','stdio','-no-reboot','-drive',f'if=virtio,file={w}/run.qcow2,format=qcow2','-drive',f'if=virtio,file={w}/seed-{phase}.iso,format=raw,readonly=on']
if phase=='fetch':cmd+=['-nic','user,model=virtio-net-pci'];budget=35*60
else:
 cmd+=['-nic','none','-drive',f'if=none,id=paired,file={w}/capsule.raw,format=raw','-device','virtio-blk-pci,drive=paired,serial=omh-term-capsule-v1']
 budget=230*60
started=time.monotonic();log=w/(phase+'.log')
with log.open('wb') as out:
 try: r=subprocess.run(cmd,stdin=subprocess.DEVNULL,stdout=out,stderr=subprocess.STDOUT,timeout=budget)
 except subprocess.TimeoutExpired:raise SystemExit(f'{phase}: elapsed time budget exceeded after {budget}s; no output accepted')
buf=log.read_bytes()
fails=re.findall(rb'OMH_STAGE_FAIL phase=(fetch|compile) section=(host_deps|bootstrap|fetch_pinned_sources|offline|build|audit|local_disk) category=(disk_full|memory_limit|offline_input_missing|guest_shell_timeout|other)(?:\r?\n)',buf)
if fails:raise SystemExit('Guest stage failed: '+','.join(a.decode()+'/'+b.decode()+'/'+c.decode() for a,b,c in fails))
assert r.returncode==0, f'Guest {phase} exit code {r.returncode}'
if phase=='fetch': assert len(re.findall(rb'OMH_FETCH_PINNED_SOURCES_OK\r?\n',buf))==1,'Missing fetch receipt'
else:
 marks=re.findall(rb'OMH_OFFLINE_SOURCE_AND_PAIRED_DISK_OK record=([a-f0-9]{64})\r?\n',buf);assert len(marks)==1,'Missing paired provenance receipt'
 (w/'verified-record').write_bytes(marks[0]+b'\n')
print(f'{phase}: verified private guest completion after {int(time.monotonic()-started)} seconds')
