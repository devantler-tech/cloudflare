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
  3:render | 6:mint) ;;
  *) refuse ;;
esac
[[ -f "$2" && ! -L "$2" && -s "$2" && $(wc -c <"$2") -le 4096 &&
"$3" =~ ^[1-9][0-9]{0,5}$ ]] || refuse
ttl=$3
((ttl <= 604800)) || refuse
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
  {method:"r2-jwt-v1",account_id:$account,approval_expires_utc,lease:{
     bucket,scope:"object-read-only",ttl_seconds:$ttl,paths:{
       prefixPaths:["openbao-unseal/",(.velero_prefix+"kopia/private-mail/")],
       objectPaths:[.openbao_snapshot,($velero+"velero-backup.json"),($velero+.mail_backup+"-podvolumebackups.json.gz")]}}}
' "$2") || refuse
pin=$(printf '%s' "$scope" | sha256sum) || refuse
pin=${pin%% *}
if [[ "$1" == render ]]; then
  jq -ncS --arg digest "$pin" --argjson scope "$scope" '{scope_sha256:$digest,scope:$scope}' >&3
  exit
fi

stage=approval
[[ ${RECOVERY_R2_MINT_APPROVED:-no} == yes && "$4" == "$pin" ]] || refuse
approval_end=$(jq -er '.approval_expires_utc|fromdateiso8601' <<<"$scope") || refuse
(($(date -u +%s) + ttl <= approval_end)) || refuse

stage=signer
signer=$6
[[ "$signer" == /* && -f "$signer" && ! -L "$signer" && -x "$signer" ]] || refuse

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
  length==1 and (.[0] | keys==["kopia_password","parent_access_key_id","parent_secret_access_key"] and
    (.parent_secret_access_key|token(16)) and (.parent_access_key_id|token(8)) and
    (.kopia_password|type=="string" and length>=8 and length<=8192 and (explode|all(.>=33 and .!=127))))
' "$work/parent.json" >/dev/null || refuse

stage=signer
jq -cej --slurpfile parent "$work/parent.json" '. + {parent:$parent[0]}' <<<"$scope" 3>&- |
  "$signer" 3>&- >"$work/handoff.json" || refuse
stage=handoff
now=$(date -u +%s) || refuse
jq -e --argjson now "$now" --argjson deadline "$approval_end" \
  '.expires_utc|fromdateiso8601|.>$now and .<=$deadline' "$work/handoff.json" >/dev/null || refuse
ln -T -- "$work/handoff.json" "$handoff" || refuse
printf '%s\n' R2_RECOVERY_SOURCE=LEASE_READY >&3
