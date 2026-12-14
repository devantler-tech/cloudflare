#!/usr/bin/env bash
# Check the retained package's public bindings and digest without a private key.
# Actual authenticated decryption remains a separate operator recovery proof.
set +x
set -euo pipefail
fail() {
  printf 'CLOUDFLARE_RECOVERY_PACKAGE=UNVERIFIED stage=%s\n' "$1" >&2
  exit 2
}
[[ $# == 1 ]] || fail arguments
root=$1
[[ -d "$root/recovery" && ! -L "$root/recovery" && -d "$root/.github" && ! -L "$root/.github" ]] || fail directory
shopt -s dotglob nullglob
files=("$root/recovery/"*)
expected_files=2
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/state-recovery-common.shlib
source "$script_dir/state-recovery-common.shlib"
if [[ -e "$root/recovery/state" || -L "$root/recovery/state" ]]; then
  expected_files=$((expected_files + 1))
  bash "$script_dir/check-state-recovery-package.sh" "$root" "$root/recovery/state" >/dev/null 2>&1 || fail state-package
fi
if [[ -e "$root/recovery/backend-source" || -L "$root/recovery/backend-source" ]]; then
  expected_files=$((expected_files + 1))
  bash "$script_dir/check-state-recovery-package.sh" "$root" "$root/recovery/backend-source" >/dev/null 2>&1 || fail backend-package
fi
[[ ${#files[@]} == "$expected_files" ]] || fail inventory
manifest="$root/recovery/manifest.json"
ciphertext="$root/recovery/dns-snapshot.json.age"
recipient_file="$root/.github/dns-recovery-recipient.txt"
for file in "$manifest" "$ciphertext" "$recipient_file"; do
  [[ -f "$file" && ! -L "$file" ]] || fail file
done
[[ $(wc -l <"$recipient_file") -eq 1 ]] || fail recipient
IFS= read -r recipient <"$recipient_file" || fail recipient
recovery_recipient_valid "$recipient" || fail recipient
cmp -s "$recipient_file" <(printf '%s\n' "$recipient") || fail recipient
[[ $(wc -c <"$manifest") -le 4096 ]] || fail manifest-size
# Streaming retains duplicate keys that an ordinary JSON object decoder loses.
jq --stream -s -e '
  [.[] | select(length == 2) | .[0]] as $paths |
  ($paths | length) == 7 and ($paths | unique | length) == 7 and
  all($paths[]; length == 1)
' "$manifest" >/dev/null 2>&1 || fail manifest-keys
jq -s -e --arg recipient "$recipient" '
  length == 1 and (.[0] |
    keys == ["capturedAt","ciphertextSha256","kind","recipient","schemaVersion","sourceCommit","sourceRun"] and
    .schemaVersion == 1 and .kind == "cloudflare-dns-recovery" and
    .recipient == $recipient and
    (.capturedAt | type == "string") and
    (.capturedAt | fromdateiso8601 | todateiso8601) == .capturedAt and
    (.sourceCommit | type == "string" and test("^[0-9a-f]{40}$")) and
    (.sourceRun | type == "number") and .sourceRun > 0 and
    .sourceRun < 9007199254740992 and .sourceRun == (.sourceRun | floor) and
    (.ciphertextSha256 | type == "string" and test("^[0-9a-f]{64}$")))
' "$manifest" >/dev/null 2>&1 || fail manifest
size=$(wc -c <"$ciphertext")
[[ "$size" -ge 200 && "$size" -le 33554432 ]] || fail ciphertext-size
recovery_cipher_header_valid "$ciphertext" "$size" "$recipient" || fail ciphertext-format
digest=$(shasum -a 256 "$ciphertext") || fail checksum
expected=$(jq -er .ciphertextSha256 "$manifest") || fail checksum
[[ "${digest%% *}" == "$expected" ]] || fail checksum
printf '%s\n' 'CLOUDFLARE_RECOVERY_PACKAGE=CHECKED format=age_v1 checksum=match'
