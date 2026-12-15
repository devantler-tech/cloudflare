#!/usr/bin/env bash
# Authenticate the private baseline and apply only its managed URL toggle.
set +x
set -euo pipefail
umask 077

stage=dispatch
stop() {
  printf 'WITNESS_DISCOVERY_DOMAIN=UNVERIFIED stage=%s\n' "$stage" >&2
  exit 1
}
phase=${1:-}
case $phase in
  checkpoint | publish | retire) [[ ${CONFIRMATION:-} == RUN_WITNESS_DISCOVERY ]] || stop ;;
  recover) [[ ${CONFIRMATION:-} == RECOVER_WITNESS_DISCOVERY ]] || stop ;;
  *) stop ;;
esac
[[ $# == 1 && ${GITHUB_EVENT_NAME:-} == workflow_dispatch && ${GITHUB_REPOSITORY:-} == devantler-tech/cloudflare &&
  ${GITHUB_REF:-} == refs/heads/main && ${GITHUB_REF_PROTECTED:-} == true &&
  ${GITHUB_ACTOR:-} == devantler && ${GITHUB_ACTOR_ID:-} == 26203420 &&
  ${GITHUB_RUN_ATTEMPT:-} == 1 && ${RUNNER_ENVIRONMENT:-} == github-hosted &&
  ${GITHUB_WORKFLOW_REF:-} == devantler-tech/cloudflare/.github/workflows/witness-discovery-trial.yaml@refs/heads/main &&
  ${GITHUB_SHA:-} =~ ^[a-f0-9]{40}$ && ${GITHUB_RUN_ID:-} =~ ^[1-9][0-9]{5,15}$ &&
  ${CUSTODY_RUN_ID:-} =~ ^[1-9][0-9]{5,15}$ && -n ${GH_TOKEN:-} &&
  ${OUTPUT_DIR:-} == /* && ! -e $OUTPUT_DIR && ! -L $OUTPUT_DIR ]] || stop

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=scripts/portal-journal-apply-common.shlib
source "$root/scripts/portal-journal-apply-common.shlib"
# shellcheck source=scripts/r2-protected-backend.sh
source "$root/scripts/r2-protected-backend.sh"
# shellcheck source=scripts/witness-discovery-configuration.shlib
source "$root/scripts/witness-discovery-configuration.shlib"

stage=configuration
configuration=${CLOUDFLARE_BOOTSTRAP_CONFIGURATION:-}
root_token=${CLOUDFLARE_API_TOKEN:-}
unset CLOUDFLARE_BOOTSTRAP_CONFIGURATION CLOUDFLARE_API_TOKEN
[[ -n $configuration && ${#configuration} -le 8388608 &&
  ${#root_token} -ge 20 && ${#root_token} -le 512 && $root_token =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || stop
[[ $(findmnt -n -o FSTYPE --target /dev/shm) == tmpfs ]] || stop
scratch=$(mktemp -d /dev/shm/cloudflare-witness-domain.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' INT TERM
mkdir "$scratch/home" "$scratch/work" "$scratch/local-state" "$scratch/gh"
unset GH_HOST GH_ENTERPRISE_HOST GH_ENTERPRISE_TOKEN GH_DEBUG GH_FORCE_TTY
export GH_CONFIG_DIR="$scratch/gh" GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_PAGER=cat

private="$scratch/private.json"
printf '%s' "$configuration" | backend_configuration_input >"$private" || stop
unset configuration
backend_live_configuration "$root" "$private" || stop
desired="$scratch/work/production.auto.tfvars.json"
witness_trial_configuration retire "$private" >"$desired" || stop
account=$(jq -er .account_id "$private") || stop
account_digest=$(printf '%s' "$account" | shasum -a 256) || stop
account_digest=${account_digest%% *}
retained_path=recovery/backend-source/manifest.json
retained_manifest="$root/$retained_path"

github_api() { gh api --hostname github.com "repos/devantler-tech/cloudflare/$1" 2>/dev/null; }
source_is_current() {
  local latest
  latest=$(github_api commits/main | jq -er 'select(.commit.verification.verified==true)|.sha') || return 1
  [[ $latest =~ ^[a-f0-9]{40}$ ]] || return 1
  if [[ $latest == "$GITHUB_SHA" ]]; then return 0; fi
  # Never begin publication on a superseded main. Retirement may continue
  # from the signed main ancestor that began the trial.
  [[ $phase == retire ]] || return 1
  github_api "compare/$GITHUB_SHA...$latest" | jq -e --arg sha "$GITHUB_SHA" '
    .status=="ahead" and .merge_base_commit.sha==$sha and .merge_base_commit.commit.verification.verified==true
  ' >/dev/null
}

stage=custody
[[ $(git -C "$root" rev-parse HEAD) == "$GITHUB_SHA" ]] || stop
source_is_current || stop
github_api "actions/runs/$CUSTODY_RUN_ID" >"$scratch/custody-run.json" || stop
portal_journal_workflow_run "$scratch/custody-run.json" "$GITHUB_SHA" "$CUSTODY_RUN_ID" "$GITHUB_RUN_ID" \
  .github/workflows/portal-journal-custody.yaml || stop
portal_journal_download_custody "$root" "$scratch/custody" "$GITHUB_SHA" "$CUSTODY_RUN_ID" || stop

stage=receipt
trial_run=$GITHUB_RUN_ID
trial_source=$GITHUB_SHA
receipt=${WITNESS_RUN_RECEIPT:-}
issuer=${WITNESS_ISSUER:-}
if [[ $phase == recover ]]; then
  trial_run=${WITNESS_RECOVERY_RUN:-}
  [[ $trial_run =~ ^[1-9][0-9]{5,15}$ && $trial_run != "$GITHUB_RUN_ID" ]] || stop
  github_api "actions/runs/$trial_run" >"$scratch/trial-run.json" || stop
  state_unique_json "$scratch/trial-run.json" || stop
  trial_source=$(jq -er --arg run "$trial_run" '
    select((.id|tostring)==$run and .repository.full_name=="devantler-tech/cloudflare" and
      .head_repository.full_name==.repository.full_name and .head_branch=="main" and
      .path==".github/workflows/witness-discovery-trial.yaml" and .event=="workflow_dispatch" and
      .actor.login=="devantler" and .triggering_actor.login==.actor.login and .run_attempt==1 and
      .status=="completed" and (.conclusion=="failure" or .conclusion=="cancelled" or .conclusion=="timed_out"))
    | .head_sha | select(test("\\A[a-f0-9]{40}\\z"))
  ' "$scratch/trial-run.json") || stop
  github_api "compare/$trial_source...$GITHUB_SHA" | jq -e --arg sha "$trial_source" '
    (.status=="ahead" or .status=="identical") and .merge_base_commit.sha==$sha
    and .merge_base_commit.commit.verification.verified==true
  ' >/dev/null || stop
  # A newer custody package admits the current workspace. The checkpoint
  # still belongs to the retained generation at the signed trial revision.
  if [[ $trial_source != "$GITHUB_SHA" ]]; then
    retained_manifest="$scratch/trial-retained-manifest.json"
    github_api "contents/$retained_path?ref=$trial_source" | jq -je --arg path "$retained_path" '
      select(.type=="file" and .path==$path and .encoding=="base64" and
        (.size|type=="number" and .>0 and .<=8192))
      | .content | strings | gsub("[\r\n]";"") | @base64d
    ' >"$retained_manifest" || stop
  fi
  gh run download "$trial_run" --repo devantler-tech/cloudflare --name witness-private-checkpoint \
    --dir "$scratch/checkpoint" >/dev/null 2>&1 || stop
  receipt="$scratch/checkpoint/witness-checkpoint.json"
fi
state_unique_json "$retained_manifest" || stop
retained_sha=$(jq -er '.statePlaintextSha256 | strings | select(test("\\A[a-f0-9]{64}\\z"))' "$retained_manifest") || stop

if [[ $phase != checkpoint ]]; then
  [[ -f $receipt && ! -L $receipt && $(wc -c <"$receipt") -le 8192 ]] || stop
  state_unique_json "$receipt" || stop
  jq -e --arg state "$retained_sha" --arg run "$trial_run" --arg source "$trial_source" --arg account "$account_digest" '
    keys==["accountSha256","fingerprint","issuer","kind","retainedStateSha256","schemaVersion","serial","sourceCommit","sourceRun"]
    and .kind=="cloudflare-witness-checkpoint" and .schemaVersion==1
    and .sourceRun==$run and .sourceCommit==$source and .retainedStateSha256==$state and .accountSha256==$account
    and (.fingerprint|type=="string" and test("\\A[a-f0-9]{64}\\z"))
    and (.serial|type=="number" and .>=0 and .<9007199254740992 and .==floor)
  ' "$receipt" >/dev/null || stop
  if [[ $phase == recover ]]; then issuer=$(jq -er .issuer "$receipt") || stop; fi
  [[ $(jq -er .issuer "$receipt") == "$issuer" ]] || stop
fi
[[ $issuer =~ ^https://pub-[0-9a-f]{32}\.r2\.dev$ ]] || stop
mkdir -m 700 -- "$OUTPUT_DIR" || stop
if [[ $phase == recover ]]; then
  # The object-owner recovery can still run if the separate backend or
  # provider request fails after the prior trial receipt is authenticated.
  jq -nce --arg issuer "$issuer" --arg run "$trial_run" --arg account "$account_digest" '
    {issuer:$issuer,stamp:($run+".1"),accountSha256:$account}
  ' >"$OUTPUT_DIR/recovery-context.json" || stop
fi

permission='object-read-write'
if [[ $phase == checkpoint ]]; then permission='object-read-only'; fi
protected_backend_bind "$root" "$scratch" "$account" "$root_token"
stage=session
protected_backend_session "$permission" || stop
stage=initialize
protected_backend_initialize || stop

read_state() {
  portal_journal_get_state_object "$account" "$scratch/session.json" "$1" &&
    require_backend_matches_object "$1"
}
managed_path=r2/buckets/world-at-ruin-witness-discovery/domains/managed
domain_visibility() {
  local file="$scratch/domain.json" state origin
  [[ $(request GET "$managed_path" "$file") == 200 ]] || return 1
  for state in private public; do
    if origin=$(witness_trial_managed_issuer "$state" "$file"); then
      [[ $origin == "$issuer" ]] || return 1
      printf '%s\n' "$state"
      return
    fi
  done
  return 1
}
matches_checkpoint() {
  jq -ne --slurpfile checkpoint "$receipt" --argjson state "$1" '
    $state.fingerprint==$checkpoint[0].fingerprint and $state.serial>=$checkpoint[0].serial
  ' >/dev/null
}
require_current_write_context() {
  stage='source-current'
  new_session || stop
  source_is_current || stop
  unset GH_TOKEN GITHUB_TOKEN
  stage='state-current'
  read_state "$scratch/current.json" || stop
  cmp -s "$before" "$scratch/current.json" || stop
  [[ $(domain_visibility) == "$live" ]] || stop
}

stage=baseline
before="$scratch/before.json"
read_state "$before" || stop
metadata=$(witness_trial_state_metadata "$root" "$account" "$issuer" "$before") || stop
stored=$(jq -er .visibility <<<"$metadata") || stop
live=$(domain_visibility) || stop
if [[ $phase == checkpoint || $phase == publish ]]; then
  portal_journal_state "$root" "$before" || stop
  [[ $live == private && $stored == private ]] || stop
fi
if [[ $phase == checkpoint ]]; then
  capture "$before" "$private" before || stop
  jq -nce --argjson state "$metadata" --arg issuer "$issuer" --arg retained "$retained_sha" --arg account "$account_digest" \
    --arg source "$GITHUB_SHA" --arg run "$GITHUB_RUN_ID" '
      {kind:"cloudflare-witness-checkpoint",schemaVersion:1,sourceCommit:$source,sourceRun:$run,
       issuer:$issuer,retainedStateSha256:$retained,serial:$state.serial,fingerprint:$state.fingerprint,accountSha256:$account}
    ' >"$OUTPUT_DIR/witness-checkpoint.json" || stop
  printf '%s\n' 'WITNESS_DISCOVERY_DOMAIN=CHECKPOINTED'
  exit 0
fi
matches_checkpoint "$metadata" || stop

if [[ $phase == publish ]]; then
  operation=publish
  target=public
else
  operation=retire
  target=private
fi
witness_trial_configuration "$operation" "$private" >"$desired" || stop

apply_rc=0
if [[ $operation == retire && $stored == private && $live == public ]]; then
  # The pinned provider's read leaves managed URL visibility unchanged in
  # native state. A publication lost before its state write gives no diff.
  # All protected writers share the workflow concurrency group.
  stage='private-plan'
  portal_journal_state "$root" "$before" || stop
  tf provider plan -input=false -lock-timeout=0s -detailed-exitcode -no-color >/dev/null 2>&1 || stop
  require_current_write_context

  stage='retire-unsaved-publication'
  [[ $(request PUT "$managed_path" "$scratch/private-domain.json" \
    --header 'Content-Type: application/json' --data-binary '{"enabled":false}') == 200 ]] || stop
  [[ $(witness_trial_managed_issuer private "$scratch/private-domain.json") == "$issuer" ]] || stop
  read_state "$scratch/current.json" || stop
  cmp -s "$before" "$scratch/current.json" || stop
elif [[ $stored != "$target" ]]; then
  stage=plan
  tf provider plan -input=false -lock-timeout=0s -no-color -out=witness.tfplan >/dev/null 2>&1 || stop
  tf state show -json witness.tfplan >"$scratch/plan.json" 2>/dev/null || stop
  [[ $(wc -c <"$scratch/plan.json") -le 16777216 ]] || stop
  state_unique_json "$scratch/plan.json" || stop
  jq -se --arg account "$account" --arg operation "$operation" \
    -f "$root/scripts/check-witness-discovery-plan.jq" "$scratch/plan.json" >/dev/null 2>&1 || stop

  require_current_write_context
  stage=apply
  native provider timeout --foreground -s INT 240 tofu -chdir="$scratch/work" apply \
    -input=false -lock-timeout=0s -no-color witness.tfplan >/dev/null 2>&1 || apply_rc=$?
  if [[ -f $scratch/work/errored.tfstate ]]; then
    capture "$scratch/work/errored.tfstate" "$desired" unsaved || stop
  fi
fi

stage='result-state'
after="$scratch/after.json"
read_state "$after" || stop
stage='result-capture'
capture "$after" "$desired" after || stop
stage=apply
[[ $apply_rc == 0 && ! -e $scratch/work/errored.tfstate ]] || stop
stage='domain-readback'
[[ $(domain_visibility) == "$target" ]] || stop
stage='state-transition'
result=$(witness_trial_state_metadata "$root" "$account" "$issuer" "$after") || stop
matches_checkpoint "$result" || stop
jq -ne --argjson before "$metadata" --argjson after "$result" --arg target "$target" '
  $after.visibility==$target and $after.serial>=$before.serial
  and (if $before.visibility!=$target then $after.serial>$before.serial else true end)
' >/dev/null || stop
stage=convergence
tf provider plan -input=false -lock-timeout=0s -detailed-exitcode -no-color >/dev/null 2>&1 || stop
printf 'WITNESS_DISCOVERY_DOMAIN=%s\n' "$target"
