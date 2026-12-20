#!/bin/bash
# Bounded infrastructure viability measurement, not an Apple terminal acceptance test.
set -euo pipefail
test "$(uname -s)/$(uname -m)" = Darwin/arm64
test -n "${RUNNER_TEMP:-}" && test -d "$RUNNER_TEMP"
[[ -n "${1:-}" && -d "$1" ]]
command -v brew >/dev/null; command -v xcrun >/dev/null; command -v hdiutil >/dev/null
my=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "$RUNNER_TEMP/omh-samehost.XXXXXX"); chmod 700 "$work"; trap 'test -n "$work" && [[ "$work" = "$RUNNER_TEMP"/omh-samehost.* ]] && rm -rf -- "$work"' EXIT
python3 - "$work" <<'CHECK'
import os,re,shutil,subprocess,sys,json
if shutil.disk_usage(sys.argv[1]).free < 10*1024**3:raise SystemExit('Preflight: under 10 GiB host storage; did not start QEMU')
d=json.loads(subprocess.check_output(['xcrun','simctl','list','devices','available','-j']))['devices']
for family in ['iPhone','iPad']:
    assert any(any(a.get('isAvailable') and a['name'].startswith(family+' ') for a in xs) for k,xs in d.items() if k.startswith('com.apple.CoreSimulator.SimRuntime.iOS-')),family
print('Native iOS simulator device templates found: iPhone and iPad (not tested)')
CHECK
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
command -v qemu-system-aarch64 >/dev/null || brew install qemu
fw="$(brew --prefix qemu)/share/qemu/edk2-aarch64-code.fd"; test -s "$fw"
qemu-system-aarch64 --version | head -1
cd "$work"
img=https://cloud-images.ubuntu.com/minimal/releases/noble/release-20261203/ubuntu-24.04-minimal-cloudimg-arm64.img
curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --location --silent --show-error --max-time 150 --retry 1 "$img" -o base.img
printf '%s  base.img\n' 2918d259f1cf0139b452a6c77d780bda5bffd32368f9065931273947737910f7 | shasum -a 256 -c -
qemu-img info --output=json base.img | python3 -c 'import json,sys;d=json.load(sys.stdin);assert d["format"]=="qcow2" and not d.get("backing-filename")'
qemu-img create -q -f qcow2 -F qcow2 -b "$work/base.img" "$work/run.qcow2" 12G
python3 "$my/make-seed.py" "$1" "$work/seed"
hdiutil makehybrid -quiet -o "$work/seed.iso" -iso -joliet -default-volume-name cidata "$work/seed"
python3 - "$work" "$fw" <<'RUN'
import os,re,subprocess,sys,time
from pathlib import Path
w=Path(sys.argv[1]); start=time.monotonic()
# Ordinary software emulation. No HVF, incoming forwards, SSH, guest-agent or host mounts.
cmd=['qemu-system-aarch64','-accel','tcg,thread=multi','-machine','virt,gic-version=3','-cpu','cortex-a72','-smp','3','-m','3584',
     '-bios',sys.argv[2],'-display','none','-monitor','none','-serial','stdio','-no-reboot',
     '-nic','user,model=virtio-net-pci','-drive',f'if=virtio,file={w}/run.qcow2,format=qcow2',
     '-drive',f'if=virtio,file={w}/seed.iso,format=raw,readonly=on']
with (w/'serial.log').open('wb') as log:
    run=subprocess.run(cmd,stdin=subprocess.DEVNULL,stdout=log,stderr=subprocess.STDOUT,timeout=1100,check=False)
data=(w/'serial.log').read_bytes()
m=re.findall(rb'OMH_HOST_PREFLIGHT_OK cpu=(\d{1,2}) ram_kib=(\d{1,9}) disk_kib=(\d{1,11}) three_c_build_s=(\d{1,5})(?:\r?\n)',data)
if len(m)!=1 or b'OMH_HOST_PREFLIGHT_FAIL' in data or run.returncode!=0:raise SystemExit('No unique success marker from the powered-down Linux guest')
cpu,mem,free,seconds=map(int,m[0]);assert cpu==3 and mem>=3_000_000 and seconds<600
print(f'QEMU_TCG_LINUX_BOOT_AND_NATIVE_ARM_CC_OK cores={cpu} ram_kib={mem} guest_free_kib={free} three_C_compiles_s={seconds} wall_s={int(time.monotonic()-start)}')
print('PROBE ONLY: full GCC/Buildroot, actual iPhone/iPad tests and visual review are UNTESTED')
RUN
