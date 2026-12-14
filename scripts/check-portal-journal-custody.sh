#!/usr/bin/env bash
# Checkpoint the encrypted active recovery package without provider access.
set +x
set -euo pipefail
umask 077
stage=dispatch
finish() {
  if (($? != 0)); then
    printf 'CLOUDFLARE_PORTAL_JOURNAL_CUSTODY=UNVERIFIED stage=%s\n' "$stage" >&2
    exit 2
  fi
}
trap finish EXIT
[[ ${BASH_VERSINFO[0]} -ge 5 && $# == 1 && -d $1 && ! -L $1 &&
  ${GITHUB_EVENT_NAME:-} == workflow_dispatch && ${GITHUB_REPOSITORY:-} == devantler-tech/cloudflare &&
  ${GITHUB_REF:-} == refs/heads/main && ${GITHUB_ACTOR:-} == devantler && ${GITHUB_RUN_ATTEMPT:-} == 1 &&
  ${RUNNER_ENVIRONMENT:-} == github-hosted && ${CONFIRMATION:-} == CHECK_PORTAL_JOURNAL_CUSTODY &&
  ${GITHUB_WORKFLOW_REF:-} == devantler-tech/cloudflare/.github/workflows/portal-journal-custody.yaml@refs/heads/main &&
  ${GITHUB_SHA:-} =~ ^[a-f0-9]{40}$ && ${GITHUB_RUN_ID:-} =~ ^[1-9][0-9]{5,15}$ ]] || exit 2
root=$1
# shellcheck source=scripts/portal-journal-apply-common.shlib
source "$root/scripts/portal-journal-apply-common.shlib"

stage=source
[[ -n ${GH_TOKEN:-} && -n ${OUTPUT_DIR:-} && $OUTPUT_DIR == /* &&
  ! -e $OUTPUT_DIR && ! -L $OUTPUT_DIR ]] || exit 2
unset GH_HOST GH_ENTERPRISE_HOST GH_ENTERPRISE_TOKEN GH_DEBUG GH_FORCE_TTY
export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_PAGER=cat
main=$(gh api repos/devantler-tech/cloudflare/commits/main --jq 'select(.commit.verification.verified==true)|.sha' 2>/dev/null) || exit 2
[[ $main == "$GITHUB_SHA" ]] || exit 2
unset GH_TOKEN GITHUB_TOKEN

stage=checkpoint
retained="$root/recovery/backend-source"
bash "$root/scripts/check-state-recovery-package.sh" "$root" "$retained" >/dev/null 2>&1 || exit 2
mkdir -m 700 -- "$OUTPUT_DIR"
cp -R -- "$retained" "$OUTPUT_DIR/recovery"
digest=$(state_hash "$retained/manifest.json") || exit 2
jq -n --arg source "$GITHUB_SHA" --argjson run "$GITHUB_RUN_ID" --arg digest "$digest" '
  {schemaVersion:1,kind:"cloudflare-portal-journal-custody",sourceCommit:$source,sourceRun:$run,retainedManifestSha256:$digest}
' >"$OUTPUT_DIR/receipt.json" || exit 2
portal_journal_custody_receipt "$root" "$OUTPUT_DIR" "$GITHUB_SHA" "$GITHUB_RUN_ID" || exit 2
printf '%s\n' 'CLOUDFLARE_PORTAL_JOURNAL_CUSTODY=VERIFIED provider_writes=0'
