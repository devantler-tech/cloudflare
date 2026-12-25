#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
issuer=https://pub-0123456789abcdef0123456789abcdef.r2.dev
mkdir "$scratch/bin"
jq -cn --arg issuer "$issuer" --slurpfile keys "$root/scripts/tests/fixtures/witness-public-keys.json" '
  {discovery:{issuer:$issuer,jwks_uri:($issuer+"/keys"),authorization_endpoint:"",
    response_types_supported:["id_token"],subject_types_supported:["public"],
    id_token_signing_alg_values_supported:["RS256","ES256","ES384"]},
   jwks:{keys:[$keys[0][0]]}}' >"$scratch/valid.json"

cat >"$scratch/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == --disable && $2 == --config && $3 == - ]]
config=$(cat)
shift 3
[[ -z ${CLOUDFLARE_API_TOKEN+x} ]]
declare -a headers=() query=()
method= url= output= body= dump=
while (( $# )); do
  case $1 in
    --proto) [[ $2 == '=https' ]]; shift 2 ;;
    --noproxy) [[ $2 == '*' ]]; shift 2 ;;
    --max-redirs) [[ $2 == 0 ]]; shift 2 ;;
    --connect-timeout|--max-time|--max-filesize|--write-out) shift 2 ;;
    --data-urlencode) query+=("$2"); shift 2 ;;
    --get) method=GET; shift ;;
    --silent|--fail) shift ;;
    --aws-sigv4) [[ $2 == aws:amz:auto:s3 ]]; shift 2 ;;
    --request) method=$2; shift 2 ;;
    --head) method=HEAD; shift ;;
    --url) url=$2; shift 2 ;;
    --output) output=$2; shift 2 ;;
    --dump-header) dump=$2; shift 2 ;;
    --data-binary) [[ $2 == @* ]]; body=${2#@}; shift 2 ;;
    --header) headers+=("$2"); shift 2 ;;
    *) exit 88 ;;
  esac
done
case $url in
  'https://api.cloudflare.com/client/v4/zones?name=devantler.tech&per_page=50')
    [[ $method == GET && $config == 'header = "Authorization: Bearer fixture-cloudflare-api-token"' ]]
    name=devantler.tech
    [[ $FIXTURE_MODE != wrong-zone ]] || name=example.invalid
    jq -cn --arg name "$name" --arg account "$FIXTURE_ACCOUNT" '{success:true,errors:[],
      result_info:{total_count:1,total_pages:1},result:[{name:$name,status:"active",account:{id:$account}}]}' > "$output"
    exit ;;
  "https://api.cloudflare.com/client/v4/accounts/$FIXTURE_ACCOUNT/tokens/verify")
    [[ $method == GET && $config == 'header = "Authorization: Bearer fixture-cloudflare-api-token"' ]]
    status=active
    [[ $FIXTURE_MODE != expired-token ]] || status=expired
    jq -cn --arg id "$FIXTURE_PARENT" --arg status "$status" '{success:true,errors:[],result:{id:$id,status:$status}}' > "$output"
    exit ;;
esac
if [[ $url == "https://api.cloudflare.com/client/v4/accounts/$FIXTURE_ACCOUNT/r2/temp-access-credentials" ]]; then
  [[ $method == POST && $config == 'header = "Authorization: Bearer fixture-cloudflare-api-token"' ]]
  jq -e --arg mode "$FIXTURE_MODE" --arg parent "$FIXTURE_PARENT" '
    .bucket=="world-at-ruin-witness-discovery" and .parentAccessKeyId==$parent and .ttlSeconds==900
    and (if $mode=="empty" or $mode=="empty-500" or $mode=="occupied" or $mode=="truncated" or $mode=="incomplete" or
             $mode=="staged" or $mode=="extra" then
      keys==["bucket","parentAccessKeyId","permission","ttlSeconds"] and .permission=="object-read-only"
    else
      keys==["bucket","objects","parentAccessKeyId","permission","ttlSeconds"]
      and .objects==[".well-known/openid-configuration","keys"]
      and .permission==(if $mode=="verified" or $mode=="wrong-bytes" or $mode=="wrong-mime" then "object-read-only"
        else "object-read-write" end)
    end)
  ' "$body" >/dev/null
  printf 'issue\n' >> "$FIXTURE_DIR/requests"
  jq -cn '{success:true,result:{accessKeyId:("b"*32),secretAccessKey:("c"*64),sessionToken:("d"*32)}}' > "$output"
  exit
fi
[[ $config == *'header = "x-amz-security-token: dddddddddddddddddddddddddddddddd"'* ]]
base="https://$FIXTURE_ACCOUNT.r2.cloudflarestorage.com/world-at-ruin-witness-discovery"
if [[ $url == "$base" ]]; then
  [[ $method == GET ]]
  case $FIXTURE_MODE in
    staged|extra) [[ ${query[*]} == 'list-type=2 prefix= max-keys=3' ]] ;;
    *) [[ ${query[*]} == 'list-type=2 prefix= max-keys=1' ]] ;;
  esac
  printf 'GET bucket\n' >> "$FIXTURE_DIR/requests"
  case $FIXTURE_MODE in
    empty | empty-500) result='<KeyCount>0</KeyCount><IsTruncated>false</IsTruncated>' ;;
    occupied) result='<KeyCount>1</KeyCount><IsTruncated>false</IsTruncated><Contents><Key>foreign.json</Key></Contents>' ;;
    truncated) result='<KeyCount>0</KeyCount><IsTruncated>true</IsTruncated><NextContinuationToken>next</NextContinuationToken>' ;;
    incomplete) result='<KeyCount>1</KeyCount><IsTruncated>false</IsTruncated>' ;;
    staged) result='<KeyCount>2</KeyCount><IsTruncated>false</IsTruncated><Contents><Key>.well-known/openid-configuration</Key></Contents><Contents><Key>keys</Key></Contents>' ;;
    extra) result='<KeyCount>3</KeyCount><IsTruncated>false</IsTruncated><Contents><Key>.well-known/openid-configuration</Key></Contents><Contents><Key>extra</Key></Contents><Contents><Key>keys</Key></Contents>' ;;
    *) exit 91 ;;
  esac
  printf '<ListBucketResult><Name>world-at-ruin-witness-discovery</Name><Prefix></Prefix>%s</ListBucketResult>\n' "$result" > "$output"
  if [[ $FIXTURE_MODE == empty-500 ]]; then printf 500; else printf 200; fi
  exit
fi
case $url in
  "$base/.well-known/openid-configuration") key=discovery; field=discovery ;;
  "$base/keys") key=jwks; field=jwks ;;
  *) exit 89 ;;
esac
printf '%s %s\n' "$method" "$key" >> "$FIXTURE_DIR/requests"
case $method in
  GET)
    if [[ $FIXTURE_MODE == wrong-bytes && $key == jwks ]]; then
      printf '{}\n' > "$output"
    else
      jq -c --arg field "$field" '.[$field]' "$FIXTURE_DIR/valid.json" > "$output"
    fi
    mime=application/json
    if [[ $FIXTURE_MODE == wrong-mime ]]; then mime=text/plain; fi
    printf 'Content-Type: %s\r\nCache-Control: no-store, max-age=0\r\nX-Amz-Meta-Witness-Run: 7654321.1\r\n' "$mime" > "$dump"
    printf 200 ;;
  PUT)
    [[ ${headers[0]} == 'Content-Type: application/json' &&
       ${headers[1]} == 'Cache-Control: no-store, max-age=0' &&
       ${headers[2]} == 'If-None-Match: *' &&
       ${headers[3]} == 'x-amz-meta-witness-run: 7654321.1' ]]
    cmp -s "$body" <(jq -c --arg field "$field" '.[$field]' "$FIXTURE_DIR/valid.json")
    if [[ $FIXTURE_MODE == collision && $key == discovery ]]; then printf 412; else printf 200; fi ;;
  HEAD)
    if [[ $FIXTURE_MODE == absent && $key == jwks ]]; then printf 404; exit; fi
    # Only 404 means that the document is gone.
    if [[ $FIXTURE_MODE == unclear-$key-* ]]; then
      status=${FIXTURE_MODE##*-}
      [[ $status != network ]] || exit 28
      printf 'X-Amz-Meta-Witness-Run: 7654321.1\r\n' > "$dump"
      printf '%s' "$status"
      exit
    fi
    if [[ $FIXTURE_MODE == foreign && $key == discovery ]]; then
      printf 'X-Amz-Meta-Witness-Run: 7654321.1 foreign\r\n' > "$dump"
    else
      printf 'X-Amz-Meta-Witness-Run: 7654321.1\r\n' > "$dump"
    fi
    printf 200 ;;
  DELETE) if [[ $FIXTURE_MODE == undeleted-* ]]; then printf '%s' "${FIXTURE_MODE#undeleted-}"; else printf 204; fi ;;
  *) exit 90 ;;
esac
CURL
chmod +x "$scratch/bin/curl"

run() {
  local scenario=$1
  shift
  : >"$scratch/requests"
  local account=11111111111111111111111111111111 parent=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  FIXTURE_MODE=$scenario FIXTURE_DIR=$scratch FIXTURE_ACCOUNT=$account FIXTURE_PARENT=$parent \
    CLOUDFLARE_API_TOKEN="${FIXTURE_TOKEN:-fixture-cloudflare-api-token}" WITNESS_RUN_STAMP=7654321.1 \
    PATH="$scratch/bin:$PATH" bash "$root/scripts/witness-discovery-object-store.sh" "$@" >"$scratch/out" 2>"$scratch/error"
}

run upload upload "$issuer" "$scratch/valid.json" || {
  cat "$scratch/error" >&2
  exit 1
}
[[ $(cat "$scratch/requests") == $'issue\nPUT discovery\nPUT jwks' ]]
run owned cleanup || {
  cat "$scratch/error" >&2
  exit 1
}
[[ $(cat "$scratch/requests") == $'issue\nHEAD discovery\nDELETE discovery\nHEAD jwks\nDELETE jwks' ]]
run absent cleanup || {
  cat "$scratch/error" >&2
  exit 1
}
[[ $(cat "$scratch/requests") == $'issue\nHEAD discovery\nDELETE discovery\nHEAD jwks' ]]
if run foreign cleanup; then exit 1; fi
[[ $(cat "$scratch/requests") == $'issue\nHEAD discovery\nHEAD jwks\nDELETE jwks' ]]
for unclear in 401 403 410 500 network; do
  for document in discovery jwks; do
    if run "unclear-$document-$unclear" cleanup; then
      printf 'Cleanup took %s for a removed %s document\n' "$unclear" "$document" >&2
      exit 1
    fi
    grep -Fxq "HEAD $document" "$scratch/requests"
    if grep -Fxq "DELETE $document" "$scratch/requests"; then exit 1; fi
  done
done
for unclear in 200 202 403; do
  if run "undeleted-$unclear" cleanup; then exit 1; fi
done
if run collision upload "$issuer" "$scratch/valid.json"; then exit 1; fi
[[ $(cat "$scratch/requests") == $'issue\nPUT discovery' ]]
if run upload upload "$issuer.example.invalid" "$scratch/valid.json"; then exit 1; fi
[[ ! -s $scratch/requests ]]
refused_at() {
  grep -Fxq "WITNESS_DISCOVERY_OBJECTS=UNVERIFIED stage=$1" "$scratch/error"
}
stopped_at() {
  [[ ! -s $scratch/requests ]]
  refused_at "$1"
}
if run wrong-zone upload "$issuer" "$scratch/valid.json"; then exit 1; fi
stopped_at account
if run expired-token upload "$issuer" "$scratch/valid.json"; then exit 1; fi
stopped_at parent
if FIXTURE_TOKEN='not a token' run upload upload "$issuer" "$scratch/valid.json"; then exit 1; fi
stopped_at parent
run empty census || {
  cat "$scratch/error" >&2
  exit 1
}
[[ $(cat "$scratch/requests") == $'issue\nGET bucket' ]]
if run empty-500 census; then exit 1; fi
refused_at census-request
if run occupied census; then exit 1; fi
refused_at census-mismatch
if run truncated census; then exit 1; fi
refused_at census-mismatch
if run incomplete census; then exit 1; fi
refused_at census-mismatch
[[ $(cat "$scratch/requests") == $'issue\nGET bucket' ]]
run staged census-staged || {
  cat "$scratch/error" >&2
  exit 1
}
if run extra census-staged; then exit 1; fi
refused_at census-mismatch
[[ $(cat "$scratch/requests") == $'issue\nGET bucket' ]]
run verified verify-staged "$issuer" "$scratch/valid.json" || {
  cat "$scratch/error" >&2
  exit 1
}
[[ $(cat "$scratch/requests") == $'issue\nGET discovery\nGET jwks' ]]
if run wrong-bytes verify-staged "$issuer" "$scratch/valid.json"; then exit 1; fi
refused_at staged-keys
if run wrong-mime verify-staged "$issuer" "$scratch/valid.json"; then exit 1; fi
refused_at staged-discovery
printf '%s\n' 'PASS: exact-object grants, scoped cleanup, complete bucket census and private staged readback'
