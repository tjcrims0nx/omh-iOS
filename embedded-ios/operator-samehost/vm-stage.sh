#!/bin/bash
# Executed by cloud-init in a fresh digest-verified ephemeral local Ubuntu VM only.
set -Eeuo pipefail
umask 022
phase=${1:?}; [[ "$phase" = fetch || "$phase" = compile ]]
stage=bootstrap
# Emit only enum-only failure location; no guest/compiler/OS stdout crosses the serial boundary.
fail() {
  trap - ERR; set +e
  log="/var/log/omh-$phase-local-only.log"; why=other
  if test -f "$log"; then
    if tail -c 262144 "$log" | grep -Fi 'No space left on device' >/dev/null; then why=disk_full
    elif tail -c 262144 "$log" | grep -Ei 'Killed signal|out of memory|cannot allocate memory' >/dev/null; then why=memory_limit
    elif tail -c 262144 "$log" | grep -Ei 'could not resolve|network is unreachable|unable to resolve' >/dev/null; then why=offline_input_missing
    elif tail -c 262144 "$log" | grep -Fi 'terminal timeout' >/dev/null; then why=guest_shell_timeout
    fi
  fi
  printf 'OMH_STAGE_FAIL phase=%s section=%s category=%s\n' "$phase" "$stage" "$why" > /dev/ttyAMA0
  sync; /sbin/poweroff -f; exit 1
}
trap fail ERR
exec >> "/var/log/omh-$phase-local-only.log" 2>&1
export HOME=/root LC_ALL=C DEBIAN_FRONTEND=noninteractive
root=/home/omhworker/input; br=/home/omhworker/buildroot; out=/home/omhworker/out
run_as() { runuser -u omhworker -- env HOME=/home/omhworker LC_ALL=C PATH=/usr/local/bin:/usr/bin:/bin "$@"; }
if [[ "$phase" = fetch ]]; then
  stage=host_deps
  apt-get -o Acquire::Retries=1 -qy update
  apt-get -o Acquire::Retries=1 -qy --no-install-recommends install bc binutils bison build-essential bzip2 ca-certificates cpio file flex gawk git gzip libelf-dev libssl-dev make perl python3 rsync unzip wget xz-utils
  apt-get clean
  useradd -m -s /bin/bash omhworker; chmod 700 /home/omhworker
  run_as mkdir -m 700 "$root"
  run_as tar --no-same-owner --no-same-permissions -xf /var/tmp/omh-public-input.tar -C "$root"
  rm -f /var/tmp/omh-public-input.tar
  stage=fetch_pinned_sources
  run_as git init -q "$br"
  run_as git -C "$br" -c credential.helper= fetch --no-tags --depth=1 https://github.com/buildroot/buildroot.git 28a9639599778b052b72ac15045f42f96d917743
  run_as git -C "$br" checkout -q --detach FETCH_HEAD
  test "$(run_as git -C "$br" rev-parse HEAD)" = 28a9639599778b052b72ac15045f42f96d917743
  needcfg="$root/clean-ios/operator-source"
  run_as make -C "$br" O=/home/omhworker/download-only BR2_EXTERNAL="$needcfg" BR2_DEFCONFIG="$needcfg/omh_defconfig" defconfig
  # Includes target and host package sources for the selected dependency graph. No product is built.
  run_as make -C "$br" O=/home/omhworker/download-only BR2_EXTERNAL="$needcfg" source
  test ! -e "$out"
  echo OMH_FETCH_PINNED_SOURCES_OK >/dev/ttyAMA0
else
  stage=offline
  test "$(ls /sys/class/net)" = lo
  test ! -d "$out"
  # The public provenance numbers are not secrets. No authentication token enters this VM.
  source /etc/omh-public-pins.env
  for k in EMBEDDED_APP_TREE EMBEDDED_GUEST_SHA256 GITHUB_SHA GITHUB_RUN_ID GITHUB_RUN_ATTEMPT;do export "$k";done
  stage=build
  run_as env JOBS=3 bash "$root/clean-ios/operator-source/build.sh" "$br" "$out"
  stage=audit
  digest=$(run_as git -C "$br" archive --format=tar --prefix=buildroot/ 28a9639599778b052b72ac15045f42f96d917743 | gzip -n | sha256sum | cut -d' ' -f1)
  run_as env EMBEDDED_APP_TREE="$EMBEDDED_APP_TREE" EMBEDDED_GUEST_SHA256="$EMBEDDED_GUEST_SHA256" GITHUB_SHA="$GITHUB_SHA" GITHUB_RUN_ID="$GITHUB_RUN_ID" GITHUB_RUN_ATTEMPT="$GITHUB_RUN_ATTEMPT" python3 "$root/audit.py" audit "$out/candidate" "$root" "$digest"
  stage=local_disk
  record=$(sha256sum "$out/candidate/SOURCE.json" | cut -d' ' -f1)
  [[ "$record" =~ ^[0-9a-f]{64}$ ]]
  python3 "$root/local_block.py" guest "$out/candidate/capsule.tar" "$record"
  printf 'OMH_OFFLINE_SOURCE_AND_PAIRED_DISK_OK record=%s\n' "$record" >/dev/ttyAMA0
fi
sync; /sbin/poweroff -f
