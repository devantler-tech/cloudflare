#!/usr/bin/env bash
# Private, read-only inventory. Only authenticated ciphertext leaves scratch.
set +x
set -euo pipefail
umask 077

stop() {
  printf 'DNS_SNAPSHOT=%s\n' "$1" >&2
  exit 2
}

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/state-recovery-common.shlib
source "$script_dir/state-recovery-common.shlib"
state_dispatch_valid && [[ ${CONFIRMATION:-} == EXPORT_ENCRYPTED_DNS ]] || stop DISPATCH_REFUSED
[[ -n ${CLOUDFLARE_API_TOKEN:-} ]] || stop MISSING_CREDENTIAL
provider_token=$CLOUDFLARE_API_TOKEN
unset CLOUDFLARE_API_TOKEN
[[ ${#provider_token} -ge 20 && ${#provider_token} -le 512 && $provider_token =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || stop INVALID_CREDENTIAL_FORMAT
for tool in jq curl age; do command -v "$tool" >/dev/null 2>&1 || stop TOOLS_UNAVAILABLE; done
[[ -n ${OUTPUT_DIR:-} && $OUTPUT_DIR == /* && ! -e $OUTPUT_DIR && ! -L $OUTPUT_DIR &&
  -f ${RECIPIENT_FILE:-} && ! -L $RECIPIENT_FILE ]] || stop OUTPUT_OR_RECIPIENT_REFUSED
recipient=$(cat "$RECIPIENT_FILE")
recovery_recipient_valid "$recipient" || stop RECIPIENT_REFUSED
cmp -s "$RECIPIENT_FILE" <(printf '%s\n' "$recipient") || stop RECIPIENT_REFUSED

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# Validate the native recipient before contacting the provider.
printf 'recipient validation\n' | age -r "$recipient" -o "$scratch/probe.age" 2>/dev/null || stop RECIPIENT_REFUSED

# shellcheck source=scripts/dns-snapshot-common.shlib
source "$script_dir/dns-snapshot-common.shlib"
collect_dns_snapshot "$scratch"
unset provider_token

age -r "$recipient" -o "$scratch/snapshot.age" "$scratch/snapshot.json" 2>/dev/null || stop ENCRYPTION_FAILED
mkdir -m 700 "$OUTPUT_DIR" || stop OUTPUT_REFUSED
mv "$scratch/snapshot.age" "$OUTPUT_DIR/dns-snapshot.json.age"
printf '%s\n' 'DNS_SNAPSHOT=ENCRYPTED_COMPLETE' 'DEPLOYMENT_READINESS=UNVERIFIED'
