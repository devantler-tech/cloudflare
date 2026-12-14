# Validate a saved plan produced by the protected caller's full, untargeted plan.
# The account and bucket are bound to that caller's reviewed storage declaration.
# $profile selects the reviewed addition: "portal-journal" (an EU bucket and its
# 30-day retention lock), a default-jurisdiction Standard recovery bucket,
# or the single unlocked EU control bucket for the portal restore rehearsal.
def address($type; $resource):
  $type + "." + $resource + "[" + ($bucket | @json) + "]";

def journal: $profile == "portal-journal";

def control: $profile == "portal-rehearsal-control";
def rehearsal: $profile == "platform-recovery-rehearsal";
def jurisdiction: if journal or control then "eu" else "default" end;

def unchanged:
  .change.actions == ["no-op"] and .change.before == .change.after;

def new_or_unchanged:
  (.change.actions == ["create"] and .change.before == null) or unchanged;

def scoped:
  .mode == "managed"
  and .provider_name == "registry.opentofu.org/cloudflare/cloudflare"
  and .change.after.account_id == $account
  and .change.after.jurisdiction == jurisdiction
  and new_or_unchanged;

def correct_bucket:
  scoped and .type == "cloudflare_r2_bucket" and .change.after.name == $bucket
  and (journal or .change.after.storage_class == "Standard");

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
  and (if control then any(.variables.r2_buckets.value[];
      .jurisdiction == "eu" and .account_removal_journal == true)
    else true end)
  and (.variables.r2_buckets.value[$bucket] |
    if journal then
      .jurisdiction == "eu" and .account_removal_journal == true and .retention_lock_days == 30
    else
      .jurisdiction == jurisdiction and .storage_class == "Standard" and .location == null
      and .retention_lock_days == null and (.account_removal_journal == false or .account_removal_journal == null)
      and (if control or rehearsal then (.witness_discovery_public // false) == false else true end)
      and (if rehearsal then (.recovery_generation_archive // false) == false else true end)
    end)
  and (.variables.r2_lifecycle_rules.value[$bucket] |
    if journal then
      . == null or (type == "array" and all(.[]; .enabled == false or .delete_objects_after_days == null))
    else
      . == null
    end);

def correct_changes:
  address("cloudflare_r2_bucket"; "buckets") as $bucket_address
  | address("cloudflare_r2_bucket_lock"; "retention") as $lock_address
  | address("cloudflare_r2_bucket_lifecycle"; "rules") as $lifecycle_address
  | type == "array"
  and ([.[] | select(.address == $bucket_address)] | length == 1 and (.[0] | correct_bucket))
  and (if journal then
      ([.[] | select(.address == $lock_address)] | length == 1 and (.[0] | correct_lock))
    else
      ([.[] | select(.address == $lock_address or .address == $lifecycle_address)] | length == 0)
    end)
  and all(.[];
    (.address | type == "string")
    and .previous_address == null and .change.importing == null
    and (.address == $bucket_address or (journal and .address == $lock_address) or unchanged));

(journal or control or rehearsal or $profile == "platform-recovery")
and ($account | test("\\A[0-9a-f]{32}\\z"))
and ($bucket | test("\\A[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\\z"))
and (if journal then
       (["platform-recovery","platform-recovery-rehearsal","portal-rehearsal-control","world-at-ruin-witness-discovery"] | index($bucket)) == null
     else $bucket == $profile end)
and length == 1
and (.[0] |
  type == "object" and (.format_version | test("\\A1\\.[0-9]+\\z")) and .errored == false
  and (.resource_drift | . == null or . == [])
  and (.deferred_changes | . == null or . == [])
  and correct_declaration and (.resource_changes | correct_changes))
