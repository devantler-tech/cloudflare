#!/usr/bin/env bash
set -euo pipefail
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=scripts/r2-backend-common.shlib
source "$root/scripts/r2-backend-common.shlib"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/root" "$scratch/root/.github" "$scratch/root/recovery"
ln -s "$root/scripts" "$scratch/root/scripts"
age-keygen -o "$scratch/identity" 2>/dev/null
age-keygen -y "$scratch/identity" >"$scratch/root/.github/dns-recovery-recipient.txt"
printf '%s\n' '{"version":4,"terraform_version":"1.12.6","serial":1,"lineage":"12345678-1234-1234-1234-123456789abc","outputs":{},"resources":[{"mode":"managed","type":"cloudflare_zone","name":"primary","instances":[{"attributes":{"name":"example.invalid","account":{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}}]}]}' >"$scratch/state.json"
printf '%s\n' '{"account_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","zone_name":"example.invalid","dns_records":{},"r2_buckets":{"cloudflare-bootstrap-state":{}},"r2_lifecycle_rules":{},"account_tokens":{}}' >"$scratch/configuration.json"
bash "$root/scripts/prepare-state-recovery-package.sh" "$scratch/root" "$scratch/state.json" "$scratch/configuration.json" "$scratch/root/recovery/backend-source" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 123456789 2026-11-02T12:00:00Z >/dev/null
backend_configuration "$scratch/root" "$scratch/configuration.json"
backend_live_configuration "$scratch/root" "$scratch/configuration.json"

# A future retained journal may coexist with the state bucket. The old
# bootstrap input boundary stays restricted to its original bucket.
for scenario in journal third-bucket expiring-journal foreign-journal; do
  mkdir -p "$scratch/$scenario/.github" "$scratch/$scenario/recovery"
  ln -s "$root/scripts" "$scratch/$scenario/scripts"
  cp "$scratch/root/.github/dns-recovery-recipient.txt" "$scratch/$scenario/.github/"
  jq --arg scenario "$scenario" '
    .r2_buckets["fixture-portal-journal"]={jurisdiction:"eu",storage_class:"Standard",retention_lock_days:30,account_removal_journal:true}
    | if $scenario=="third-bucket" then .r2_buckets["fixture-unrelated"]={}
      elif $scenario=="expiring-journal" then .r2_lifecycle_rules["fixture-portal-journal"]=[{enabled:true,delete_objects_after_days:31}]
      elif $scenario=="foreign-journal" then .r2_buckets["fixture-portal-journal"].jurisdiction="default"
      else . end
  ' "$scratch/configuration.json" >"$scratch/$scenario.json"
  bash "$root/scripts/prepare-state-recovery-package.sh" "$scratch/$scenario" "$scratch/state.json" "$scratch/$scenario.json" \
    "$scratch/$scenario/recovery/backend-source" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 123456789 2026-11-02T12:00:00Z >/dev/null
  if [[ $scenario == journal ]]; then
    backend_live_configuration "$scratch/$scenario" "$scratch/$scenario.json"
    if backend_configuration "$scratch/$scenario" "$scratch/$scenario.json"; then
      printf '%s\n' 'FAIL: the frozen bootstrap admitted a new bucket' >&2
      exit 1
    fi
  elif backend_live_configuration "$scratch/$scenario" "$scratch/$scenario.json"; then
    printf 'FAIL: the live backend admitted %s\n' "$scenario" >&2
    exit 1
  fi
done
# The platform recovery bucket is the other reviewed addition. It may sit beside
# the state bucket with or without the journal, only in its exact shape.
recovery_bucket='{"jurisdiction":"default","storage_class":"Standard"}'
journal_bucket='{"jurisdiction":"eu","storage_class":"Standard","retention_lock_days":30,"account_removal_journal":true}'
for scenario in recovery journal-and-recovery recovery-eu recovery-locked recovery-expiring recovery-infrequent \
  recovery-located recovery-journal-flag two-journals; do
  mkdir -p "$scratch/$scenario/.github" "$scratch/$scenario/recovery"
  ln -s "$root/scripts" "$scratch/$scenario/scripts"
  cp "$scratch/root/.github/dns-recovery-recipient.txt" "$scratch/$scenario/.github/"
  jq --arg scenario "$scenario" --argjson recovery "$recovery_bucket" --argjson journal "$journal_bucket" '
    .r2_buckets["platform-recovery"]=$recovery
    | if $scenario=="journal-and-recovery" then .r2_buckets["fixture-portal-journal"]=$journal
      elif $scenario=="recovery-eu" then .r2_buckets["platform-recovery"].jurisdiction="eu"
      elif $scenario=="recovery-locked" then .r2_buckets["platform-recovery"].retention_lock_days=90
      elif $scenario=="recovery-expiring" then .r2_lifecycle_rules["platform-recovery"]=[{enabled:true,delete_objects_after_days:31}]
      elif $scenario=="recovery-infrequent" then .r2_buckets["platform-recovery"].storage_class="InfrequentAccess"
      elif $scenario=="recovery-located" then .r2_buckets["platform-recovery"].location="weur"
      elif $scenario=="recovery-journal-flag" then .r2_buckets["platform-recovery"].account_removal_journal=true
      elif $scenario=="two-journals" then .r2_buckets["fixture-portal-journal"]=$journal | .r2_buckets["fixture-second-journal"]=$journal
      else . end
  ' "$scratch/configuration.json" >"$scratch/$scenario.json"
  bash "$root/scripts/prepare-state-recovery-package.sh" "$scratch/$scenario" "$scratch/state.json" "$scratch/$scenario.json" \
    "$scratch/$scenario/recovery/backend-source" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 123456789 2026-11-02T12:00:00Z >/dev/null
  case $scenario in
    recovery | journal-and-recovery)
      backend_live_configuration "$scratch/$scenario" "$scratch/$scenario.json"
      if backend_configuration "$scratch/$scenario" "$scratch/$scenario.json"; then
        printf 'FAIL: the frozen bootstrap admitted %s\n' "$scenario" >&2
        exit 1
      fi
      ;;
    *)
      if backend_live_configuration "$scratch/$scenario" "$scratch/$scenario.json"; then
        printf 'FAIL: the live backend admitted %s\n' "$scenario" >&2
        exit 1
      fi
      ;;
  esac
done

# Additions run one after another, in either order: each derives from the
# retained configuration that already holds the earlier one. A second journal
# or a second platform recovery bucket is never derived.
# shellcheck source=scripts/portal-journal-plan-common.shlib
source "$root/scripts/portal-journal-plan-common.shlib"
portal_journal_configuration "$scratch/journal" "$scratch/journal.json" platform-recovery platform-recovery \
  >"$scratch/journal-then-recovery.json"
jq -e --argjson recovery "$recovery_bucket" '.r2_buckets["platform-recovery"]==$recovery and
  (.r2_buckets|keys)==["cloudflare-bootstrap-state","fixture-portal-journal","platform-recovery"]' \
  "$scratch/journal-then-recovery.json" >/dev/null
portal_journal_configuration "$scratch/recovery" "$scratch/recovery.json" fixture-portal-journal portal-journal \
  >"$scratch/recovery-then-journal.json"
jq -e '(.r2_buckets|keys)==["cloudflare-bootstrap-state","fixture-portal-journal","platform-recovery"]' \
  "$scratch/recovery-then-journal.json" >/dev/null
reject_derivation() {
  if portal_journal_configuration "$scratch/$1" "$scratch/$1.json" "$2" "$3" >"$scratch/unexpected.json"; then
    printf 'FAIL: derived %s\n' "$4" >&2
    exit 1
  fi
  [[ ! -s "$scratch/unexpected.json" ]]
}
reject_derivation journal fixture-second-journal portal-journal 'a second journal'
reject_derivation recovery platform-recovery platform-recovery 'a second platform recovery bucket'
reject_derivation journal-and-recovery fixture-second-journal portal-journal 'a second journal beside recovery'
reject_derivation recovery-eu fixture-portal-journal portal-journal 'an addition beside a misshapen recovery bucket'
reject_derivation recovery portal-rehearsal-control portal-rehearsal-control 'a rehearsal control bucket without a journal'
reject_derivation journal portal-rehearsal-control portal-journal 'the fixed control name used as a journal'
reject_derivation recovery platform-recovery portal-journal 'the production recovery name used as a journal'
reject_derivation journal platform-recovery-rehearsal portal-journal 'the fixed Platform rehearsal name used as a journal'
portal_journal_configuration "$scratch/recovery" "$scratch/recovery.json" platform-recovery-rehearsal platform-recovery-rehearsal \
  >"$scratch/recovery-then-rehearsal.json"
jq -e --slurpfile retained "$scratch/recovery.json" \
  --slurpfile example "$root/examples/recovery-rehearsal-source/rehearsal-source.tfvars.example.json" '
  .r2_buckets["platform-recovery-rehearsal"] == $example[0].r2_buckets["platform-recovery-rehearsal"]
  and del(.r2_buckets["platform-recovery-rehearsal"]) == $retained[0]
' "$scratch/recovery-then-rehearsal.json" >/dev/null
portal_journal_configuration "$scratch/journal" "$scratch/journal.json" portal-rehearsal-control portal-rehearsal-control \
  >"$scratch/journal-then-control.json"
jq -e --slurpfile retained "$scratch/journal.json" '
  .r2_buckets["portal-rehearsal-control"] == {jurisdiction:"eu",storage_class:"Standard"}
  and del(.r2_buckets["portal-rehearsal-control"]) == $retained[0]
' "$scratch/journal-then-control.json" >/dev/null
for filter in '.r2_buckets["portal-rehearsal-control"].jurisdiction = "default"' \
  '.r2_buckets["portal-rehearsal-control"].retention_lock_days = 90' \
  'del(.r2_buckets["fixture-portal-journal"])'; do
  if jq "$filter" "$scratch/journal-then-control.json" | reviewed_buckets /dev/stdin; then
    printf 'FAIL: retained configuration admitted an invalid rehearsal control bucket\n' >&2
    exit 1
  fi
done

jq '.account_tokens.fictional={}' "$scratch/journal.json" >"$scratch/tampered-journal.json"
if backend_live_configuration "$scratch/journal" "$scratch/tampered-journal.json"; then
  printf '%s\n' 'FAIL: live configuration bypassed the authenticated digest' >&2
  exit 1
fi
# The migration boundary must authenticate exact captured bytes before creating
# an output. This test fails if altered or noncanonical input can reach a backend.
jq -Rsj '@base64' "$scratch/state.json" >"$scratch/state.base64"
backend_migration_state "$scratch/root" "$scratch/configuration.json" "$scratch/accepted-state.json" <"$scratch/state.base64"
cmp "$scratch/state.json" "$scratch/accepted-state.json"
for scenario in changed-state malformed whitespace existing-output; do
  target="$scratch/rejected-$scenario.json"
  case "$scenario" in
    changed-state) jq '.serial+=1' "$scratch/state.json" | jq -Rsj '@base64' >"$scratch/bad-state.base64" ;;
    malformed) printf '%s' 'invalid-encoded-state!' >"$scratch/bad-state.base64" ;;
    whitespace)
      cp "$scratch/state.base64" "$scratch/bad-state.base64"
      printf '\n' >>"$scratch/bad-state.base64"
      ;;
    existing-output)
      cp "$scratch/state.base64" "$scratch/bad-state.base64"
      printf '%s\n' preserved >"$target"
      ;;
  esac
  if backend_migration_state "$scratch/root" "$scratch/configuration.json" "$target" <"$scratch/bad-state.base64"; then
    printf 'FAIL: migration input admitted %s\n' "$scenario" >&2
    exit 1
  fi
  if [[ $scenario == existing-output ]]; then
    grep -qx preserved "$target"
  else
    [[ ! -e "$target" && ! -L "$target" ]]
  fi
done
# A green run from another source, workflow or attempt cannot authorize writes.
jq -n '{id:123456789,head_sha:("a"*40),head_branch:"main",event:"workflow_dispatch",path:".github/workflows/state-backend-proof.yaml",actor:{login:"devantler"},run_attempt:1,status:"completed",conclusion:"success"}' >"$scratch/proof-run.json"
backend_proof_run "$scratch/proof-run.json" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 123456789 987654321
for mutation in '.head_sha=("b"*40)' '.head_branch="other"' '.event="push"' '.path=".github/workflows/other.yaml"' '.status="in_progress"' '.conclusion="failure"' '.run_attempt=2' '.actor.login="other"' '.id=111111111'; do
  jq "$mutation" "$scratch/proof-run.json" >"$scratch/wrong-proof.json"
  if backend_proof_run "$scratch/wrong-proof.json" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 123456789 987654321; then
    printf '%s\n' 'FAIL: unrelated proof authorized migration' >&2
    exit 1
  fi
done
if backend_proof_run "$scratch/proof-run.json" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 123456789 123456789; then
  printf '%s\n' 'FAIL: migration authenticated itself as its prerequisite' >&2
  exit 1
fi
# gh secret set reads stdin with trailing CR/LF removed. The native capture
# ends in LF, so both original and transported inputs must retain its exact hash.
backend_configuration_input <"$scratch/configuration.json" >"$scratch/transport-original.json"
cmp "$scratch/configuration.json" "$scratch/transport-original.json"
jq -Rsj 'rtrimstr("\n")' "$scratch/configuration.json" >"$scratch/transport-trimmed.json"
backend_configuration_input <"$scratch/transport-trimmed.json" >"$scratch/transport-restored.json"
cmp "$scratch/configuration.json" "$scratch/transport-restored.json"
backend_configuration "$scratch/root" "$scratch/transport-restored.json"
printf '\n' >>"$scratch/transport-restored.json"
backend_configuration_input <"$scratch/transport-restored.json" >"$scratch/transport-extra-line.json"
if backend_configuration "$scratch/root" "$scratch/transport-extra-line.json"; then
  printf '%s\n' 'FAIL: unrelated whitespace bypassed the full digest' >&2
  exit 1
fi
jq '.account_id="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' "$scratch/configuration.json" >"$scratch/wrong-configuration.json"
if backend_configuration "$scratch/root" "$scratch/wrong-configuration.json"; then
  printf '%s\n' 'FAIL: configuration digest mismatch was accepted' >&2
  exit 1
fi
ln -s "$scratch/configuration.json" "$scratch/linked-configuration.json"
if backend_configuration "$scratch/root" "$scratch/linked-configuration.json"; then
  printf '%s\n' 'FAIL: linked configuration was accepted' >&2
  exit 1
fi
jq -n '{success:true,errors:[],result:{accessKeyId:("a"*32),secretAccessKey:("b"*64),sessionToken:"SYNTHETIC_SESSION_TOKEN"}}' >"$scratch/session.json"
backend_session "$scratch/session.json"
for scenario in missing-token duplicate-token null-token header-injection extra-result too-large; do
  case "$scenario" in
    missing-token) jq 'del(.result.sessionToken)' "$scratch/session.json" >"$scratch/bad.json" ;;
    duplicate-token)
      jq -c . "$scratch/session.json" | sed 's/"sessionToken":"SYNTHETIC_SESSION_TOKEN"/&,"sessionToken":"SYNTHETIC_SESSION_TOKEN_2"/' >"$scratch/bad.json"
      # Ordinary decoding erases the duplicate. Its result must still pass all
      # other checks, so this case tests duplicate rejection specifically.
      jq -c . "$scratch/bad.json" >"$scratch/normalized-session.json"
      backend_session "$scratch/normalized-session.json"
      ;;
    null-token) jq '.result.sessionToken=null' "$scratch/session.json" >"$scratch/bad.json" ;;
    header-injection) jq '.result.sessionToken="synthetic\r\nAuthorization: injected"' "$scratch/session.json" >"$scratch/bad.json" ;;
    extra-result) jq '.result.unreviewed="extra"' "$scratch/session.json" >"$scratch/bad.json" ;;
    too-large) jq '.result.sessionToken=("a"*6145)' "$scratch/session.json" >"$scratch/bad.json" ;;
  esac
  if backend_session "$scratch/bad.json"; then
    printf 'FAIL: session parser admitted %s\n' "$scenario" >&2
    exit 1
  fi
done
printf '%s\n' 'PASS: bounded session credentials and ambiguous/header-unsafe input refusals'
