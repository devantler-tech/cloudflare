# Limit the rehearsal prerequisite to the existing Apple verification record's
# TTL and a state refresh of the already-converged bot management resource.
def managed:
  .mode == "managed" and .previous_address == null and .deposed == null
  and .change.importing == null and (.change.replace_paths // []) == [];
def unchanged:
  managed and .change.actions == ["no-op"] and .change.before == .change.after
  and (any(.change.after_unknown | ..; . == true) | not);
def apple_record:
  .address == "cloudflare_dns_record.apple_business_verification" and .type == "cloudflare_dns_record"
  and (.change.before | .name == "devantler.tech" and .type == "TXT"
    and (.id | type == "string" and length > 0)
    and (.content | type == "string" and length > 0)
    and .proxied == false);
def ttl_repair:
  managed and apple_record and .change.actions == ["update"]
  and (.change.before.ttl | type == "number" and . != 3600)
  and .change.after.ttl == 3600
  and ((.change.before | del(.ttl, .modified_on)) == (.change.after | del(.ttl, .modified_on)))
  and (any((.change.after_unknown // {} | del(.modified_on)) | ..; . == true) | not);
def bot_refresh($changes):
  managed and .address == "cloudflare_bot_management.primary"
  and .type == "cloudflare_bot_management" and .change.actions == ["update"]
  and (.change.before.zone_id | type == "string" and length > 0)
  and .change.before.zone_id == .change.after.zone_id
  and .change.before != .change.after
  and (.change.after as $observed |
    [$changes[] | select(.address == "cloudflare_bot_management.primary"
      and .type == "cloudflare_bot_management" and unchanged
      and .change.before == $observed)] | length == 1);

length == 1 and (.[0] |
  type == "object" and (.format_version | test("\\A1\\.[0-9]+\\z"))
  and .errored == false and .complete != false
  and (.deferred_changes == null or .deferred_changes == [])
  and (.output_changes // {} | type == "object" and all(.[]; .actions == ["no-op"]))
  and (.resource_changes | type == "array" and length > 0 and
    (map(.address) | length == (unique | length)))
  and (.resource_drift == null or (.resource_drift | type == "array"))
  and (.resource_changes as $changes | (.resource_drift // []) as $drift |
    if $phase == "change" then
      ([$changes[] | select(unchanged | not)] | length == 1 and all(.[]; ttl_repair))
      and ($drift | length <= 1 and all(.[]; bot_refresh($changes)))
    elif $phase == "converged" then
      ($changes | all(.[]; unchanged)) and $drift == []
      and ([$changes[] | select(apple_record and .change.after.ttl == 3600)] | length == 1)
    else false end))
