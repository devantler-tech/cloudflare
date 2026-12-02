# Validate a saved plan produced by the protected caller's full, untargeted plan.
# The account and bucket are bound to that caller's reviewed storage declaration.
def address($type; $resource):
  $type + "." + $resource + "[" + ($bucket | @json) + "]";

def unchanged:
  .change.actions == ["no-op"] and .change.before == .change.after;

def new_or_unchanged:
  (.change.actions == ["create"] and .change.before == null) or unchanged;

def scoped:
  .mode == "managed"
  and .provider_name == "registry.opentofu.org/cloudflare/cloudflare"
  and .change.after.account_id == $account
  and .change.after.jurisdiction == "eu"
  and new_or_unchanged;

def correct_bucket:
  scoped and .type == "cloudflare_r2_bucket" and .change.after.name == $bucket;

def correct_lock:
  scoped
  and .type == "cloudflare_r2_bucket_lock"
  and .change.after.bucket_name == $bucket
  and (.change.after.rules |
    type == "array" and length == 1
    and (.[0] | .id == "account-removal-retention" and .enabled == true and .prefix == ""
      and .condition.type == "Age" and .condition.max_age_seconds == 2592000 and .condition.date == null));

def correct_declaration:
  .variables.account_id.value == $account
  and (.variables.r2_buckets.value[$bucket] |
    .jurisdiction == "eu" and .account_removal_journal == true and .retention_lock_days == 30)
  and (.variables.r2_lifecycle_rules.value[$bucket] |
    . == null or (type == "array" and all(.[]; .enabled == false or .delete_objects_after_days == null)));

def correct_changes:
  address("cloudflare_r2_bucket"; "buckets") as $bucket_address
  | address("cloudflare_r2_bucket_lock"; "retention") as $lock_address
  | type == "array"
  and ([.[] | select(.address == $bucket_address)] | length == 1 and (.[0] | correct_bucket))
  and ([.[] | select(.address == $lock_address)] | length == 1 and (.[0] | correct_lock))
  and all(.[];
    (.address | type == "string")
    and .previous_address == null and .change.importing == null
    and (.address == $bucket_address or .address == $lock_address or unchanged));

($account | test("\\A[0-9a-f]{32}\\z"))
and ($bucket | test("\\A[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\\z"))
and length == 1
and (.[0] |
  type == "object" and (.format_version | test("\\A1\\.[0-9]+\\z")) and .errored == false
  and (.resource_drift | . == null or . == [])
  and (.deferred_changes | . == null or . == [])
  and correct_declaration and (.resource_changes | correct_changes))
