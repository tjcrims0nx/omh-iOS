#!/bin/bash
# Never run in public GitHub Actions. All local evidence and attachments stay local.
set -euo pipefail
test "$(uname -s)/$(uname -m)" = Darwin/arm64
test -z "${GITHUB_ACTIONS:-}" || { echo 'Private operator acceptance must run outside public Actions.' >&2;exit 1; }
umask 077
root=$(git rev-parse --show-toplevel); export GITHUB_WORKSPACE="$root"
ci="$root/embedded-ios/operator-apple-proof"
test -s "$ci/PROOF-SOURCES-SHA256"
: "${GITHUB_RUN_ID:?private producing run receipt identity required}"
: "${GITHUB_RUN_ATTEMPT:?private producing attempt required}"
: "${GITHUB_SHA:?private producing wrapper commit required}"
test "$GITHUB_SHA" = "$(git -C "$root" rev-parse HEAD)"
[[ "$GITHUB_RUN_ID" =~ ^[1-9][0-9]*$ && "$GITHUB_RUN_ATTEMPT" =~ ^[1-9][0-9]*$ && "$GITHUB_SHA" =~ ^[a-f0-9]{40}$ ]]
export GITHUB_REPOSITORY=tjcrims0nx/omh-iOS GITHUB_REF=refs/heads/test/ios-native-chat
export EMBEDDED_BASE_SHA=8cc285b3ffead598baae3f8536141b80ce4174c8
export EMBEDDED_APP_TREE=f66bd49946b280cc3577801c24b4db7b9c4f9a9e EMBEDDED_CLEAN_TREE=3ec6ed35d578ad6996b9a4ffd48739f92bb309eb
export EMBEDDED_GUEST_SHA256=c234f3479dc2736258006128d40532d0209754497784dbfd2aae28f1b9983ec9 EMBEDDED_GUEST_SOURCE_TREE=8e9fa424f627304828946f4deb1de0d525c6aa2d EMBEDDED_GUEST_WORKFLOW_SHA=3e866b5ddd9dbf9738c188d1d90dffcba41115a1
capsule="${1:?private local audited capsule.tar, absolute path}";trusted="${2:?separately verified public SOURCERECORD sha256}"; guest="${3:?private local original pinned Harness guest directory}"; output="${4:?new absolute local evidence path}"
[[ "$capsule" == /* && "$guest" == /* && "$output" == /* && "$trusted" =~ ^[a-f0-9]{64}$ ]]
[[ "$capsule" != "$output" && "$guest" != "$output" ]];test ! -e "$output";mkdir -m 700 "$output"
test "$(git -C "$root" rev-parse --show-toplevel)" = "$root";( cd "$ci"; shasum -a 256 -c PROOF-SOURCES-SHA256 )
# Independent private worktree, freshly created simulator and app data per family.
run_family() (
    set -euo pipefail
    export EMBEDDED_FAMILY="$1" RUNNER_TEMP="$output/$1";mkdir -m 700 "$RUNNER_TEMP"
    export GITHUB_ENV="$RUNNER_TEMP/sim-id";cd "$root"
    bash "$ci/materialize.sh"
    python3 "$ci/audit.py" receive "$capsule" "$RUNNER_TEMP/verified-operator" "$trusted"
    work="$RUNNER_TEMP/OpenMindExpandedSource";mkdir -p "$work/build"
    for f in embedded-app-source.txt embedded-workflow-source.txt omh-mobile-root.tar.gz.proof embedded-runtime-source.sha256 omh-mobile-root.tar.gz.sha256 omh-mobile-root.tar.gz; do
        test ! -L "$guest/$f"; test -f "$guest/$f";cp "$guest/$f" "$work/build/$f"
    done
    cd "$work";bash "$ci/private-build.sh"
    trap 'if test -s "$GITHUB_ENV"; then u=$(sed -n "s/^IOS_EMBEDDED_SIM=//p" "$GITHUB_ENV");if [[ "$u" =~ ^[a-fA-F0-9-]{36}$ ]]; then xcrun simctl shutdown "$u" >/dev/null 2>&1 || true;xcrun simctl delete "$u" || true; fi;fi' EXIT
    bash "$ci/private-create-sim.sh"
    IOS_EMBEDDED_SIM=$(sed -n 's/^IOS_EMBEDDED_SIM=//p' "$GITHUB_ENV"); [[ "$IOS_EMBEDDED_SIM" =~ ^[a-fA-F0-9-]{36}$ ]]; export IOS_EMBEDDED_SIM
    set +e;bash "$ci/private-harness-suite.sh"; baseline=$?;bash "$ci/test-terminal.sh"; terminal=$?;set -e
    echo "family=$1 harness-status=$baseline terminal-status=$terminal"
    if [[ "$baseline" != 0 || "$terminal" != 0 ]]; then exit 1; fi
    for result in OpenMindExpanded OpenMindExpandedLargeText; do
        xcrun xcresulttool export attachments --path "$RUNNER_TEMP/$result.xcresult" --output-path "$RUNNER_TEMP/$result-attachments"
        args=();if [[ "$result" = OpenMindExpandedLargeText ]]; then args=(--large-text-audit);fi
        python3 "$RUNNER_TEMP/receipt-proof/verify-proof.py" export "$RUNNER_TEMP/$result-attachments" "$RUNNER_TEMP/approved-baseline-shots" ${args[@]+"${args[@]}"}
    done
    python3 "$RUNNER_TEMP/receipt-proof/verify-proof.py" require "$RUNNER_TEMP/approved-baseline-shots" "$EMBEDDED_FAMILY"
)
# Each family is run in a fresh shell, so no conditional-invocation errexit exception can mask a failed internal check.
if [[ "${5:-}" == iPhone || "${5:-}" == iPad ]]; then run_family "$5";exit $?;fi
# Invoke each family through an explicit child even if the first suite fails, and preserve both statuses.
set +e
bash "$0" "$capsule" "$trusted" "$guest" "$output/phone" iPhone; phone=$?
bash "$0" "$capsule" "$trusted" "$guest" "$output/pad" iPad; pad=$?
set -e
echo "iPhone=$phone iPad=$pad";test "$phone" = 0 && test "$pad" = 0
