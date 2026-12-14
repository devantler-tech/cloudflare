#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
# shellcheck source=scripts/portal-journal-apply-common.shlib
source "$root/scripts/portal-journal-apply-common.shlib"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

source_sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
source_run=123456789
apply_run=123456790
retained_sha=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
mkdir "$scratch/proposal"
jq -n --arg sha "$source_sha" --argjson run "$source_run" '
  def repo: {full_name:"devantler-tech/cloudflare"};
  {id:$run, head_branch:"main", head_sha:$sha, repository:repo, head_repository:repo,
   event:"workflow_dispatch",path:".github/workflows/portal-journal-plan.yaml",
   actor:{login:"devantler"},triggering_actor:{login:"devantler"},
   run_attempt:1,status:"completed",conclusion:"success"}
' >"$scratch/run.json"

portal_journal_plan_run "$scratch/run.json" "$source_sha" "$source_run" "$apply_run"
for mutation in '.head_sha=("e"*40)' '.run_attempt=2' '.actor.login="other"' \
  '.triggering_actor.login="other"' '.head_branch="proposal"' '.event="pull_request"' \
  '.path=".github/workflows/dns-apply.yaml"' '.status="in_progress"' '.conclusion="failure"' \
  '.head_repository.full_name="owner/fork"' '.id=989899999'; do
  jq "$mutation" "$scratch/run.json" >"$scratch/invalid.json"
  if portal_journal_plan_run "$scratch/invalid.json" "$source_sha" "$source_run" "$apply_run"; then
    printf 'FAIL: admitted a run with %s\n' "$mutation" >&2
    exit 1
  fi
done
if portal_journal_plan_run "$scratch/run.json" "$source_sha" "$source_run" "$source_run"; then
  printf '%s\n' 'FAIL: admitted the apply run as its own planner' >&2
  exit 1
fi

age-keygen -o "$scratch/identity" 2>/dev/null
recipient=$(age-keygen -y "$scratch/identity")
jq -n '{fixture:("configuration"*20)}' >"$scratch/configuration.json"
jq -n '{fixture:("plan"*32)}' >"$scratch/plan.json"
age -r "$recipient" -o "$scratch/proposal/configuration.json.age" "$scratch/configuration.json"
age -r "$recipient" -o "$scratch/proposal/plan.json.age" "$scratch/plan.json"
manifest="$scratch/proposal/manifest.json"
jq -n --arg sha "$source_sha" --argjson run "$source_run" --arg retained "$retained_sha" \
  --arg configuration "$(state_hash "$scratch/configuration.json")" --arg plan "$(state_hash "$scratch/plan.json")" \
  --arg cfg_cipher "$(state_hash "$scratch/proposal/configuration.json.age")" \
  --arg plan_cipher "$(state_hash "$scratch/proposal/plan.json.age")" '
  {schemaVersion:1,kind:"cloudflare-portal-journal-plan",sourceCommit:$sha,sourceRun:$run,
    retainedStateSha256:$retained,configurationPlaintextSha256:$configuration,configurationCiphertextSha256:$cfg_cipher,
    planPlaintextSha256:$plan,planCiphertextSha256:$plan_cipher,resourceCreates:2,resourceUpdates:0,resourceDeletes:0}
' >"$manifest"
receipt=$(state_hash "$manifest")
portal_journal_plan_receipt "$scratch/proposal" "$source_sha" "$source_run" "$receipt" "$retained_sha" "$scratch/configuration.json" 2

require_refusal() {
  if portal_journal_plan_receipt "$@"; then
    printf '%s\n' 'FAIL: admitted an invalid journal proposal receipt' >&2
    exit 1
  fi
}
require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$retained_sha" "$retained_sha" "$scratch/configuration.json" 2
require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$receipt" "$receipt" "$scratch/configuration.json" 2
require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$receipt" "$retained_sha" "$scratch/plan.json" 2
cp "$manifest" "$scratch/original.json"
for mutation in '.sourceRun+=1' '.resourceCreates=1' '.resourceDeletes=1' '.resourceUpdates=1' \
  '.configurationCiphertextSha256=("0"*64)' '.planCiphertextSha256=("0"*64)' '.planPlaintextSha256=""' '.unexpected=true'; do
  jq "$mutation" "$scratch/original.json" >"$manifest"
  require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$(state_hash "$manifest")" "$retained_sha" "$scratch/configuration.json" 2
done
cp "$scratch/original.json" "$manifest"
# The apply passes its profile's expected create count; a missing or different
# count refuses the receipt, and the platform recovery profile expects one.
require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$receipt" "$retained_sha" "$scratch/configuration.json" 1
require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$receipt" "$retained_sha" "$scratch/configuration.json"
require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$receipt" "$retained_sha" "$scratch/configuration.json" 3
jq '.resourceCreates=1' "$scratch/original.json" >"$manifest"
portal_journal_plan_receipt "$scratch/proposal" "$source_sha" "$source_run" "$(state_hash "$manifest")" "$retained_sha" "$scratch/configuration.json" 1
require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$(state_hash "$manifest")" "$retained_sha" "$scratch/configuration.json" 2
cp "$scratch/original.json" "$manifest"
printf '\n' >>"$scratch/proposal/plan.json.age"
require_refusal "$scratch/proposal" "$source_sha" "$source_run" "$receipt" "$retained_sha" "$scratch/configuration.json" 2
printf '%s\n' 'PASS: journal apply admits the exact retained proposal from a successful first-attempt plan.'

cat >"$scratch/bucket.json" <<'JSON'
{"success":true,"errors":[],"result":{"name":"fixture-portal-journal","jurisdiction":"eu","storage_class":"Standard"}}
JSON
cat >"$scratch/lock.json" <<'JSON'
{"success":true,"errors":[],"result":{"rules":[{"id":"account-removal-retention","enabled":true,"prefix":"","condition":{"type":"Age","maxAgeSeconds":2592000}}]}}
JSON
cat >"$scratch/lifecycle.json" <<'JSON'
{"success":true,"errors":[],"result":{"rules":[{"id":"default-multipart","conditions":{"prefix":""},"enabled":true,"abortMultipartUploadsTransition":{"condition":{"type":"Age","maxAge":604800}}}]}}
JSON

check_protection() {
  portal_journal_live_protection portal-journal fixture-portal-journal "$1/bucket.json" "$1/lock.json" "$1/lifecycle.json"
}
check_protection "$scratch"
mkdir "$scratch/changed"
for mutation in '.result.jurisdiction="default"' '.result.name="different-bucket"' \
  '.result.storage_class="InfrequentAccess"'; do
  cp "$scratch/lock.json" "$scratch/lifecycle.json" "$scratch/changed/"
  jq "$mutation" "$scratch/bucket.json" >"$scratch/changed/bucket.json"
  if check_protection "$scratch/changed"; then
    printf 'FAIL: admitted a bucket with %s\n' "$mutation" >&2
    exit 1
  fi
done
cp "$scratch/bucket.json" "$scratch/changed/"
for mutation in '.result.rules[0].enabled=false' '.result.rules[0].condition.maxAgeSeconds=2591999' \
  '.result.rules[0].prefix="only-some-objects/"' '.result.rules += .result.rules'; do
  jq "$mutation" "$scratch/lock.json" >"$scratch/changed/lock.json"
  if check_protection "$scratch/changed"; then
    printf 'FAIL: admitted a lock with %s\n' "$mutation" >&2
    exit 1
  fi
done
cp "$scratch/lock.json" "$scratch/changed/"
for mutation in '.result.rules[0].deleteObjectsTransition={condition:{type:"Age",maxAge:86400}}' \
  '.result.rules=null' '.success=false'; do
  jq "$mutation" "$scratch/lifecycle.json" >"$scratch/changed/lifecycle.json"
  if check_protection "$scratch/changed"; then
    printf 'FAIL: admitted lifecycle settings with %s\n' "$mutation" >&2
    exit 1
  fi
done
printf '%s\n' 'PASS: provider readback requires the exact EU journal, 30-day lock and no enabled object expiration.'

# The platform recovery bucket: default jurisdiction, Standard, no lock, and
# no lifecycle rule that expires objects.
mkdir "$scratch/recovery"
jq '.result.name="platform-recovery" | .result.jurisdiction="default"' "$scratch/bucket.json" >"$scratch/recovery/bucket.json"
jq '.result.rules=[]' "$scratch/lock.json" >"$scratch/recovery/lock.json"
cp "$scratch/lifecycle.json" "$scratch/recovery/"
check_recovery() {
  portal_journal_live_protection platform-recovery platform-recovery "$1/bucket.json" "$1/lock.json" "$1/lifecycle.json"
}
check_recovery "$scratch/recovery"
jq 'del(.result.jurisdiction)' "$scratch/recovery/bucket.json" >"$scratch/recovery/implicit.json"
mkdir "$scratch/recovery-implicit"
cp "$scratch/recovery/lock.json" "$scratch/recovery/lifecycle.json" "$scratch/recovery-implicit/"
mv "$scratch/recovery/implicit.json" "$scratch/recovery-implicit/bucket.json"
check_recovery "$scratch/recovery-implicit"
jq '.result.rules=null' "$scratch/lock.json" >"$scratch/recovery/lock.json"
check_recovery "$scratch/recovery"
if portal_journal_live_protection portal-journal platform-recovery "$scratch/recovery/bucket.json" \
  "$scratch/recovery/lock.json" "$scratch/recovery/lifecycle.json"; then
  printf '%s\n' 'FAIL: the journal profile admitted an unlocked default-jurisdiction bucket' >&2
  exit 1
fi
if portal_journal_live_protection archive platform-recovery "$scratch/recovery/bucket.json" \
  "$scratch/recovery/lock.json" "$scratch/recovery/lifecycle.json"; then
  printf '%s\n' 'FAIL: admitted readback for an unknown profile' >&2
  exit 1
fi
mkdir "$scratch/recovery-changed"
for mutation in '.result.jurisdiction="eu"' '.result.name="other-recovery"' '.result.storage_class="InfrequentAccess"'; do
  cp "$scratch/recovery/lock.json" "$scratch/recovery/lifecycle.json" "$scratch/recovery-changed/"
  jq "$mutation" "$scratch/recovery/bucket.json" >"$scratch/recovery-changed/bucket.json"
  if check_recovery "$scratch/recovery-changed"; then
    printf 'FAIL: admitted a recovery bucket with %s\n' "$mutation" >&2
    exit 1
  fi
done
cp "$scratch/recovery/bucket.json" "$scratch/recovery-changed/"
cp "$scratch/lock.json" "$scratch/recovery-changed/lock.json"
if check_recovery "$scratch/recovery-changed"; then
  printf '%s\n' 'FAIL: admitted a recovery bucket with a retention lock' >&2
  exit 1
fi
cp "$scratch/recovery/lock.json" "$scratch/recovery-changed/"
jq '.result.rules[0].deleteObjectsTransition={condition:{type:"Age",maxAge:86400}}' "$scratch/lifecycle.json" \
  >"$scratch/recovery-changed/lifecycle.json"
if check_recovery "$scratch/recovery-changed"; then
  printf '%s\n' 'FAIL: admitted a recovery bucket whose lifecycle expires objects' >&2
  exit 1
fi
printf '%s\n' 'PASS: provider readback requires the unlocked default-jurisdiction recovery bucket without object expiration.'

dispatch=(
  env -i PATH="$PATH" GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main
  GITHUB_REPOSITORY=devantler-tech/cloudflare GITHUB_ACTOR=devantler GITHUB_RUN_ATTEMPT=1
  RUNNER_ENVIRONMENT=github-hosted GITHUB_SHA="$source_sha" GITHUB_RUN_ID="$apply_run"
  CONFIRMATION=APPLY_PORTAL_JOURNAL JOURNAL_PHASE=apply
  GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/portal-journal-apply.yaml@refs/heads/main
)
reject_dispatch() {
  if "${dispatch[@]}" "$@" bash "$root/scripts/apply-portal-journal.sh" "$root" >"$scratch/rejected.out" 2>&1; then
    printf '%s\n' 'FAIL: an unauthorized dispatch reached the journal apply' >&2
    exit 1
  fi
  grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=UNVERIFIED stage=dispatch' "$scratch/rejected.out"
}
reject_dispatch CONFIRMATION=PLAN_PORTAL_JOURNAL
reject_dispatch GITHUB_ACTOR=other
reject_dispatch GITHUB_RUN_ATTEMPT=2
reject_dispatch GITHUB_REF=refs/heads/proposal
reject_dispatch GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/dns-apply.yaml@refs/heads/main
printf '%s\n' 'PASS: unconfirmed apply dispatches stop before access to provider credentials.'
