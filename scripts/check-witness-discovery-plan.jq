# Validate one complete saved plan from the protected witness bucket workflow.
# $account comes from the approved configuration; $operation selects the exact permitted transition.
def bucket: "world-at-ruin-witness-discovery";
def public: $operation == "publish";

def address($type; $resource):
  $type + "." + $resource + "[" + (bucket | @json) + "]";

def unchanged:
  .change.actions == ["no-op"] and .change.before == .change.after;

def created:
  .change.actions == ["create"] and .change.before == null;

def scoped:
  .mode == "managed"
  and .provider_name == "registry.opentofu.org/cloudflare/cloudflare"
  and .change.after.account_id == $account
  and .change.after.jurisdiction == "default";

def correct_bucket:
  scoped and .type == "cloudflare_r2_bucket"
  and (.change.after | .name == bucket and .storage_class == "Standard")
  and (if $operation == "provision" then created else unchanged end);

def correct_domain:
  scoped and .type == "cloudflare_r2_managed_domain"
  and .change.after.bucket_name == bucket
  and .change.after.enabled == public
  and (if $operation == "provision" then created
    else
      .change.actions == ["update"]
      and .change.before.enabled == (public | not)
      and ((.change.before | del(.enabled, .domain, .id, .bucket_id)) ==
        (.change.after | del(.enabled, .domain, .id, .bucket_id)))
    end);

# An interrupted publication can enable the domain before its state write.
# Retirement may reconcile that one observed change as it disables the URL.
def allowed_drift:
  if . == null or . == [] then true
  elif $operation == "retire" then
    type == "array" and length == 1 and (.[0] |
      .address == address("cloudflare_r2_managed_domain"; "witness_discovery")
      and .type == "cloudflare_r2_managed_domain" and scoped
      and .previous_address == null and .change.importing == null
      and .change.actions == ["update"]
      and .change.before.bucket_name == bucket and .change.before.enabled == false
      and .change.after.enabled == true and (.change.before + {enabled:true}) == .change.after)
  else false end;

def correct_declaration:
  .variables.account_id.value == $account
  and (.variables.r2_buckets.value[bucket] |
    type == "object" and (.jurisdiction // "default") == "default"
    and (.storage_class // "Standard") == "Standard" and .location == null
    and .retention_lock_days == null and (.account_removal_journal == false or .account_removal_journal == null)
    and (.witness_discovery_public // false) == public)
  and .variables.r2_lifecycle_rules.value[bucket] == null;

def correct_changes:
  address("cloudflare_r2_bucket"; "buckets") as $bucket_address
  | address("cloudflare_r2_managed_domain"; "witness_discovery") as $domain_address
  | address("cloudflare_r2_bucket_lock"; "retention") as $lock_address
  | address("cloudflare_r2_bucket_lifecycle"; "rules") as $lifecycle_address
  | type == "array"
  and ([.[] | select(.address == $bucket_address)] | length == 1 and (.[0] | correct_bucket))
  and ([.[] | select(.address == $domain_address)] | length == 1 and (.[0] | correct_domain))
  and all(.[];
    (.address | type == "string")
    and .address != $lock_address and .address != $lifecycle_address
    and .previous_address == null and .change.importing == null
    and (.address == $bucket_address or .address == $domain_address or unchanged));

($operation == "provision" or $operation == "publish" or $operation == "retire")
and ($account | test("\\A[0-9a-f]{32}\\z"))
and length == 1
and (.[0] |
  type == "object" and (.format_version | test("\\A1\\.[0-9]+\\z")) and .errored == false
  and (.resource_drift | allowed_drift)
  and (.deferred_changes | . == null or . == [])
  and correct_declaration and (.resource_changes | correct_changes))
