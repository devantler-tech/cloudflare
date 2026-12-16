#!/usr/bin/env bash
set -euo pipefail
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=scripts/r2-session-common.shlib
source "$root/scripts/r2-session-common.shlib"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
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
