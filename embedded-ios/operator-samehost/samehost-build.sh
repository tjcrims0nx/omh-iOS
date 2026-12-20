#!/bin/bash
set -euo pipefail
umask 077
test "$(uname -s)/$(uname -m)" = Darwin/arm64
test "$GITHUB_REPOSITORY" = tjcrims0nx/omh-iOS
test "$GITHUB_REF" = refs/heads/test/ios-native-chat
proof="$GITHUB_WORKSPACE/embedded-ios/operator-samehost"; app="$RUNNER_TEMP/OpenMindExpandedSource"
test "$(git -C "$app" write-tree)" = "$EMBEDDED_APP_TREE"
work=$(mktemp -d "$RUNNER_TEMP/operator-local-vm.XXXXXX"); trap '[[ "$work" == "$RUNNER_TEMP"/operator-local-vm.* ]] && rm -rf -- "$work"' EXIT
cd "$work"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
command -v qemu-system-aarch64 >/dev/null || brew install qemu
fw="$(brew --prefix qemu)/share/qemu/edk2-aarch64-code.fd";test -s "$fw"
# Fail closed if there is not room for the measured cross-GCC build. The thin VM root consumes only used blocks.
size=$(python3 -c 'import shutil,sys; n=shutil.disk_usage(".").free//(1024**3);assert n>=12,"less than 12 GiB free";print(min(26,n-1))')
printf 'Initial host free permits a %s GiB sparse build volume.\n' "$size"
curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --location --silent --show-error --max-time 200 --retry 1 https://cloud-images.ubuntu.com/minimal/releases/noble/release-20261203/ubuntu-24.04-minimal-cloudimg-arm64.img -o base.img
printf '%s  base.img\n' 2918d259f1cf0139b452a6c77d780bda5bffd32368f9065931273947737910f7 | shasum -a256 -c -
qemu-img info --output=json base.img | python3 -c 'import sys,json; d=json.load(sys.stdin); assert d["format"]=="qcow2" and not d.get("backing-filename")'
qemu-img create -q -f qcow2 -F qcow2 -b "$work/base.img" run.qcow2 "${size}G"
for phase in fetch compile; do
 python3 "$proof/vm-seed.py" "$phase" "$work" "$app" "$proof"
 hdiutil makehybrid -quiet -o "$work/seed-$phase.iso" -iso -joliet -default-volume-name cidata "$work/seed-$phase"
 if [[ "$phase" == compile ]]; then qemu-img create -q -f raw capsule.raw 768M; fi
 python3 "$proof/vm-boot.py" "$phase" "$work" "$fw"
done
record=$(cat verified-record); [[ "$record" =~ ^[a-f0-9]{64}$ ]]
python3 "$proof/local_block.py" host "$work/capsule.raw" "$work/capsule.tar" "$record"
# Stops if any corresponding source, image, pin or notice fails to match this source run and app.
python3 "$proof/audit.py" receive "$work/capsule.tar" "$RUNNER_TEMP/verified-operator" "$record" > "$work/receipt-internal.json"
printf 'Local audited operator source record SHA-256: %s\n' "$record"
(cd "$RUNNER_TEMP/verified-operator"; shasum -a256 build/* NOTICES.txt omh-operator-corresponding-source.tar.gz)
