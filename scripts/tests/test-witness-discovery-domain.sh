#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
account=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
source=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
recovery_source=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
issuer=https://pub-0123456789abcdef0123456789abcdef.r2.dev
trial_run=123456790

mkdir -p "$fixture/root/.github" "$fixture/root/recovery" "$fixture/bin" "$fixture/custody"
cp -R "$root/scripts" "$fixture/root/scripts"
age-keygen -o "$fixture/identity" 2>/dev/null
age-keygen -y "$fixture/identity" >"$fixture/root/.github/dns-recovery-recipient.txt"
jq -n --arg account "$account" '
  {account_id:$account,zone_name:"example.invalid",account_tokens:{},dns_records:{},r2_lifecycle_rules:{},
    r2_buckets:{"cloudflare-bootstrap-state":{jurisdiction:"default"},
      "world-at-ruin-witness-discovery":{jurisdiction:"default",storage_class:"Standard"}}}
' >"$fixture/configuration.json"
jq -n -L "$root/scripts/tests/fixtures" --arg account "$account" --arg domain "${issuer#https://}" '
  include "witness-managed-domain";
  {version:4,terraform_version:"1.12.6",serial:12,lineage:"11111111-2222-3333-4444-555555555555",outputs:{},
    resources:[
      {mode:"managed",type:"cloudflare_zone",name:"primary",instances:[{attributes:{name:"example.invalid",account:{id:$account}}}]},
      witness_managed_domain($account; $domain)]}
' >"$fixture/baseline.json"
cp "$fixture/baseline.json" "$fixture/live.json"
printf 'false\n' >"$fixture/visible"
retain_generation() {
  local state=$1 revision=$2 digest
  rm -rf -- "$fixture/root/recovery/backend-source" "$fixture/custody/recovery"
  bash "$root/scripts/prepare-state-recovery-package.sh" "$fixture/root" "$state" \
    "$fixture/configuration.json" "$fixture/root/recovery/backend-source" "$revision" 123456700 2026-01-01T00:00:00Z >/dev/null
  cp -R "$fixture/root/recovery/backend-source" "$fixture/custody/recovery"
  digest=$(shasum -a 256 "$fixture/custody/recovery/manifest.json")
  jq -n --arg source "$revision" --arg digest "${digest%% *}" '
    {kind:"cloudflare-portal-journal-custody",schemaVersion:1,sourceCommit:$source,sourceRun:"123456788",retainedManifestSha256:$digest}
  ' >"$fixture/custody/receipt.json"
}
retain_generation "$fixture/baseline.json" "$source"
cp "$fixture/custody/recovery/manifest.json" "$fixture/trial-manifest.json"

# Keep real package validation, source and checkpoint admission, plan checks
# and capture. The fixture supplies only the network and native runtime seam.
cat >>"$fixture/root/scripts/r2-protected-backend.sh" <<'SH'
portal_journal_get_state_object() {
  [[ $1 == "$account" && $2 == "$scratch/session.json" ]] || return 1
  cp "$FIXTURE_DIR/live.json" "$3"
}
require_backend_matches_object() {
  cmp -s "$FIXTURE_DIR/live.json" "$1"
}
request() {
  [[ $2 == r2/buckets/world-at-ruin-witness-discovery/domains/managed ]] || return 1
  case $1 in
    PUT)
      [[ $# == 7 && $4 == --header && $5 == 'Content-Type: application/json' &&
        $6 == --data-binary && $7 == '{"enabled":false}' ]] || return 1
      printf 'false\n' > "$FIXTURE_DIR/visible"
      printf 'false\n' >> "$FIXTURE_DIR/compensations" ;;
    GET) [[ $# == 3 ]] || return 1 ;;
    *) return 1 ;;
  esac
  jq -n --arg domain "${FIXTURE_ISSUER#https://}" --argjson enabled "$(cat "$FIXTURE_DIR/visible")" '
    {success:true,result:{domain:$domain,enabled:$enabled}}
  ' > "$3"
  printf 200
}
protected_backend_session() {
  printf '%s\n' "$1" >> "$FIXTURE_DIR/sessions"
}
new_session() { :; }
protected_backend_initialize() { :; }
tf() {
  local target
  case "$1 $2" in
    'provider plan')
      [[ $FIXTURE_MODE != orphaned-lock ]] || return 1
      if [[ " $* " == *' -out=witness.tfplan '* ]]; then
        # Cloudflare 5.29.0's managed-domain Read does not refresh enabled.
        jq -n --arg account "$account" --arg bucket world-at-ruin-witness-discovery \
          --slurpfile state "$FIXTURE_DIR/live.json" --slurpfile desired "$desired" '
          def resource($type; $name; $change):
            {address:($type+"."+$name+"["+($bucket|@json)+"]"),mode:"managed",
             provider_name:"registry.opentofu.org/cloudflare/cloudflare",type:$type,change:$change};
          ($desired[0].r2_buckets[$bucket].witness_discovery_public // false) as $target
          | ($state[0].resources[1].instances[0].attributes.enabled) as $stored
          | {name:$bucket,account_id:$account,jurisdiction:"default",storage_class:"Standard"} as $storage
          | {bucket_name:$bucket,account_id:$account,jurisdiction:"default"} as $domain
          | {format_version:"1.2",errored:false,
             variables:{account_id:{value:$account},r2_buckets:{value:$desired[0].r2_buckets},r2_lifecycle_rules:{value:{}}},
             resource_changes:[
               resource("cloudflare_r2_bucket";"buckets";{actions:["no-op"],before:$storage,after:$storage}),
               resource("cloudflare_r2_managed_domain";"witness_discovery";
                 {actions:(if $stored==$target then ["no-op"] else ["update"] end),
                  before:($domain+{enabled:$stored}),after:($domain+{enabled:$target})})]}
        ' > "$scratch/fixture-plan.json"
        if [[ $FIXTURE_MODE == foreign-plan ]]; then
          jq '.resource_changes += [{address:"cloudflare_zone.primary",change:{actions:["delete"]}}]' \
            "$scratch/fixture-plan.json" > "$scratch/foreign-plan.json"
          mv "$scratch/foreign-plan.json" "$scratch/fixture-plan.json"
        fi
      else
        target=$(jq -er '(.r2_buckets["world-at-ruin-witness-discovery"].witness_discovery_public // false) | tostring' "$desired")
        [[ $(jq -er '.resources[1].instances[0].attributes.enabled|tostring' "$FIXTURE_DIR/live.json") == "$target" ]]
      fi ;;
    'state show') cat "$scratch/fixture-plan.json" ;;
    *) return 1 ;;
  esac
}
native() {
  local target
  [[ $1 == provider && " $* " == *' apply '* ]] || return 1
  target=$(jq -er '.resource_changes[1].change.after.enabled|tostring' "$scratch/fixture-plan.json") || return 1
  printf '%s\n' "$target" >> "$FIXTURE_DIR/applies"
  printf '%s\n' "$target" > "$FIXTURE_DIR/visible"
  if [[ ($FIXTURE_MODE == lost-public-state && $target == true) ||
    ($FIXTURE_MODE == lost-private-state && $target == false) ]]; then return 2; fi
  jq --argjson enable "$target" '.serial+=1|.resources[1].instances[0].attributes.enabled=$enable' \
    "$FIXTURE_DIR/live.json" > "$FIXTURE_DIR/next.json"
  mv "$FIXTURE_DIR/next.json" "$FIXTURE_DIR/live.json"
}
SH

cat >"$fixture/bin/tool" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
case ${0##*/} in
  git) printf '%s\n' "$GITHUB_SHA" ;;
  findmnt) printf '%s\n' tmpfs ;;
  mktemp)
    if [[ $* == '-d /dev/shm/cloudflare-witness-domain.XXXXXXXX' ]]; then
      exec "$FIXTURE_REAL_MKTEMP" -d "$FIXTURE_DIR/runtime.XXXXXXXX"
    fi
    exec "$FIXTURE_REAL_MKTEMP" "$@" ;;
  gh)
    case $* in
      'api --hostname github.com repos/devantler-tech/cloudflare/commits/main')
        jq -n --arg sha "$GITHUB_SHA" '{sha:$sha,commit:{verification:{verified:true}}}' ;;
      'api --hostname github.com repos/devantler-tech/cloudflare/actions/runs/123456788'|'api --hostname github.com repos/devantler-tech/cloudflare/actions/runs/123456790')
        id=${*: -1}
        id=${id##*/}
        sha=$GITHUB_SHA
        path=.github/workflows/portal-journal-custody.yaml
        conclusion=success
        if [[ $id == 123456790 ]]; then
          sha=$FIXTURE_TRIAL_SOURCE
          path=.github/workflows/witness-discovery-trial.yaml
          conclusion=cancelled
        fi
        jq -n --arg id "$id" --arg sha "$sha" --arg path "$path" --arg conclusion "$conclusion" '
          {id:$id,head_branch:"main",head_sha:$sha,event:"workflow_dispatch",path:$path,
           repository:{full_name:"devantler-tech/cloudflare"},head_repository:{full_name:"devantler-tech/cloudflare"},
           actor:{login:"devantler"},triggering_actor:{login:"devantler"},run_attempt:1,status:"completed",conclusion:$conclusion}' ;;
      'api --hostname github.com repos/devantler-tech/cloudflare/compare/'*)
        [[ ${*: -1} == "repos/devantler-tech/cloudflare/compare/$FIXTURE_TRIAL_SOURCE...$GITHUB_SHA" ]] || exit 93
        status=identical
        if [[ $FIXTURE_TRIAL_SOURCE != "$GITHUB_SHA" ]]; then status=ahead; fi
        jq -n --arg sha "$FIXTURE_TRIAL_SOURCE" --arg status "$status" '
          {status:$status,merge_base_commit:{sha:$sha,commit:{verification:{verified:true}}}}' ;;
      "api --hostname github.com repos/devantler-tech/cloudflare/contents/recovery/backend-source/manifest.json?ref=$FIXTURE_TRIAL_SOURCE")
        [[ $FIXTURE_MODE != missing-source-manifest ]] || exit 94
        jq -n --rawfile contents "$FIXTURE_DIR/trial-manifest.json" '
          {type:"file",path:"recovery/backend-source/manifest.json",encoding:"base64",
           size:($contents|length),content:($contents|@base64)}' ;;
      'run download 123456788 --repo devantler-tech/cloudflare --name encrypted-portal-journal-custody --dir '*)
        cp -R "$FIXTURE_DIR/custody" "${*: -1}" ;;
      'run download 123456790 --repo devantler-tech/cloudflare --name witness-private-checkpoint --dir '*)
        mkdir "${*: -1}"
        cp "$FIXTURE_DIR/checkpoint/witness-checkpoint.json" "${*: -1}/witness-checkpoint.json" ;;
      *) exit 91 ;;
    esac ;;
  *) exit 92 ;;
esac
SH
chmod +x "$fixture/bin/tool"
for command in gh git findmnt mktemp; do ln -s tool "$fixture/bin/$command"; done

real_mktemp=$(command -v mktemp)
execute() {
  local phase=$1 destination=$2 mode=${3:-normal} revision=${4:-$source}
  local confirmation=RUN_WITNESS_DISCOVERY run=$trial_run
  if [[ $phase == recover ]]; then
    confirmation=RECOVER_WITNESS_DISCOVERY
    run=123456791
  fi
  FIXTURE_MODE=$mode FIXTURE_DIR=$fixture FIXTURE_ISSUER=$issuer FIXTURE_REAL_MKTEMP=$real_mktemp FIXTURE_TRIAL_SOURCE=$source \
    GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REPOSITORY=devantler-tech/cloudflare GITHUB_REF=refs/heads/main \
    GITHUB_REF_PROTECTED=${FIXTURE_REF_PROTECTED:-true} GITHUB_ACTOR=devantler GITHUB_ACTOR_ID=${FIXTURE_ACTOR_ID:-26203420} \
    GITHUB_RUN_ATTEMPT=1 RUNNER_ENVIRONMENT=github-hosted CONFIRMATION=$confirmation \
    GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/witness-discovery-trial.yaml@refs/heads/main \
    GITHUB_SHA=$revision GITHUB_RUN_ID=$run CUSTODY_RUN_ID=123456788 GH_TOKEN=fixture-github-read \
    CLOUDFLARE_API_TOKEN=fixture-cloudflare-token CLOUDFLARE_BOOTSTRAP_CONFIGURATION="$(cat "$fixture/configuration.json")" \
    OUTPUT_DIR="$fixture/$destination" WITNESS_ISSUER=$issuer WITNESS_RECOVERY_RUN=$trial_run \
    WITNESS_RUN_RECEIPT="$fixture/checkpoint/witness-checkpoint.json" PATH="$fixture/bin:$PATH" \
    bash "$fixture/root/scripts/apply-witness-discovery-domain.sh" "$phase" >"$fixture/receipt.out" 2>"$fixture/error"
}
require_success() { execute "$@" || {
  cat "$fixture/error" >&2
  exit 1
}; }

if FIXTURE_REF_PROTECTED=false execute checkpoint unprotected; then exit 1; fi
grep -Fxq 'WITNESS_DISCOVERY_DOMAIN=UNVERIFIED stage=dispatch' "$fixture/error"
if FIXTURE_ACTOR_ID=111111 execute checkpoint wrong-actor; then exit 1; fi
grep -Fxq 'WITNESS_DISCOVERY_DOMAIN=UNVERIFIED stage=dispatch' "$fixture/error"
[[ ! -e $fixture/sessions && ! -e $fixture/unprotected && ! -e $fixture/wrong-actor ]]

require_success checkpoint checkpoint
grep -Fxq object-read-only "$fixture/sessions"
[[ ! -e $fixture/applies && -f $fixture/checkpoint/before/state.json.age ]]
if execute publish rejected foreign-plan; then exit 1; fi
[[ ! -e $fixture/applies && $(cat "$fixture/visible") == false ]]
grep -Fxq 'WITNESS_DISCOVERY_DOMAIN=UNVERIFIED stage=plan' "$fixture/error"

require_success publish exposed
[[ $(cat "$fixture/visible") == true && -f $fixture/exposed/after/state.json.age ]]
require_success retire retired
[[ $(cat "$fixture/visible") == false && $(cat "$fixture/applies") == $'true\nfalse' ]]
require_success retire confirmed-private
[[ $(cat "$fixture/applies") == $'true\nfalse' ]]

cp "$fixture/baseline.json" "$fixture/live.json"
if execute publish interrupted lost-public-state; then exit 1; fi
[[ $(cat "$fixture/visible") == true ]] && cmp -s "$fixture/live.json" "$fixture/baseline.json"
if execute recover locked orphaned-lock; then exit 1; fi
[[ $(cat "$fixture/visible") == true && ! -e $fixture/compensations ]]
require_success recover recovered
[[ $(cat "$fixture/visible") == false && $(cat "$fixture/applies") == $'true\nfalse\ntrue' &&
$(cat "$fixture/compensations") == false ]]
cmp -s "$fixture/live.json" "$fixture/baseline.json"
jq -e --arg issuer "$issuer" '.issuer==$issuer and .stamp=="123456790.1"' "$fixture/recovered/recovery-context.json" >/dev/null
[[ -f $fixture/recovered/after/state.json.age ]]

require_success publish exposed-again
if execute retire interrupted-retirement lost-private-state; then exit 1; fi
[[ $(cat "$fixture/visible") == false ]]
jq -e '.resources[1].instances[0].attributes.enabled==true' "$fixture/live.json" >/dev/null

# An intervening retention replaces the checkout's generation, while the
# interrupted trial is still authenticated by its original signed source.
jq '.serial+=1' "$fixture/baseline.json" >"$fixture/later-generation.json"
retain_generation "$fixture/later-generation.json" "$recovery_source"
[[ $(jq -er .statePlaintextSha256 "$fixture/trial-manifest.json") != \
  "$(jq -er .statePlaintextSha256 "$fixture/custody/recovery/manifest.json")" ]]
if execute recover missing-source-manifest missing-source-manifest "$recovery_source"; then exit 1; fi
[[ ! -e $fixture/missing-source-manifest ]]
grep -Fxq 'WITNESS_DISCOVERY_DOMAIN=UNVERIFIED stage=receipt' "$fixture/error"
mv "$fixture/checkpoint/witness-checkpoint.json" "$fixture/checkpoint/original.json"
jq --slurpfile later "$fixture/custody/recovery/manifest.json" '
  .retainedStateSha256=$later[0].statePlaintextSha256
' "$fixture/checkpoint/original.json" >"$fixture/checkpoint/witness-checkpoint.json"
if execute recover wrong-generation normal "$recovery_source"; then exit 1; fi
[[ ! -e $fixture/wrong-generation ]]
grep -Fxq 'WITNESS_DISCOVERY_DOMAIN=UNVERIFIED stage=receipt' "$fixture/error"
mv "$fixture/checkpoint/original.json" "$fixture/checkpoint/witness-checkpoint.json"
require_success recover recovered-private normal "$recovery_source"
jq -e '.resources[1].instances[0].attributes.enabled==false' "$fixture/live.json" >/dev/null
[[ $(cat "$fixture/applies") == $'true\nfalse\ntrue\ntrue\nfalse\nfalse' && $(cat "$fixture/compensations") == false ]]
[[ -f $fixture/recovered-private/after/state.json.age ]]
echo 'PASS: protected witness checkpoint, retirement and recovery after lost publication or retirement state'
