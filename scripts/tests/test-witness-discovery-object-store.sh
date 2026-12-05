#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
issuer=https://pub-0123456789abcdef0123456789abcdef.r2.dev
mkdir "$scratch/bin"
jq -cn --arg issuer "$issuer" '
  {discovery:{issuer:$issuer,jwks_uri:($issuer+"/keys"),authorization_endpoint:"",
    response_types_supported:["id_token"],subject_types_supported:["public"],
    id_token_signing_alg_values_supported:["RS256","ES256","ES384"]},
   jwks:{keys:[{kty:"EC",crv:"P-256",kid:"one",x:("a"*43),y:("b"*43)}]}}' > "$scratch/valid.json"

cat > "$scratch/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == --disable && $2 == --config && $3 == - ]]
config=$(cat)
shift 3
[[ -z ${CLOUDFLARE_WITNESS_DISCOVERY_TOKEN+x} ]]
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
    --silent) shift ;;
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
if [[ $url == "https://api.cloudflare.com/client/v4/accounts/$FIXTURE_ACCOUNT/r2/temp-access-credentials" ]]; then
  [[ $method == POST && $config == 'header = "Authorization: Bearer fixture-r2-parent-credential"' ]]
  jq -e --arg mode "$FIXTURE_MODE" --arg parent "$FIXTURE_PARENT" '
    .bucket=="world-at-ruin-witness-discovery" and .parentAccessKeyId==$parent and .ttlSeconds==900
    and (if $mode=="empty" or $mode=="occupied" or $mode=="truncated" or $mode=="incomplete" then
      keys==["actions","bucket","parentAccessKeyId","ttlSeconds"] and .actions==["ListObjectsV2"]
    else
      keys==["actions","bucket","objects","parentAccessKeyId","ttlSeconds"]
      and .objects==[".well-known/openid-configuration","keys"]
      and .actions==(if $mode=="upload" or $mode=="collision" then ["PutObject"] else ["HeadObject","DeleteObject"] end)
    end)
  ' "$body" >/dev/null
  printf 'issue\n' >> "$FIXTURE_DIR/requests"
  jq -cn '{success:true,result:{accessKeyId:("b"*32),secretAccessKey:("c"*64),sessionToken:("d"*32)}}' > "$output"
  printf 200
  exit
fi
[[ $config == *'header = "x-amz-security-token: dddddddddddddddddddddddddddddddd"'* ]]
base="https://$FIXTURE_ACCOUNT.r2.cloudflarestorage.com/world-at-ruin-witness-discovery"
if [[ $url == "$base" ]]; then
  [[ $method == GET ]]
  [[ ${query[*]} == 'list-type=2 prefix= max-keys=1' ]]
  printf 'GET bucket\n' >> "$FIXTURE_DIR/requests"
  case $FIXTURE_MODE in
    empty) result='<KeyCount>0</KeyCount><IsTruncated>false</IsTruncated>' ;;
    occupied) result='<KeyCount>1</KeyCount><IsTruncated>false</IsTruncated><Contents><Key>foreign.json</Key></Contents>' ;;
    truncated) result='<KeyCount>0</KeyCount><IsTruncated>true</IsTruncated><NextContinuationToken>next</NextContinuationToken>' ;;
    incomplete) result='<KeyCount>1</KeyCount><IsTruncated>false</IsTruncated>' ;;
    *) exit 91 ;;
  esac
  printf '<ListBucketResult><Name>world-at-ruin-witness-discovery</Name><Prefix></Prefix>%s</ListBucketResult>\n' "$result" > "$output"
  printf 200
  exit
fi
case $url in
  "$base/.well-known/openid-configuration") key=discovery; field=discovery ;;
  "$base/keys") key=jwks; field=jwks ;;
  *) exit 89 ;;
esac
printf '%s %s\n' "$method" "$key" >> "$FIXTURE_DIR/requests"
case $method in
  PUT)
    [[ ${headers[0]} == 'Content-Type: application/json' &&
       ${headers[1]} == 'Cache-Control: no-store, max-age=0' &&
       ${headers[2]} == 'If-None-Match: *' &&
       ${headers[3]} == 'x-amz-meta-witness-run: 7654321.1' ]]
    cmp -s "$body" <(jq -c --arg field "$field" '.[$field]' "$FIXTURE_DIR/valid.json")
    if [[ $FIXTURE_MODE == collision && $key == discovery ]]; then printf 412; else printf 200; fi ;;
  HEAD)
    if [[ $FIXTURE_MODE == absent && $key == jwks ]]; then printf 404; exit; fi
    if [[ $FIXTURE_MODE == foreign && $key == discovery ]]; then
      printf 'X-Amz-Meta-Witness-Run: 7654321.1 foreign\r\n' > "$dump"
    else
      printf 'X-Amz-Meta-Witness-Run: 7654321.1\r\n' > "$dump"
    fi
    printf 200 ;;
  DELETE) printf 204 ;;
  *) exit 90 ;;
esac
CURL
chmod +x "$scratch/bin/curl"

run() {
  local scenario=$1
  shift
  : > "$scratch/requests"
  local account=11111111111111111111111111111111 parent=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  FIXTURE_MODE=$scenario FIXTURE_DIR=$scratch FIXTURE_ACCOUNT=$account FIXTURE_PARENT=$parent \
    CLOUDFLARE_WITNESS_ACCOUNT_ID=$account CLOUDFLARE_WITNESS_ACCESS_KEY_ID=$parent \
    CLOUDFLARE_WITNESS_DISCOVERY_TOKEN=fixture-r2-parent-credential WITNESS_RUN_STAMP=7654321.1 \
    PATH="$scratch/bin:$PATH" bash "$root/scripts/witness-discovery-object-store.sh" "$@" > "$scratch/out" 2> "$scratch/error"
}

run upload upload "$issuer" "$scratch/valid.json" || { cat "$scratch/error" >&2; exit 1; }
[[ $(cat "$scratch/requests") == $'issue\nPUT discovery\nPUT jwks' ]]
run owned cleanup || { cat "$scratch/error" >&2; exit 1; }
[[ $(cat "$scratch/requests") == $'issue\nHEAD discovery\nDELETE discovery\nHEAD jwks\nDELETE jwks' ]]
run absent cleanup || { cat "$scratch/error" >&2; exit 1; }
[[ $(cat "$scratch/requests") == $'issue\nHEAD discovery\nDELETE discovery\nHEAD jwks' ]]
if run foreign cleanup; then exit 1; fi
[[ $(cat "$scratch/requests") == $'issue\nHEAD discovery\nHEAD jwks\nDELETE jwks' ]]
if run collision upload "$issuer" "$scratch/valid.json"; then exit 1; fi
[[ $(cat "$scratch/requests") == $'issue\nPUT discovery' ]]
if run upload upload "$issuer.example.invalid" "$scratch/valid.json"; then exit 1; fi
[[ ! -s $scratch/requests ]]
run empty census || { cat "$scratch/error" >&2; exit 1; }
[[ $(cat "$scratch/requests") == $'issue\nGET bucket' ]]
if run occupied census; then exit 1; fi
if run truncated census; then exit 1; fi
if run incomplete census; then exit 1; fi
[[ $(cat "$scratch/requests") == $'issue\nGET bucket' ]]
printf '%s\n' 'PASS: exact-object grants, no overwrite, ownership-bound cleanup and complete empty-bucket census'
