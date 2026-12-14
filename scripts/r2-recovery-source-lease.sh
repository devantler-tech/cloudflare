#!/usr/bin/env bash
# Render a reviewable source scope or mint one short-lived lease for the private collector.
set +x
set -Eeuo pipefail
umask 077
export LC_ALL=C
exec 3>&1 2>/dev/null
stage=scope
refuse() {
  printf 'R2_RECOVERY_SOURCE=REFUSED stage=%s\n' "$stage" >&3
  exit 1
}
trap refuse ERR
case "$#:${1:-}" in
  3:render | 5:mint) ;;
  *) refuse ;;
esac
[[ -f "$2" && ! -L "$2" && -s "$2" && $(wc -c <"$2") -le 4096 &&
"$3" =~ ^[1-9][0-9]{0,5}$ ]] || refuse
ttl=$3
((ttl <= 604800)) || refuse
provider_timeout=25
scope=$(jq -cejS -s --argjson ttl "$ttl" '
  def matches($pattern): type=="string" and test($pattern);
  select(length==1) | .[0] |
  select(.schema==1 and (.bucket|matches("\\A[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\\z") and .!="platform-backups")
    and (.velero_prefix|matches("\\A([a-z0-9][a-z0-9._-]*/){1,6}\\z") and length<=192)
    and (.mail_backup|matches("\\A[a-z0-9][a-z0-9-]{0,62}\\z"))
    and (.openbao_snapshot|matches("\\A(?:openbao-snapshots/openbao-[0-9]{8}-[0-9]{6}\\.snap)\\z"))
    and (.approval_expires_utc | matches("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z")
      and (fromdateiso8601|type=="number"))) |
  (.endpoint | capture("\\Ahttps://(?<account>[a-f0-9]{32})\\.r2\\.cloudflarestorage\\.com\\z").account) as $account |
  (.velero_prefix+"backups/"+.mail_backup+"/") as $velero |
  {account_id:$account,approval_expires_utc,request:{
     bucket,permission:"object-read-only",ttlSeconds:$ttl,
     prefixes:["openbao-unseal/",(.velero_prefix+"kopia/private-mail/")],
     objects:[.openbao_snapshot,($velero+"velero-backup.json"),($velero+.mail_backup+"-podvolumebackups.json.gz")]}}
' "$2") || refuse
pin=$(printf '%s' "$scope" | sha256sum) || refuse
pin=${pin%% *}
if [[ "$1" == render ]]; then
  jq -ncS --arg digest "$pin" --argjson scope "$scope" '{scope_sha256:$digest,scope:$scope}' >&3
  exit
fi

stage=approval
[[ ${RECOVERY_R2_MINT_APPROVED:-no} == yes && "$4" == "$pin" ]] || refuse
account=$(jq -er '.account_id' <<<"$scope") || refuse
approval_end=$(jq -er '.approval_expires_utc|fromdateiso8601' <<<"$scope") || refuse
# Allow for the entire provider call and round up the subsecond clock reading.
(($(date -u +%s) + provider_timeout + ttl + 1 <= approval_end)) || refuse

stage=volatile_storage
volatile=$5
handoff="$volatile/r2-source-lease.json"
[[ "$volatile" == /* && -d "$volatile" && ! -L "$volatile" && -O "$volatile" &&
  $(stat -c '%a' "$volatile") == 700 && $(stat -f -c '%T' "$volatile") == tmpfs &&
  ! -e "$handoff" && ! -L "$handoff" ]] || refuse
awk 'NR > 1 {exit 1} END {if (NR == 0) exit 1}' /proc/swaps || refuse
IFS= read -r core_pattern </proc/sys/kernel/core_pattern || refuse
[[ "$core_pattern" != '|'* ]] || refuse
ulimit -c 0 || refuse
work=$(mktemp -d "$volatile/.r2-source.XXXXXXXX") || refuse
trap 'rm -rf -- "$work"' EXIT

stage=parent_credential
timeout 5s head -c 16385 <&4 >"$work/parent.json" || refuse
exec 4<&-
[[ -s "$work/parent.json" && $(wc -c <"$work/parent.json") -le 16384 ]] || refuse
jq -es '
  def token($min): type=="string" and length>=$min and length<=512 and test("\\A[A-Za-z0-9._=-]+\\z");
  length==1 and (.[0] | keys==["api_token","kopia_password","parent_access_key_id"] and
    (.api_token|token(16)) and (.parent_access_key_id|token(8)) and
    (.kopia_password|type=="string" and length>=8 and length<=8192 and (explode|all(.>=33 and .!=127))))
' "$work/parent.json" >/dev/null || refuse
jq -er '"header = \"Authorization: Bearer "+.api_token+"\""' "$work/parent.json" >"$work/http.conf" || refuse
jq -cej --slurpfile parent "$work/parent.json" '.request + {parentAccessKeyId:$parent[0].parent_access_key_id}' \
  <<<"$scope" >"$work/request.json" || refuse

stage=approval
requested_at=$(date -u +%s) || refuse
((requested_at + provider_timeout + ttl + 1 <= approval_end)) || refuse
stage=provider
unset CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR SSLKEYLOGFILE QLOGDIR
status=$(curl --disable --config "$work/http.conf" --silent --fail --noproxy '*' --proto '=https' \
  --connect-timeout 8 --max-time "$provider_timeout" --max-filesize 32768 --header 'Content-Type: application/json' \
  --data-binary "@$work/request.json" --output "$work/response.json" --write-out '%{http_code}' \
  "https://api.cloudflare.com/client/v4/accounts/$account/r2/temp-access-credentials" </dev/null 3>&-) || refuse
[[ "$status" == 200 && -s "$work/response.json" && $(wc -c <"$work/response.json") -le 32768 ]] || refuse
received_at=$(date -u +%s) || refuse
# R2 starts the lifetime at issuance. Use receipt as a bound for provider expiry
# and request start as the conservative deadline handed to the collector.
lease_end=$((requested_at + ttl))
((received_at >= requested_at && received_at + ttl + 1 <= approval_end && received_at < lease_end)) || refuse
jq -cejS -s --slurpfile parent "$work/parent.json" --argjson expiry "$lease_end" '
  def credential: type=="string" and length>=8 and length<=8192 and (explode|all(.>=33 and .!=127));
  select(length==1) | .[0] | select(.success==true and .errors==[]) | .result |
  select(all(.accessKeyId,.secretAccessKey,.sessionToken; credential)) |
  {access_key_id:.accessKeyId,secret_access_key:.secretAccessKey,session_token:.sessionToken,
   expires_utc:($expiry|todateiso8601),kopia_password:$parent[0].kopia_password}
' "$work/response.json" >"$work/handoff.json" || refuse
stage=handoff
ln -T -- "$work/handoff.json" "$handoff" || refuse
printf '%s\n' R2_RECOVERY_SOURCE=LEASE_READY >&3
