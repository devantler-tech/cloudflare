#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
# shellcheck source=scripts/portal-journal-plan-common.shlib
source "$root/scripts/portal-journal-plan-common.shlib"
# shellcheck source=scripts/tests/provider-cli-fixture.shlib
source "$root/scripts/tests/provider-cli-fixture.shlib"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

mkdir "$scratch/root" "$scratch/root/.github" "$scratch/root/recovery"
ln -s "$root/scripts" "$scratch/root/scripts"
age-keygen -o "$scratch/identity" 2>/dev/null
age-keygen -y "$scratch/identity" >"$scratch/root/.github/dns-recovery-recipient.txt"
cat >"$scratch/state.json" <<'JSON'
{"version":4,"terraform_version":"1.12.6","serial":2,"lineage":"12345678-1234-1234-1234-123456789abc","outputs":{},"resources":[{"mode":"managed","type":"cloudflare_zone","name":"primary","instances":[{"attributes":{"name":"example.invalid","account":{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}}]}]}
JSON
cat >"$scratch/configuration.json" <<'JSON'
{"account_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","zone_name":"example.invalid","dns_records":{},"r2_buckets":{"cloudflare-bootstrap-state":{}},"r2_lifecycle_rules":{},"account_tokens":{}}
JSON
bash "$root/scripts/prepare-state-recovery-package.sh" "$scratch/root" "$scratch/state.json" "$scratch/configuration.json" \
  "$scratch/root/recovery/backend-source" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 123456789 2026-11-02T12:00:00Z >/dev/null

portal_journal_configuration "$scratch/root" "$scratch/configuration.json" fixture-portal-journal portal-journal >"$scratch/desired.json"
jq -e --slurpfile original "$scratch/configuration.json" '
  .r2_buckets["fixture-portal-journal"] == {
    jurisdiction:"eu",storage_class:"Standard",retention_lock_days:30,account_removal_journal:true
  }
  and (del(.r2_buckets["fixture-portal-journal"]) == $original[0])
' "$scratch/desired.json" >/dev/null
portal_journal_configuration "$scratch/root" "$scratch/configuration.json" platform-recovery platform-recovery >"$scratch/desired-recovery.json"
jq -e --slurpfile original "$scratch/configuration.json" '
  .r2_buckets["platform-recovery"] == {jurisdiction:"default",storage_class:"Standard"}
  and (del(.r2_buckets["platform-recovery"]) == $original[0])
' "$scratch/desired-recovery.json" >/dev/null
portal_journal_configuration "$scratch/root" "$scratch/configuration.json" world-at-ruin-witness-discovery witness-discovery >"$scratch/desired-witness.json"
jq -e --slurpfile original "$scratch/configuration.json" '
  .r2_buckets["world-at-ruin-witness-discovery"] == {
    jurisdiction:"default",storage_class:"Standard",witness_discovery_public:false
  }
  and (del(.r2_buckets["world-at-ruin-witness-discovery"]) == $original[0])
' "$scratch/desired-witness.json" >/dev/null
reviewed_buckets "$scratch/desired-witness.json"
jq '.r2_buckets["world-at-ruin-witness-discovery"].witness_discovery_public=true' \
  "$scratch/desired-witness.json" >"$scratch/public-witness.json"
if reviewed_buckets "$scratch/public-witness.json"; then
  printf '%s\n' 'FAIL: retained storage accepted public witness discovery' >&2
  exit 1
fi

reject_configuration() {
  if portal_journal_configuration "$scratch/root" "$1" "$2" "$4" >"$scratch/unexpected.json"; then
    printf 'FAIL: admitted %s\n' "$3" >&2
    exit 1
  fi
  [[ ! -s "$scratch/unexpected.json" ]]
}
reject_configuration "$scratch/configuration.json" cloudflare-bootstrap-state 'the existing state bucket' portal-journal
reject_configuration "$scratch/configuration.json" 'outside/path' 'an invalid bucket name' portal-journal
reject_configuration "$scratch/configuration.json" fixture-portal-journal 'a bucket without a reviewed profile' ''
reject_configuration "$scratch/configuration.json" fixture-portal-journal 'an unknown profile' archive
reject_configuration "$scratch/configuration.json" other-recovery 'a renamed platform recovery bucket' platform-recovery
reject_configuration "$scratch/configuration.json" platform-recovery 'the platform recovery name as the journal' portal-journal
reject_configuration "$scratch/configuration.json" world-at-ruin-witness-discovery 'the witness name as the journal' portal-journal
reject_configuration "$scratch/configuration.json" other-witness 'a renamed witness bucket' witness-discovery
reject_configuration "$scratch/configuration.json" cloudflare-bootstrap-state 'the state bucket as platform recovery' platform-recovery
jq '.r2_buckets["platform-recovery"]={}' "$scratch/configuration.json" >"$scratch/declared-recovery.json"
reject_configuration "$scratch/declared-recovery.json" platform-recovery 'an already declared platform recovery bucket' platform-recovery
jq '.account_id="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' "$scratch/configuration.json" >"$scratch/wrong-account.json"
reject_configuration "$scratch/wrong-account.json" fixture-portal-journal 'an unrelated account configuration' portal-journal

portal_journal_state "$scratch/root" "$scratch/state.json"
jq '.serial+=1' "$scratch/state.json" >"$scratch/newer-state.json"
if portal_journal_state "$scratch/root" "$scratch/newer-state.json"; then
  printf '%s\n' 'FAIL: accepted a live generation that lacked retained custody' >&2
  exit 1
fi
jq '.resources[0].name="different-zone"' "$scratch/state.json" >"$scratch/other-state.json"
if portal_journal_state "$scratch/root" "$scratch/other-state.json"; then
  printf '%s\n' 'FAIL: accepted different state bytes with the same lineage and serial' >&2
  exit 1
fi
printf '%s\n' 'PASS: portal journal proposals derive one bucket from authenticated retained configuration and state.'

planner="$root/scripts/plan-portal-journal.sh"
reject_dispatch() {
  if "$@" bash "$planner" "$root" >"$scratch/rejected.out" 2>&1; then
    printf '%s\n' 'FAIL: an unauthorized dispatch reached planning' >&2
    exit 1
  fi
  grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=dispatch' "$scratch/rejected.out"
}
reject_dispatch env -i PATH="$PATH"
dispatch=(
  env -i PATH="$PATH" GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main
  GITHUB_REPOSITORY=devantler-tech/cloudflare GITHUB_ACTOR=devantler GITHUB_RUN_ATTEMPT=1
  RUNNER_ENVIRONMENT=github-hosted GITHUB_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  GITHUB_RUN_ID=123456789 CONFIRMATION=PLAN_PORTAL_JOURNAL
  GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/portal-journal-plan.yaml@refs/heads/main
)
reject_dispatch "${dispatch[@]}" CONFIRMATION=APPLY_PORTAL_JOURNAL
reject_dispatch "${dispatch[@]}" GITHUB_ACTOR=another-actor
reject_dispatch "${dispatch[@]}" GITHUB_RUN_ATTEMPT=2
reject_dispatch "${dispatch[@]}" GITHUB_REF=refs/heads/proposal
reject_dispatch "${dispatch[@]}" GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/dns-apply.yaml@refs/heads/main
if "${dispatch[@]}" bash "$planner" "$root" >"$scratch/rejected.out" 2>&1; then
  printf '%s\n' 'FAIL: missing private inputs allowed planning' >&2
  exit 1
fi
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=configuration' "$scratch/rejected.out"
printf '%s\n' 'PASS: the read-only workflow refuses unauthorized dispatches before provider and state access.'

# Run the real planner through synthetic provider and native CLI boundaries.
# The fixture has no network path. Test shims record calls and authority.
mkdir "$scratch/bin"
touch "$scratch/root/main.tf" "$scratch/root/.terraform.lock.hcl"
fixture_portal_tmpfs "$scratch/bin" /dev/shm/cloudflare-portal-journal.XXXXXXXX
cat >"$scratch/bin/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
base=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
source "$base/root/scripts/tests/provider-cli-fixture.shlib"
fixture_portal_curl_request synthetic-cloudflare-plan-token "$@"
case "${curl_args[method]} ${curl_args[url]}" in
  "GET $prefix/r2/buckets/fixture-portal-journal")
    [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
    if [[ $(cat "$base/scenario") == occupied ]]; then
      printf '%s' '{"success":true,"result":{"name":"fixture-portal-journal"}}' >"${curl_args[output]}"
      printf 200
    else
      printf '%s' '{"success":false,"result":null,"errors":[{"code":10006}]}' >"${curl_args[output]}"
      printf 404
    fi
    ;;
  "GET $prefix/r2/buckets/platform-recovery"|"GET $prefix/r2/buckets/world-at-ruin-witness-discovery")
    # A default-jurisdiction bucket is addressed without a jurisdiction header.
    [[ -z ${curl_args[header]} ]]
    printf '%s' '{"success":false,"result":null,"errors":[{"code":10006}]}' >"${curl_args[output]}"
    printf 404
    ;;
  "GET $prefix/tokens/verify")
    printf '%s' '{"success":true,"errors":[],"result":{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"active"}}' >"${curl_args[output]}"
    printf 200
    ;;
  "POST $prefix/r2/temp-access-credentials")
    jq -e '.permission=="object-read-only" and .prefixes==null and .objects==["cloudflare/production.tfstate"] and .bucket=="cloudflare-bootstrap-state" and .ttlSeconds==900' "${curl_args[request_body]}" >/dev/null
    jq -n '{success:true,errors:[],result:{accessKeyId:("a"*32),secretAccessKey:("b"*64),sessionToken:"SYNTHETIC_SESSION_TOKEN"}}' >"${curl_args[output]}"
    printf 200
    ;;
  'GET https://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.r2.cloudflarestorage.com/cloudflare-bootstrap-state/cloudflare/production.tfstate')
    expected=$(printf '%s\n' 'user = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' 'header = "x-amz-security-token: SYNTHETIC_SESSION_TOKEN"')
    [[ ${curl_args[signing]} == aws:amz:auto:s3 && ${curl_args[authorization]} == "$expected" ]]
    printf '%s\n' 'state GET' >>"$base/state-calls"
    case $(cat "$base/scenario") in
      unavailable-state) printf '%s' '<Error>AccessDenied</Error>' >"${curl_args[output]}"; printf 403 ;;
      duplicate-state) printf '%s' '{"serial":2,"serial":3}' >"${curl_args[output]}"; printf 200 ;;
      new-generation) jq '.serial+=1' "$base/state.json" >"${curl_args[output]}"; printf 200 ;;
      canonical-custody) jq -cS '.' "$base/state.json" >"${curl_args[output]}"; printf 200 ;;
      other-content|serializer-drift) jq '.outputs={changed:{value:"fixture"}}' "$base/state.json" >"${curl_args[output]}"; printf 200 ;;
      unstable-conflict)
        if [[ $(wc -l <"$base/state-calls") -eq 1 ]]; then
          jq '.outputs={changed:{value:"fixture"}}' "$base/state.json" >"${curl_args[output]}"
        else
          jq '.outputs={changed:{value:"different"}}' "$base/state.json" >"${curl_args[output]}"
        fi
        printf 200
        ;;
      changed-state)
        if [[ $(wc -l <"$base/state-calls") -eq 2 ]]; then
          jq '.serial+=1' "$base/state.json" >"${curl_args[output]}"
        else
          cp "$base/state.json" "${curl_args[output]}"
        fi
        printf 200
        ;;
      *) cp "$base/state.json" "${curl_args[output]}"; printf 200 ;;
    esac
    ;;
  *) exit 31 ;;
esac
SH
cat >"$scratch/bin/tofu" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
base=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
[[ $1 == -chdir=* && -z ${TF_CLI_ARGS_plan:-} ]]
dir=${1#-chdir=}
shift
printf '%s %s\n' "${dir##*/}" "$*" >>"$base/tofu-calls"
case "${dir##*/} $*" in
  'work version -json')
    printf '%s\n' '{"terraform_version":"1.12.6"}'
    ;;
  'remote state pull')
    [[ -z ${AWS_SESSION_TOKEN:-} && -z ${CLOUDFLARE_API_TOKEN:-} ]]
    if [[ $(cat "$base/scenario") == raw-custody ]]; then
      jq . "$dir/terraform.tfstate"
    elif [[ $(cat "$base/scenario") == serializer-drift && $(grep -c '^remote state pull$' "$base/tofu-calls") -eq 2 ]]; then
      jq -cS . "$dir/terraform.tfstate"
    else
      cat "$dir/terraform.tfstate"
    fi
    ;;
  'work init -input=false -lockfile=readonly -no-color')
    [[ -z ${AWS_SESSION_TOKEN:-} && -z ${CLOUDFLARE_API_TOKEN:-} ]]
    grep -Fxq '  backend "local" {}' "$dir/backend_override.tf"
    ;;
  'work plan -input=false -no-color -out=portal-journal.tfplan')
    [[ ${CLOUDFLARE_API_TOKEN:-} == synthetic-cloudflare-plan-token && -z ${AWS_SESSION_TOKEN:-} ]]
    if [[ $(cat "$base/scenario") == canonical-custody ]]; then
      jq -cS '.' "$base/state.json" | cmp -s - "$dir/terraform.tfstate"
    else
      cmp -s "$base/state.json" "$dir/terraform.tfstate"
    fi
    printf '%s\n' 'synthetic private plan diagnostic'
    ;;
  'work show -json portal-journal.tfplan')
    [[ -z ${AWS_SESSION_TOKEN:-} && -z ${CLOUDFLARE_API_TOKEN:-} ]]
    jq -n --slurpfile config "$dir/production.auto.tfvars.json" --arg scenario "$(cat "$base/scenario")" \
      --arg profile "$(cat "$base/profile")" '
      (if $profile=="platform-recovery" then "platform-recovery"
       elif $profile=="witness-discovery" then "world-at-ruin-witness-discovery"
       else "fixture-portal-journal" end) as $bucket
      | (if $profile=="portal-journal" then "eu" else "default" end) as $jurisdiction
      | def change($kind; $name; $item):
        {address:($kind+"."+$name+"["+($bucket|@json)+"]"),type:$kind,mode:"managed",
          provider_name:"registry.opentofu.org/cloudflare/cloudflare",
          change:{actions:["create"],before:null,after:($item+{account_id:("a"*32),jurisdiction:$jurisdiction})}};
      {format_version:"1.2",errored:false,variables:($config[0]|map_values({value:.})),resource_changes:(
        if $profile=="platform-recovery" then
          [change("cloudflare_r2_bucket";"buckets";{name:$bucket,storage_class:"Standard"})]
        elif $profile=="witness-discovery" then
          [change("cloudflare_r2_bucket";"buckets";{name:$bucket,storage_class:"Standard"}),
           change("cloudflare_r2_managed_domain";"witness_discovery";{bucket_name:$bucket,enabled:($scenario=="public-witness-plan")})]
        else
          [change("cloudflare_r2_bucket";"buckets";{name:$bucket}),
           change("cloudflare_r2_bucket_lock";"retention";{bucket_name:$bucket,
             rules:[{id:"account-removal-retention",prefix:"",enabled:true,condition:{type:"Age",max_age_seconds:2592000}}]})]
        end)}
      | if $scenario=="unrelated-plan" then .resource_changes += [{address:"cloudflare_dns_record.unrelated",change:{actions:["update"]}}] else . end'
    ;;
  *) exit 32 ;;
esac
SH
chmod +x "$scratch/bin/"*

run_proposal() {
  local scenario=$1 profile=${2:-portal-journal}
  printf '%s\n' "$scenario" >"$scratch/scenario"
  printf '%s\n' "$profile" >"$scratch/profile"
  : >"$scratch/tofu-calls"
  : >"$scratch/state-calls"
  "${dispatch[@]}" PATH="$scratch/bin:$PATH" TF_CLI_ARGS_plan='-target=ignored' \
    CLOUDFLARE_API_TOKEN=synthetic-cloudflare-plan-token \
    CLOUDFLARE_BOOTSTRAP_CONFIGURATION="$(cat "$scratch/configuration.json")" \
    CLOUDFLARE_PORTAL_JOURNAL_BUCKET=fixture-portal-journal R2_BUCKET_PROFILE="$profile" \
    OUTPUT_DIR="$scratch/result-$scenario" DIAGNOSTIC_OUTPUT_DIR="$scratch/conflict-$scenario" \
    bash "$planner" "$scratch/root" >"$scratch/run.out" 2>&1
}

if ! run_proposal accepted; then
  cat "$scratch/run.out" >&2
  exit 1
fi
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=ENCRYPTED provider_writes=0' "$scratch/run.out"
[[ $(wc -l <"$scratch/run.out") -eq 1 ]]
[[ $(grep -c '^remote state pull$' "$scratch/tofu-calls") -eq 2 ]]
[[ $(grep -c '^state GET$' "$scratch/state-calls") -eq 2 ]]
age -d -i "$scratch/identity" "$scratch/result-accepted/configuration.json.age" >"$scratch/recovered-configuration.json"
cmp "$scratch/desired.json" "$scratch/recovered-configuration.json"
age -d -i "$scratch/identity" "$scratch/result-accepted/plan.json.age" >"$scratch/recovered-plan.json"
jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket fixture-portal-journal --arg profile portal-journal \
  -f "$root/scripts/check-portal-journal-plan.jq" "$scratch/recovered-plan.json" >/dev/null
jq -e --arg state "$(state_hash "$scratch/state.json")" --arg plan "$(state_hash "$scratch/recovered-plan.json")" \
  --arg cfg "$(state_hash "$scratch/recovered-configuration.json")" \
  --arg cfg_cipher "$(state_hash "$scratch/result-accepted/configuration.json.age")" \
  --arg plan_cipher "$(state_hash "$scratch/result-accepted/plan.json.age")" '
  .kind=="cloudflare-portal-journal-plan" and .retainedStateSha256==$state and .planPlaintextSha256==$plan
  and .configurationPlaintextSha256==$cfg and .configurationCiphertextSha256==$cfg_cipher and .planCiphertextSha256==$plan_cipher
  and .resourceCreates==2 and .resourceUpdates==0 and .resourceDeletes==0
' "$scratch/result-accepted/manifest.json" >/dev/null

if ! run_proposal raw-custody; then
  cat "$scratch/run.out" >&2
  exit 1
fi
jq -e --arg state "$(state_hash "$scratch/state.json")" '.retainedStateSha256==$state' \
  "$scratch/result-raw-custody/manifest.json" >/dev/null
if ! run_proposal canonical-custody; then
  cat "$scratch/run.out" >&2
  exit 1
fi
jq -e --arg state "$(state_hash "$scratch/state.json")" '.retainedStateSha256==$state' \
  "$scratch/result-canonical-custody/manifest.json" >/dev/null

# The platform recovery bucket: one default-jurisdiction bucket, no lock. The
# private journal name input is ignored for this profile.
if ! run_proposal recovery-bucket platform-recovery; then
  cat "$scratch/run.out" >&2
  exit 1
fi
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=ENCRYPTED provider_writes=0' "$scratch/run.out"
age -d -i "$scratch/identity" "$scratch/result-recovery-bucket/configuration.json.age" | cmp -s "$scratch/desired-recovery.json" -
age -d -i "$scratch/identity" "$scratch/result-recovery-bucket/plan.json.age" >"$scratch/recovered-recovery-plan.json"
jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket platform-recovery --arg profile platform-recovery \
  -f "$root/scripts/check-portal-journal-plan.jq" "$scratch/recovered-recovery-plan.json" >/dev/null
jq -e '.resourceCreates==1 and .resourceUpdates==0 and .resourceDeletes==0' \
  "$scratch/result-recovery-bucket/manifest.json" >/dev/null
if ! run_proposal witness-bucket witness-discovery; then
  cat "$scratch/run.out" >&2
  exit 1
fi
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=ENCRYPTED provider_writes=0' "$scratch/run.out"
age -d -i "$scratch/identity" "$scratch/result-witness-bucket/configuration.json.age" | cmp -s "$scratch/desired-witness.json" -
age -d -i "$scratch/identity" "$scratch/result-witness-bucket/plan.json.age" >"$scratch/recovered-witness-plan.json"
bucket_provision_plan "$root" witness-discovery aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa world-at-ruin-witness-discovery \
  "$scratch/recovered-witness-plan.json"
jq -e '.resourceCreates==2 and .resourceUpdates==0 and .resourceDeletes==0' \
  "$scratch/result-witness-bucket/manifest.json" >/dev/null
if run_proposal public-witness-plan witness-discovery; then
  printf '%s\n' 'FAIL: planner encrypted a proposal with public witness discovery' >&2
  exit 1
fi
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=boundary' "$scratch/run.out"
grep -qx 'CLOUDFLARE_WITNESS_PLAN_CHECK=FAILED check=domain-change' "$scratch/run.out"
[[ ! -e "$scratch/result-public-witness-plan" ]]
if run_proposal unknown-profile archive; then
  printf '%s\n' 'FAIL: planner accepted a bucket without a reviewed profile' >&2
  exit 1
fi
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=configuration' "$scratch/run.out"
[[ ! -s "$scratch/tofu-calls" && ! -e "$scratch/result-unknown-profile" ]]

for scenario in occupied unavailable-state duplicate-state new-generation other-content serializer-drift unstable-conflict unrelated-plan changed-state; do
  if run_proposal "$scenario"; then
    printf 'FAIL: planner exported an unsafe proposal: %s\n' "$scenario" >&2
    exit 1
  fi
  [[ ! -e "$scratch/result-$scenario" ]]
  case $scenario in
    occupied)
      grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=bucket-absence' "$scratch/run.out"
      [[ ! -s "$scratch/tofu-calls" ]]
      ;;
    unavailable-state) grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=state-read' "$scratch/run.out" ;;
    duplicate-state) grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=state-parse' "$scratch/run.out" ;;
    new-generation | other-content | serializer-drift)
      verdict=retained-generation
      if [[ $scenario != new-generation ]]; then verdict=retained-content; fi
      grep -qx "CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=$verdict" "$scratch/run.out"
      [[ $(grep -c '^state GET$' "$scratch/state-calls") -eq 2 ]]
      [[ $(grep -c '^remote state pull$' "$scratch/tofu-calls") -eq 2 ]]
      if grep -q '^work plan ' "$scratch/tofu-calls"; then
        printf 'FAIL: an unverified snapshot reached the resource planner\n' >&2
        exit 1
      fi
      conflict="$scratch/conflict-$scenario"
      bash "$root/scripts/check-state-recovery-package.sh" "$scratch/root" "$conflict" --identity-file "$scratch/identity" >/dev/null
      age -d -i "$scratch/identity" "$conflict/state.json.age" >"$scratch/conflict-state.json"
      age -d -i "$scratch/identity" "$conflict/configuration.json.age" | cmp -s "$scratch/configuration.json" -
      if [[ $scenario != new-generation ]]; then
        jq -e '.serial==2 and .outputs.changed.value=="fixture"' "$scratch/conflict-state.json" >/dev/null
      else
        jq -e '.serial==3 and .outputs=={}' "$scratch/conflict-state.json" >/dev/null
      fi
      ;;
    unstable-conflict)
      grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=retained-capture-changed' "$scratch/run.out"
      [[ ! -e "$scratch/conflict-$scenario" ]]
      ;;
    unrelated-plan) grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=boundary' "$scratch/run.out" ;;
    changed-state) grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=state-changed' "$scratch/run.out" ;;
  esac
done
[[ ! -e "$scratch/conflict-accepted" && ! -e "$scratch/conflict-raw-custody" && ! -e "$scratch/conflict-canonical-custody" ]]
printf '%s\n' 'PASS: a new journal yields encrypted evidence only from a read-only state session and an unchanged retained generation.'
