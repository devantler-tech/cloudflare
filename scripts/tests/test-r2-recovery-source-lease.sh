#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(CDPATH='' cd -- "${BASH_SOURCE[0]%/*}/../.." && pwd -P)
temp=$(mktemp -d)
volatile=''
trap 'rm -rf -- "$temp"; if [[ -n "$volatile" ]]; then rm -rf -- "$volatile"; fi' EXIT
broker="$root/scripts/r2-recovery-source-lease.sh"
plan="$temp/plan.json"
account=0123456789abcdef0123456789abcdef
jq -nc --arg account "$account" '
  {schema:1,endpoint:("https://"+$account+".r2.cloudflarestorage.com"),bucket:"fixture-source-recovery",
   velero_prefix:"velero-fixture/",approval_expires_utc:((now+3600|floor)|todateiso8601),
   mail_backup:"synthetic-mail",openbao_snapshot:"openbao-snapshots/openbao-20261213-100000.snap"}
' >"$plan"
scope=$(bash "$broker" render "$plan" 900)
jq -e --arg account "$account" '
  (.scope_sha256|test("^[a-f0-9]{64}$")) and .scope.account_id==$account and .scope.method=="r2-jwt-v1" and
  .scope.lease=={bucket:"fixture-source-recovery",scope:"object-read-only",ttl_seconds:900,paths:{
    prefixPaths:["openbao-unseal/","velero-fixture/kopia/private-mail/"],
    objectPaths:["openbao-snapshots/openbao-20261213-100000.snap",
      "velero-fixture/backups/synthetic-mail/velero-backup.json",
      "velero-fixture/backups/synthetic-mail/synthetic-mail-podvolumebackups.json.gz"]}}
' <<<"$scope" >/dev/null
pin=$(jq -er '.scope_sha256' <<<"$scope")
[[ $(bash "$broker" render "$plan" 300 | jq -er '.scope_sha256') != "$pin" ]]
for patch in '.bucket="platform-backups"' '.mail_backup="/other/"' '.endpoint="https://example.invalid"' \
  '.velero_prefix="velero/../"' '.openbao_snapshot="openbao-snapshots/latest.snap"'; do
  jq -c "$patch" "$plan" >"$temp/not-admitted.json"
  if bash "$broker" render "$temp/not-admitted.json" 900; then exit 1; fi
done >"$temp/render-refusals"
[[ $(grep -Fxc 'R2_RECOVERY_SOURCE=REFUSED stage=scope' "$temp/render-refusals") -eq 5 ]]

signer="$temp/unusable-signer"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$signer"
chmod 700 "$signer"
credentials='{"parent_secret_access_key":"synthetic-parent-secret","parent_access_key_id":"synthetic-parent-s3-access","kopia_password":"synthetic-source-kopia-password"}'
mint() {
  RECOVERY_R2_MINT_APPROVED="$1" bash "$broker" mint "$plan" 900 "$2" "$3" "$signer" \
    4< <(printf '%s' "$credentials")
}
refuses() {
  local stage=$1
  shift
  local result
  if result=$(mint "$@"); then exit 1; fi
  [[ "$result" == "R2_RECOVERY_SOURCE=REFUSED stage=$stage" ]]
}
refuses approval no "$pin" "$temp"
refuses approval yes "$(printf '%064d' 0)" "$temp"
approved_plan=$plan
plan="$temp/expired.json"
jq -c '.approval_expires_utc=((now-1|floor)|todateiso8601)' "$approved_plan" >"$plan"
expired_pin=$(bash "$broker" render "$plan" 900 | jq -er '.scope_sha256')
refuses approval yes "$expired_pin" "$temp"
plan=$approved_plan
refuses volatile_storage yes "$pin" "$temp"
signer="$temp/missing"
refuses signer yes "$pin" "$temp"

if [[ ! -d /dev/shm || $(stat -f -c '%T' /dev/shm) != tmpfs ]] ||
  ! awk 'NR > 1 {exit 1} END {if (NR == 0) exit 1}' /proc/swaps ||
  ! IFS= read -r core_pattern </proc/sys/kernel/core_pattern || [[ "$core_pattern" == '|'* ]]; then
  printf '%s\n' 'Cloudflare source scope and refusal checks passed. Private mint fixture requires safe Linux tmpfs.'
  exit
fi
signer=${R2_SOURCE_LEASE_TEST_SIGNER:-"$temp/r2-source-lease-sign"}
if [[ ! -v R2_SOURCE_LEASE_TEST_SIGNER ]]; then
  GOWORK=off GOFLAGS='' GOTOOLCHAIN=local CGO_ENABLED=0 go build -trimpath -o "$signer" "$root/scripts/r2-source-lease-sign/main.go"
fi
volatile=$(mktemp -d /dev/shm/test-r2-source-lease.XXXXXXXX)
now=$(date -u +%s)
[[ $(mint yes "$pin" "$volatile") == R2_RECOVERY_SOURCE=LEASE_READY ]]
handoff="$volatile/r2-source-lease.json"
[[ $(stat -c '%a:%h' "$handoff") == 600:1 ]]
jq -e --argjson now "$now" '
  keys==["access_key_id","expires_utc","kopia_password","secret_access_key","session_token"] and
  .access_key_id=="synthetic-parent-s3-access" and .kopia_password=="synthetic-source-kopia-password" and
  (.secret_access_key|test("^[a-f0-9]{64}$")) and (.session_token|@base64d|startswith("jwt/")) and
  (.expires_utc|fromdateiso8601|.>=$now+900 and .<=($now+925))
' "$handoff" >/dev/null
refuses volatile_storage yes "$pin" "$volatile"
rm -- "$handoff"
credentials=$(jq -c 'del(.parent_secret_access_key)' <<<"$credentials")
refuses parent_credential yes "$pin" "$volatile"
[[ -z $(find "$volatile" -mindepth 1 -print -quit) ]]
printf '%s\n' 'Cloudflare source delegation bound the exact reads and handed temporary credentials only to private tmpfs.'
