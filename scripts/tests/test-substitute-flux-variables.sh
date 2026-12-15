#!/usr/bin/env bash
# Checks scripts/substitute-flux-variables.sh: a variable the platform provides becomes a
# placeholder the schemas accept, anything else is refused, and the rest is unchanged.
set -euo pipefail
repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
substitute="$repo_root/scripts/substitute-flux-variables.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}
# case <expected status> <expected output, or - to ignore it> <description> <input> <names>...
case_() {
  local want_status=$1 want_output=$2 description=$3 input=$4 output status=0
  shift 4
  output=$(
    printf '%s' "$input" | bash "$substitute" "$@" 2>/dev/null
    rc=$?
    printf x
    exit "$rc"
  ) || status=$?
  output=${output%x}
  [[ $status -eq $want_status ]] || fail "$description: exit $status, want $want_status"
  [[ $want_output == - || $output == "$want_output" ]] || fail "$description: got '$output'"
}

case_ 0 $'name: cloudflare-portal-journal-bucket\nbucketName: cloudflare-portal-journal-bucket\n' \
  'every use of a provided variable becomes its placeholder' \
  $'name: ${CLOUDFLARE_PORTAL_JOURNAL_BUCKET}\nbucketName: ${CLOUDFLARE_PORTAL_JOURNAL_BUCKET}\n' \
  CLOUDFLARE_PORTAL_JOURNAL_BUCKET
case_ 0 $'kind: Zone\nname: devantler.tech\n\n' 'manifests without variables are unchanged, trailing newlines too' \
  $'kind: Zone\nname: devantler.tech\n\n' CLOUDFLARE_PORTAL_JOURNAL_BUCKET
case_ 1 - 'a variable the platform does not provide is refused' \
  $'name: ${CLOUDFLARE_OTHER_BUCKET}\n' CLOUDFLARE_PORTAL_JOURNAL_BUCKET
case_ 1 - 'a variable is refused when none is provided' $'name: ${ANY}\n'
case_ 2 - 'a name Flux would refuse is a usage error' $'name: x\n' 'NOT-A-NAME'
printf 'PASS: provided variables become placeholders, and any other variable is refused\n'
