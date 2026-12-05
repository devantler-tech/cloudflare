# Select the fixed managed origin and normalize the one permitted state change.
def witness_domain:
  .mode=="managed" and .type=="cloudflare_r2_managed_domain" and .name=="witness_discovery"
  and .module==null and .provider=="provider[\"registry.opentofu.org/cloudflare/cloudflare\"]";
def attributes:
  select((.instances|type)=="array" and (.instances|length)==1)
  | .instances[0]
  | select(.index_key=="world-at-ruin-witness-discovery" and .deposed==null)
  | .attributes
  | select(.account_id==$account and .bucket_name=="world-at-ruin-witness-discovery" and
    .jurisdiction=="default" and .domain==$domain and (.enabled|type)=="boolean");
def canonical_checks:
  if (.check_results|type)=="array" then
    .check_results |= (map(if (.objects|type)=="array" then .objects |= sort_by(.object_addr) else . end)
      | sort_by(.object_kind,.config_addr))
  else . end;

select(.version==4 and .terraform_version=="1.12.6"
  and (.serial|type=="number" and .>=0 and .<9007199254740992 and .==floor)
  and (.lineage|type=="string" and test("\\A[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}\\z"))
  and (.resources|type)=="array")
| [.resources[]|select(witness_domain)] as $domain_resources
| select(($domain_resources|length)==1)
| ($domain_resources[0]|attributes) as $managed
| if $render=="metadata" then
    {serial,visibility: (if $managed.enabled then "public" else "private" end)}
  elif $render=="projection" then
    del(.serial)
    | (.resources[]|select(witness_domain)|.instances[0].attributes.enabled)=false
    | canonical_checks
  else empty end
