#!/usr/bin/env bash
# Verify the two fixed discovery paths as anyone on the internet would. Some callers hold the
# API token for other commands in the same step, so drop it before anything else runs.
set -euo pipefail
unset CLOUDFLARE_API_TOKEN

refuse() {
  printf 'Witness discovery public check refused: %s\n' "$1" >&2
  exit 1
}

mode=${1:-}
issuer=${2:-}
[[ $issuer =~ ^https://pub-[0-9a-f]{32}\.r2\.dev$ ]] || refuse "invalid issuer"
case $mode in
  published)
    [[ $# == 4 ]] || refuse "published checks require both expected documents"
    for file in "$3" "$4"; do
      [[ -f $file && -s $file && ! -L $file ]] || refuse "missing expected document"
      [[ $(wc -c <"$file") -le 32768 ]] || refuse "oversized expected document"
    done
    ;;
  retired | closed) [[ $# == 2 ]] || refuse "$mode checks only need the issuer" ;;
  *) refuse "invalid check mode" ;;
esac

umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

check_path() {
  local key=$1 expected=$2 receipt status mime
  local response="$scratch/response"
  rm -f -- "$response"
  receipt=$(curl --disable --proto '=https' --noproxy '*' --max-redirs 0 \
    --connect-timeout 8 --max-time 20 --max-filesize 32768 --silent --show-error \
    --request GET --output "$response" --write-out '%{http_code} %{content_type}' \
    --url "$issuer/$key" 2>/dev/null) || refuse "HTTPS response unavailable for $key"

  status=${receipt%% *}
  if [[ $mode != published ]]; then
    case $mode:$status in
      retired:403 | retired:404 | retired:410) return 0 ;;
      # An r2.dev address whose public access is off answers 401. During a trial the address
      # is on, so there 401 proves nothing. Afterwards only 401 does: an open address of an
      # empty bucket answers 404.
      closed:401) return 0 ;;
      *) refuse "could not confirm public removal for $key" ;;
    esac
  fi

  mime=${receipt#* }
  mime=$(printf '%s' "${mime%%;*}" | tr '[:upper:]' '[:lower:]')
  [[ $status == 200 && $mime == application/json ]] || refuse "expected HTTP 200 JSON for $key"
  cmp -s -- "$expected" "$response" || refuse "unexpected public bytes for $key"
}

check_path .well-known/openid-configuration "${3:-}"
check_path keys "${4:-}"
printf 'WITNESS_DISCOVERY_PUBLIC=%s\n' "$mode"
