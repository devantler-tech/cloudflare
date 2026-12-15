#!/usr/bin/env bash
# Read the approved R2 scopes on a protected runner and return only an encrypted receipt.
set +x
set -euo pipefail
umask 077
provider_token=${CLOUDFLARE_API_TOKEN:-}
journal_bucket=${CLOUDFLARE_PORTAL_JOURNAL_BUCKET:-}
unset CLOUDFLARE_API_TOKEN CLOUDFLARE_PORTAL_JOURNAL_BUCKET

fail() {
  printf 'PORTAL_REHEARSAL_SCOPES=UNVERIFIED stage=%s\n' "$1" >&2
  exit 2
}

# shellcheck source=scripts/portal-rehearsal-session-common.shlib
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/portal-rehearsal-session-common.shlib"

[[ $# == 0 && ${GITHUB_EVENT_NAME:-} == workflow_dispatch && ${GITHUB_REF:-} == refs/heads/main &&
  ${GITHUB_REF_PROTECTED:-} == true && ${GITHUB_REPOSITORY:-} == devantler-tech/cloudflare &&
  ${GITHUB_RUN_ATTEMPT:-} == 1 && ${RUNNER_ENVIRONMENT:-} == github-hosted &&
  ${GITHUB_WORKFLOW_REF:-} == devantler-tech/cloudflare/.github/workflows/verify-portal-rehearsal-scopes.yaml@refs/heads/main &&
  ${GITHUB_ACTOR:-} == devantler && ${GITHUB_ACTOR_ID:-} == 26203420 &&
  ${GITHUB_RUN_ID:-} =~ ^[1-9][0-9]{6,15}$ && ${GITHUB_SHA:-} =~ ^[a-f0-9]{40}$ &&
  ${EXPECTED_HEAD:-} == "$GITHUB_SHA" && ${CONFIRMATION:-} == VERIFY_PORTAL_REHEARSAL_SCOPES ]] ||
  fail dispatch

if ! [[ -f ${GITHUB_EVENT_PATH:-} && ! -L $GITHUB_EVENT_PATH && $(wc -c <"$GITHUB_EVENT_PATH") -le 1048576 ]] ||
  ! state_unique_json "$GITHUB_EVENT_PATH" ||
  ! jq -e --arg recipient "${RECEIPT_RECIPIENT:-}" --arg head "$EXPECTED_HEAD" '
    .sender.login=="devantler" and .sender.id==26203420 and .sender.type=="User" and
    .repository.full_name=="devantler-tech/cloudflare" and .inputs.expected_head==$head and
    .inputs.confirmation=="VERIFY_PORTAL_REHEARSAL_SCOPES" and .inputs.receipt_recipient==$recipient
  ' "$GITHUB_EVENT_PATH" >/dev/null 2>&1; then
  fail dispatch
fi

[[ $(git rev-parse HEAD) == "$GITHUB_SHA" && ${RUNNER_TEMP:-} == /* &&
  -d $RUNNER_TEMP && ! -L $RUNNER_TEMP ]] || fail source
output="$RUNNER_TEMP/portal-rehearsal-scopes.age"
[[ ! -e $output && ! -L $output ]] || fail receipt-output
recovery_recipient_valid "${RECEIPT_RECIPIENT:-}" || fail recipient
rehearsal_provider_configuration_valid "$provider_token" "$journal_bucket" || fail provider-configuration

unset CURL_HOME CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR
scratch=$(mktemp -d "$RUNNER_TEMP/portal-rehearsal-scope.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 2' HUP INT TERM
printf 'receipt recipient check\n' | age -r "$RECEIPT_RECIPIENT" -o "$scratch/recipient.age" 2>/dev/null || fail recipient

account=$(rehearsal_provider_account "$provider_token" "$scratch") || fail account
rehearsal_verify_journal_bucket "$provider_token" "$account" "$journal_bucket" "$scratch" || fail journal
rehearsal_verify_control_bucket "$provider_token" "$account" "$scratch" || fail control
unset provider_token

journal_scope=$(rehearsal_scope_digest "$account" "$journal_bucket") || fail scope
control_scope=$(rehearsal_scope_digest "$account" "$rehearsal_control_bucket") || fail scope
[[ $journal_scope =~ ^[a-f0-9]{64}$ && $control_scope =~ ^[a-f0-9]{64}$ && $journal_scope != "$control_scope" ]] || fail scope

jq -nc --arg run "$GITHUB_RUN_ID" --arg head "$GITHUB_SHA" --arg journal "$journal_scope" --arg control "$control_scope" '
  {schemaVersion:1,kind:"portal-rehearsal-scope-receipt",run:$run,head:$head,
    journalScopeSha256:$journal,controlScopeSha256:$control}
' | age -r "$RECEIPT_RECIPIENT" -o "$scratch/scopes.age" 2>/dev/null || fail receipt-encryption
[[ -s $scratch/scopes.age ]] || fail receipt-output
mv "$scratch/scopes.age" "$output" || fail receipt-output
printf '%s\n' 'PORTAL_REHEARSAL_SCOPES=VERIFIED'
