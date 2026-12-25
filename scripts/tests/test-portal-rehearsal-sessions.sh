#!/usr/bin/env bash
# Synthetic GitHub and R2 calls only. Exercise the actual issuer and age envelope.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$root"
base=$(mktemp -d)
trap 'rm -rf -- "$base"' EXIT
unset CLOUDFLARE_API_TOKEN
export ISSUER_SYSTEM_SHASUM
ISSUER_SYSTEM_SHASUM=$(command -v shasum)
export ISSUER_TEST="$base" RUNNER_TEMP="$base/runner"
export GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main GITHUB_REF_PROTECTED=true
export GITHUB_REPOSITORY=devantler-tech/cloudflare GITHUB_ACTOR='botantler-1[bot]' GITHUB_ACTOR_ID=185060876
export GITHUB_RUN_ATTEMPT=1 RUNNER_ENVIRONMENT=github-hosted
export GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/portal-rehearsal-session-issuer.yaml@refs/heads/main
export GITHUB_RUN_ID=49112345679 PLATFORM_RUN=49112345678 GITHUB_SHA
GITHUB_SHA=$(git rev-parse HEAD)
export GITHUB_EVENT_PATH="$base/event.json" GITHUB_OUTPUT="$base/outputs"
# GitHub App tokens come in two formats: short and opaque, and long with dots and hyphens.
export ISSUER_OPAQUE_TOKEN=ghs_SyntheticRehearsalReadAccess0123456789
export ISSUER_LONG_TOKEN
ISSUER_LONG_TOKEN="ghs_1025824_fictional.$(printf "%0300d" 0 | tr 0 a).signature-with_both"
export GH_TOKEN=$ISSUER_LONG_TOKEN
export ISSUER_PLATFORM_HEAD=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
export ISSUER_FIXTURE_ACCOUNT=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export ISSUER_FIXTURE_BUCKET=fictional-recovery-journal
export PATH="$base/bin:$PATH"
mkdir -p "$base/bin" "$base/request" "$RUNNER_TEMP"
yq -o=json '.' .github/chainguard/portal-rehearsal-dispatch.sts.yaml |
  jq -e --arg workflow 'devantler-tech/platform/.github/workflows/verify-paired-portal-restore-fixture.yaml@refs/heads/main' '
    . as $policy |
    keys==["claim_pattern","issuer","permissions","subject"] and
    .issuer=="https://token.actions.githubusercontent.com" and .subject=="repo:devantler-tech/platform:environment:prod" and
    .permissions=={actions:"write"} and
    (.claim_pattern | keys==["ref","ref_protected","repository_id","repository_owner_id","workflow_ref"] and
      .ref=="refs/heads/main" and .ref_protected=="true" and .repository_id=="494599576" and .repository_owner_id=="178524219") and
    ($workflow|test($policy.claim_pattern.workflow_ref)) and
    (($workflow+"-other")|test($policy.claim_pattern.workflow_ref)|not)
  ' >/dev/null
: >"$GITHUB_OUTPUT"
: >"$base/provider-calls"
jq -n --arg run "$PLATFORM_RUN" '
  {inputs:{platform_run:$run},sender:{id:185060876,type:"Bot",login:"botantler-1[bot]"},
   repository:{full_name:"devantler-tech/cloudflare"}}
' >"$GITHUB_EVENT_PATH"
age-keygen -o "$base/identity.key" 2>/dev/null
recipient=$(age-keygen -y "$base/identity.key")
digest() {
  local result
  result=$(printf '%s' "$ISSUER_FIXTURE_ACCOUNT/$1" | shasum -a 256)
  printf '%s' "${result%% *}"
}
journal_scope=$(digest "$ISSUER_FIXTURE_BUCKET")
control_scope=$(digest portal-rehearsal-control)
jq -n --arg platform "$PLATFORM_RUN" --arg head "$ISSUER_PLATFORM_HEAD" --arg issuer "$GITHUB_RUN_ID" \
  --arg recipient "$recipient" --arg journal "$journal_scope" --arg control "$control_scope" \
  '{schemaVersion:1,kind:"portal-rehearsal-authorization",platformRun:$platform,platformHead:$head,issuerRun:$issuer,
    recipient:$recipient,journalScopeSha256:$journal,controlScopeSha256:$control,createdAt:(now|floor|todateiso8601)}' \
  >"$base/request/authorization.json"
(cd "$base/request" && zip -q "$base/authorization.zip" authorization.json)

cat >"$base/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
url='' output='' method=GET header='' request=''
while (( $# )); do
  case "$1" in
    --url) url=$2; shift ;;
    --output) output=$2; shift ;;
    --request) method=$2; shift ;;
    --config|--write-out|--proto|--noproxy|--max-redirs|--connect-timeout|--max-time|--max-filesize) shift ;;
    --header) if [[ $2 == cf-r2-jurisdiction:* ]]; then header=$2; fi; shift ;;
    --data-binary) request=${2#@}; shift ;;
    --disable|--fail|--silent|--show-error) ;;
    *) exit 82 ;;
  esac
  shift
done
read -r configuration
if [[ -z $url ]]; then
  [[ $configuration == 'url = "https://productionresultssa15.blob.core.windows.net/fixture/authorization.zip"' ]]
  cp "$ISSUER_TEST/authorization.zip" "$output"
  exit
fi
platform=https://api.github.com/repos/devantler-tech/platform
provider=https://api.cloudflare.com/client/v4
r2="$provider/accounts/$ISSUER_FIXTURE_ACCOUNT/r2"
if [[ $url == "$platform/"* ]]; then
  case "$configuration" in
    "header = \"Authorization: Bearer $ISSUER_OPAQUE_TOKEN\"" | "header = \"Authorization: Bearer $ISSUER_LONG_TOKEN\"") ;;
    *) exit 85 ;;
  esac
else
  [[ $url == "$provider/"* ]]
  [[ $configuration == 'header = "Authorization: Bearer fictional-provider-token-value"' ]]
  printf '%s\n' "$method $url" >>"$ISSUER_TEST/provider-calls"
fi
case "$method $url" in
  "GET $platform/actions/runs/$PLATFORM_RUN")
    path=.github/workflows/verify-paired-portal-restore-fixture.yaml
    if [[ ${ISSUER_SCENARIO:-} == wrong-workflow ]]; then path=.github/workflows/ci.yaml; fi
    jq -nc --arg run "$PLATFORM_RUN" --arg head "$ISSUER_PLATFORM_HEAD" --arg path "$path" '
      {id:($run|tonumber),head_sha:$head,path:$path,workflow_id:438806369,head_branch:"main",
        event:"workflow_dispatch",run_attempt:1,status:"in_progress",
        repository:{id:494599576,full_name:"devantler-tech/platform"},
        head_repository:{id:494599576,full_name:"devantler-tech/platform"}}' >"$output"
    ;;
  "GET $platform/commits/$ISSUER_PLATFORM_HEAD")
    jq -nc --arg head "$ISSUER_PLATFORM_HEAD" '{sha:$head,commit:{verification:{verified:true,reason:"valid"}}}' >"$output"
    ;;
  "GET $platform/actions/runs/$PLATFORM_RUN/artifacts?per_page=2&name=portal-rehearsal-authorization")
    checksum=$(shasum -a 256 "$ISSUER_TEST/authorization.zip")
    jq -nc --arg run "$PLATFORM_RUN" --arg head "$ISSUER_PLATFORM_HEAD" --arg digest "sha256:${checksum%% *}" '
      {total_count:1,artifacts:[{id:16690000000,name:"portal-rehearsal-authorization",size_in_bytes:412,expired:false,digest:$digest,
        workflow_run:{id:($run|tonumber),head_sha:$head,repository_id:494599576,head_repository_id:494599576}}]}' >"$output"
    ;;
  "GET $platform/actions/artifacts/16690000000/zip")
    printf '302 https://productionresultssa15.blob.core.windows.net/fixture/authorization.zip'
    ;;
  "GET $provider/zones?name=devantler.tech&per_page=50")
    jq -nc --arg account "$ISSUER_FIXTURE_ACCOUNT" '
      {success:true,errors:[],result_info:{total_count:1,total_pages:1},result:[{name:"devantler.tech",status:"active",account:{id:$account}}]}' >"$output"
    ;;
  "GET $r2/buckets/$ISSUER_FIXTURE_BUCKET"|"GET $r2/buckets/portal-rehearsal-control")
    [[ $header == 'cf-r2-jurisdiction: eu' ]]
    jq -nc --arg name "${url##*/}" '{success:true,errors:[],result:{name:$name,jurisdiction:"eu",storage_class:"Standard"}}' >"$output"
    ;;
  "GET $r2/buckets/$ISSUER_FIXTURE_BUCKET/lock")
    [[ $header == 'cf-r2-jurisdiction: eu' ]]
    if [[ ${ISSUER_SCENARIO:-} == unlocked-journal ]]; then
      printf '%s' '{"success":true,"errors":[],"result":{"rules":[]}}' >"$output"
    else
      printf '%s' '{"success":true,"errors":[],"result":{"rules":[{"id":"account-removal-retention","enabled":true,"prefix":"","condition":{"type":"Age","maxAgeSeconds":2592000}}]}}' >"$output"
    fi
    ;;
  "GET $r2/buckets/$ISSUER_FIXTURE_BUCKET/lifecycle")
    [[ $header == 'cf-r2-jurisdiction: eu' ]]
    printf '%s' '{"success":true,"errors":[],"result":{"rules":[]}}' >"$output"
    ;;
  "GET $r2/buckets/portal-rehearsal-control/domains/managed")
    [[ $header == 'cf-r2-jurisdiction: eu' ]]
    if [[ ${ISSUER_SCENARIO:-} == public-control ]]; then
      printf '%s' '{"success":true,"errors":[],"result":{"enabled":true}}' >"$output"
    else
      printf '%s' '{"success":true,"errors":[],"result":{"enabled":false}}' >"$output"
    fi
    ;;
  "GET $r2/buckets/portal-rehearsal-control/domains/custom")
    [[ $header == 'cf-r2-jurisdiction: eu' ]]
    printf '%s' '{"success":true,"errors":[],"result":{"domains":[]}}' >"$output"
    ;;
  "GET $provider/accounts/$ISSUER_FIXTURE_ACCOUNT/tokens/verify")
    printf '%s' '{"success":true,"errors":[],"result":{"status":"active","id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}' >"$output"
    ;;
  "POST $r2/temp-access-credentials")
    [[ $header == 'cf-r2-jurisdiction: eu' && -f $request ]]
    jq -e --arg bucket "$ISSUER_FIXTURE_BUCKET" --arg run "$PLATFORM_RUN" '
      keys==["bucket","parentAccessKeyId","permission","prefixes","ttlSeconds"] and
      .parentAccessKeyId==("b"*32) and .bucket==$bucket and .ttlSeconds==900 and
      .prefixes==["account-deletion/v1/portal-recovery-"+$run+"/"]' "$request" >/dev/null
    case "$(jq -r .permission "$request")" in
      object-read-write) identity=c ;;
      object-read-only) identity=d ;;
      *) exit 83 ;;
    esac
    # The provider answers with the parent access key ID for every session.
    secret=$(printf "%064d" 0 | tr 0 "$identity")
    if [[ ${ISSUER_SCENARIO:-} == parent-secret ]]; then
      secret=$(printf %s fictional-provider-token-value | shasum -a 256)
      secret=${secret%% *}
    fi
    token=$(printf "%032d" 0 | tr 0 "$identity")
    if [[ ${ISSUER_SCENARIO:-} == same-secret ]]; then secret=$(printf "%064d" 0 | tr 0 c); fi
    if [[ ${ISSUER_SCENARIO:-} == same-token ]]; then token=$(printf "%032d" 0 | tr 0 c); fi
    jq -nc --arg token "$token" --arg secret "$secret" '{success:true,errors:[],
      result:{accessKeyId:("b"*32),secretAccessKey:$secret,sessionToken:$token}}' >"$output"
    ;;
  *) exit 84 ;;
esac
STUB
chmod +x "$base/bin/curl"

cat >"$base/bin/shasum" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ ${ISSUER_SCENARIO:-} == missing-digest && ${!#} == "$RUNNER_TEMP/portal-rehearsal-authorization.json" ]]; then
  exit 1
fi
exec "$ISSUER_SYSTEM_SHASUM" "$@"
STUB
chmod +x "$base/bin/shasum"

bash scripts/issue-portal-rehearsal-sessions.sh admit >"$base/admit.log"
grep -qx 'PORTAL_REHEARSAL_ISSUER=AUTHORIZED' "$base/admit.log"
[[ ! -s $base/provider-calls ]]
export AUTHORIZATION_SHA256
AUTHORIZATION_SHA256=$(sed -n 's/^sha256=//p' "$GITHUB_OUTPUT")
export CLOUDFLARE_API_TOKEN=fictional-provider-token-value
export CLOUDFLARE_PORTAL_JOURNAL_BUCKET="$ISSUER_FIXTURE_BUCKET"
# Admission used the long format; issue with the opaque one.
GH_TOKEN=$ISSUER_OPAQUE_TOKEN bash scripts/issue-portal-rehearsal-sessions.sh issue >"$base/issue.log"
grep -qx 'PORTAL_REHEARSAL_ISSUER=VERIFIED' "$base/issue.log"
age -d -i "$base/identity.key" "$RUNNER_TEMP/portal-rehearsal-sessions.age" |
  jq -e --arg run "$PLATFORM_RUN" --arg issuer "$GITHUB_RUN_ID" --arg head "$ISSUER_PLATFORM_HEAD" \
    --arg auth "$AUTHORIZATION_SHA256" --arg journal "$journal_scope" --arg control "$control_scope" '
    .kind=="portal-rehearsal-journal-sessions" and .platformRun==$run and .issuerRun==$issuer and
    .platformHead==$head and .authorizationSha256==$auth and .journalScopeSha256==$journal and .controlScopeSha256==$control and
    .writer.sessionToken==("c"*32) and .reader.sessionToken==("d"*32) and
    .writer.expiresAt==.reader.expiresAt and (.reader.expiresAt|fromdateiso8601)>now
  ' >/dev/null
[[ $(grep -c '^POST ' "$base/provider-calls") == 2 ]]

expect_refusal() {
  local stage=$1
  shift
  if "$@" >"$base/refusal.log" 2>&1; then
    printf 'Expected refusal at %s\n' "$stage" >&2
    exit 1
  fi
  grep -qx "PORTAL_REHEARSAL_ISSUER=UNVERIFIED stage=$stage" "$base/refusal.log"
  [[ $(grep -c '^POST ' "$base/provider-calls") == 2 ]]
}
# The long format passes the token check here and stops at the finished output.
expect_refusal issue-output bash scripts/issue-portal-rehearsal-sessions.sh issue
mv "$RUNNER_TEMP/portal-rehearsal-sessions.age" "$base/verified.age"
for token in github_pat_synthetic_rehearsal_read_access0123456789 ghs_short '' \
  "$ISSUER_OPAQUE_TOKEN\"" "$ISSUER_OPAQUE_TOKEN"$'\nurl = x' "ghs_$(printf '%01021d' 0)"; do
  GH_TOKEN=$token expect_refusal github-authorization bash scripts/issue-portal-rehearsal-sessions.sh issue
done
GITHUB_RUN_ID=49112345680 expect_refusal authorization bash scripts/issue-portal-rehearsal-sessions.sh issue
AUTHORIZATION_SHA256=$(printf '%064d' 0) expect_refusal authorization bash scripts/issue-portal-rehearsal-sessions.sh issue
ISSUER_SCENARIO=wrong-workflow expect_refusal platform-run bash scripts/issue-portal-rehearsal-sessions.sh issue
GITHUB_RUN_ATTEMPT=2 expect_refusal dispatch bash scripts/issue-portal-rehearsal-sessions.sh issue
jq '.sender.type="User"' "$GITHUB_EVENT_PATH" >"$base/wrong-sender.json"
GITHUB_EVENT_PATH="$base/wrong-sender.json" expect_refusal dispatch bash scripts/issue-portal-rehearsal-sessions.sh issue
jq '.sender.id=296234498' "$GITHUB_EVENT_PATH" >"$base/wrong-sender.json"
GITHUB_EVENT_PATH="$base/wrong-sender.json" expect_refusal dispatch bash scripts/issue-portal-rehearsal-sessions.sh issue

(
  export GITHUB_ACTOR=devantler GITHUB_ACTOR_ID=26203420
  export GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/verify-portal-rehearsal-scopes.yaml@refs/heads/main
  export GITHUB_EVENT_PATH="$base/scope-event.json"
  export CONFIRMATION=VERIFY_PORTAL_REHEARSAL_SCOPES EXPECTED_HEAD="$GITHUB_SHA" RECEIPT_RECIPIENT="$recipient"
  jq -nc --arg head "$EXPECTED_HEAD" --arg recipient "$RECEIPT_RECIPIENT" '
    {sender:{login:"devantler",id:26203420,type:"User"},repository:{full_name:"devantler-tech/cloudflare"},
      inputs:{confirmation:"VERIFY_PORTAL_REHEARSAL_SCOPES",expected_head:$head,receipt_recipient:$recipient}}
  ' >"$GITHUB_EVENT_PATH"
  receipt="$RUNNER_TEMP/portal-rehearsal-scopes.age"
  before=$(wc -l <"$base/provider-calls")
  bash scripts/verify-portal-rehearsal-scopes.sh >"$base/scope.log"
  grep -qx 'PORTAL_REHEARSAL_SCOPES=VERIFIED' "$base/scope.log"
  age -d -i "$base/identity.key" "$receipt" |
    jq -e --arg run "$GITHUB_RUN_ID" --arg head "$GITHUB_SHA" --arg journal "$journal_scope" --arg control "$control_scope" '
      .=={schemaVersion:1,kind:"portal-rehearsal-scope-receipt",run:$run,head:$head,
        journalScopeSha256:$journal,controlScopeSha256:$control}
    ' >/dev/null
  [[ $(tail -n "+$((before + 1))" "$base/provider-calls" | grep -c '^GET ') == 7 ]]
  [[ $(wc -l <"$base/provider-calls") -eq $((before + 7)) ]]
  mv "$receipt" "$base/verified-scopes.age"

  expect_scope_refusal() {
    local stage=$1
    if bash scripts/verify-portal-rehearsal-scopes.sh >"$base/refusal.log" 2>&1; then
      printf 'Expected scope receipt refusal at %s\n' "$stage" >&2
      exit 1
    fi
    grep -qx "PORTAL_REHEARSAL_SCOPES=UNVERIFIED stage=$stage" "$base/refusal.log"
    [[ ! -e $receipt ]]
    [[ $(grep -c '^POST ' "$base/provider-calls") == 2 ]]
  }
  GITHUB_RUN_ATTEMPT=2 expect_scope_refusal dispatch
  RECEIPT_RECIPIENT=unbound expect_scope_refusal dispatch
  ISSUER_SCENARIO=public-control expect_scope_refusal control
  ISSUER_SCENARIO=unlocked-journal expect_scope_refusal journal
)

unset CLOUDFLARE_API_TOKEN
mkdir "$base/missing-digest"
: >"$base/missing-digest-output"
RUNNER_TEMP="$base/missing-digest" GITHUB_OUTPUT="$base/missing-digest-output" ISSUER_SCENARIO=missing-digest \
  expect_refusal authorization-digest bash scripts/issue-portal-rehearsal-sessions.sh admit
[[ ! -s $base/missing-digest-output ]]

# The writer can delete, so the bucket lock protects the records. No session is
# requested when either bucket is not protected as expected.
for refusal in unlocked-journal:journal public-control:control; do
  CLOUDFLARE_API_TOKEN=fictional-provider-token-value ISSUER_SCENARIO=${refusal%%:*} \
    expect_refusal "${refusal#*:}" bash scripts/issue-portal-rehearsal-sessions.sh issue
done

# A session that holds the parent's own secret is not a scoped session, and the reader
# must not share the writer's secret or token.
for refusal in parent-secret:session same-secret:encrypted-output same-token:encrypted-output; do
  if CLOUDFLARE_API_TOKEN=fictional-provider-token-value ISSUER_SCENARIO=${refusal%%:*} \
    bash scripts/issue-portal-rehearsal-sessions.sh issue >"$base/refusal.log" 2>&1; then
    printf 'Expected refusal of %s\n' "${refusal%%:*}" >&2
    exit 1
  fi
  grep -qx "PORTAL_REHEARSAL_ISSUER=UNVERIFIED stage=${refusal#*:}" "$base/refusal.log"
  [[ ! -e $RUNNER_TEMP/portal-rehearsal-sessions.age ]]
done

printf '%s\n' 'PASS: protected receipt and issuance, read-only scope verification, exact session privileges and run binding.'
