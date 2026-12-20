#!/usr/bin/env python3
"""No cloud account, SSH key, password, guest image, app or source artifact is shared."""
import base64, json, pathlib, sys
source, seed = map(pathlib.Path, sys.argv[1:])
names = ('OMHOperatorVM.c', 'OMHOperatorVM.h', 'mini-rv32ima.h', 'default64mbdtc.h', 'MINIRV32-LICENSE.txt')
def entry(path, data, perm='0644'):
    return {'path':path,'encoding':'b64','permissions':perm,'content':base64.b64encode(data).decode('ascii')}
code = r"""#!/bin/bash
set -eu
trap 'echo OMH_HOST_PREFLIGHT_FAIL >/dev/ttyAMA0; sync; /sbin/poweroff -f' ERR
: > /tmp/omh-probe.log
cd /opt/omh-compile
test "$(uname -m)" = aarch64
export DEBIAN_FRONTEND=noninteractive
apt-get -o Acquire::Retries=1 -o Acquire::http::Timeout=16 -qq update >>/tmp/omh-probe.log 2>&1
apt-get -o Acquire::Retries=1 -qq -y --no-install-recommends install gcc libc6-dev >>/tmp/omh-probe.log 2>&1
a=$(date +%s)
for n in 1 2 3; do gcc -std=c11 -fwrapv -O2 -c OMHOperatorVM.c -o "core$n.o"; done
b=$(date +%s)
cmp core1.o core2.o; cmp core2.o core3.o
n=$(getconf _NPROCESSORS_ONLN); r=$(awk '/^MemTotal:/{print $2}' /proc/meminfo); f=$(df -Pk / | awk 'NR==2{print $4}')
printf 'OMH_HOST_PREFLIGHT_OK cpu=%s ram_kib=%s disk_kib=%s three_c_build_s=%s\n' "$n" "$r" "$f" "$((b-a))" >/dev/ttyAMA0
sync; /sbin/poweroff -f
"""
seed.mkdir(parents=True,exist_ok=True)
files=[entry('/opt/omh-compile/'+n,(source/n).read_bytes()) for n in names]
files.append(entry('/usr/local/bin/omh-preflight',code.encode(),'0700'))
cloud={'users':[],'disable_root':True,'ssh_pwauth':False,'write_files':files,'runcmd':[['/usr/local/bin/omh-preflight']]}
(seed/'user-data').write_text('#cloud-config\n'+json.dumps(cloud,sort_keys=True)+'\n')
(seed/'meta-data').write_text('instance-id: omh-same-machine-preflight-v1\nlocal-hostname: omh-preflight\n')
