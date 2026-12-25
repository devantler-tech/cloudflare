#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
issuer=https://pub-0123456789abcdef0123456789abcdef.r2.dev
mkdir "$scratch/bin"
printf '{"issuer":"%s","jwks_uri":"%s/keys"}\n' "$issuer" "$issuer" >"$scratch/discovery.json"
printf '%s\n' '{"keys":[{"kty":"RSA","kid":"fixture","e":"AQAB","n":"AQID"}]}' >"$scratch/jwks.json"

cat >"$scratch/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
[[ -z ${CLOUDFLARE_API_TOKEN+x} ]] || exit 87
[[ $1 == --disable ]]
output= url= transfer=
while (( $# )); do
  case $1 in
    --disable|--silent|--show-error) shift ;;
    --proto) [[ $2 == =https ]]; shift 2 ;;
    --noproxy) [[ $2 == '*' ]]; shift 2 ;;
    --max-redirs) [[ $2 == 0 ]]; shift 2 ;;
    --connect-timeout|--max-time|--max-filesize) [[ $2 =~ ^[0-9]+$ ]]; shift 2 ;;
    --request) [[ $2 == GET ]]; shift 2 ;;
    --output) output=$2; shift 2 ;;
    --write-out) transfer=$2; shift 2 ;;
    --url) url=$2; shift 2 ;;
    *) exit 88 ;;
  esac
done
[[ -n $output && $transfer == '%{http_code} %{content_type}' ]]
case $url in
  "$FIXTURE_ISSUER/.well-known/openid-configuration") file=discovery.json ;;
  "$FIXTURE_ISSUER/keys") file=jwks.json ;;
  *) exit 89 ;;
esac
printf '%s\n' "$file" >> "$FIXTURE_DIR/requests"
case $FIXTURE_MODE in
  published)
    cp "$FIXTURE_DIR/$file" "$output"
    printf '200 Application/JSON; charset=UTF-8' ;;
  wrong-body) printf '{}\n' > "$output"; printf '200 application/json' ;;
  wrong-mime) cp "$FIXTURE_DIR/$file" "$output"; printf '200 application/octet-stream' ;;
  redirect) printf '302 text/html' ;;
  retired)
    case $file in
      discovery.json) printf '404 text/plain' ;;
      jwks.json) printf '403 text/html' ;;
    esac ;;
  closed) printf "401 text/html" ;;
  # What an open address of an empty bucket answers.
  open-empty) printf '404 text/plain' ;;
  all-403) printf '403 text/html' ;;
  all-410) printf '410 text/html' ;;
  one-still-public)
    case $file in
      discovery.json) printf '404 text/plain' ;;
      jwks.json) printf '200 application/json' ;;
    esac ;;
  half-closed)
    case $file in
      discovery.json) printf '401 text/html' ;;
      jwks.json) printf '200 application/json' ;;
    esac ;;
  status-*) printf '%s text/html' "${FIXTURE_MODE#status-}" ;;
  network) exit 28 ;;
  *) exit 90 ;;
esac
CURL
chmod +x "$scratch/bin/curl"

probe() {
  local scenario=$1
  shift
  : >"$scratch/requests"
  CLOUDFLARE_API_TOKEN=fixture-token FIXTURE_MODE=$scenario FIXTURE_DIR=$scratch FIXTURE_ISSUER=$issuer PATH="$scratch/bin:$PATH" \
    bash "$root/scripts/check-witness-discovery-public.sh" "$@" >"$scratch/out" 2>"$scratch/error"
}

reject() {
  if probe "$@"; then
    printf 'Unexpected witness endpoint success: %s\n' "$1" >&2
    exit 1
  fi
}

requested_both() {
  [[ $(cat "$scratch/requests") == $'discovery.json\njwks.json' ]]
}

probe published published "$issuer" "$scratch/discovery.json" "$scratch/jwks.json"
requested_both
probe retired retired "$issuer"
requested_both
probe closed closed "$issuer"
requested_both
reject retired closed "$issuer"
probe open-empty retired "$issuer"
reject open-empty closed "$issuer"
probe all-403 retired "$issuer"
reject all-403 closed "$issuer"
reject all-410 closed "$issuer"
reject redirect closed "$issuer"
reject network closed "$issuer"
reject closed retired "$issuer"
reject half-closed closed "$issuer"
requested_both
for unclear in 200 204 301 400 405 429 500 502 503; do
  reject "status-$unclear" closed "$issuer"
  reject "status-$unclear" retired "$issuer"
done
reject wrong-body published "$issuer" "$scratch/discovery.json" "$scratch/jwks.json"
reject wrong-mime published "$issuer" "$scratch/discovery.json" "$scratch/jwks.json"
reject redirect published "$issuer" "$scratch/discovery.json" "$scratch/jwks.json"
reject one-still-public retired "$issuer"
requested_both
reject network retired "$issuer"
reject published published "$issuer.example.invalid" "$scratch/discovery.json" "$scratch/jwks.json"
[[ ! -s $scratch/requests ]]
reject published published "$issuer" "$scratch/discovery.json" "$scratch/missing.json"
[[ ! -s $scratch/requests ]]
printf '%s\n' 'PASS: exact public JSON bytes, both retired paths, the closed address and network/outage refusals'
