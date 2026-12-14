# The frozen bootstrap can keep the existing zone and create its state bucket.
.errored != true
and ((.deferred_changes // []) | length == 0)
and (.resource_changes | type == "array" and length == 2)
and ([.resource_changes[].address] | sort) == ["cloudflare_r2_bucket.buckets[\"cloudflare-bootstrap-state\"]", "cloudflare_zone.primary"]
and all(.resource_changes[];
  .mode == "managed"
  and if .address == "cloudflare_zone.primary" then
    .type == "cloudflare_zone"
    and .change.actions == ["no-op"]
    and .change.before.id == $zone
    and .change.after.id == $zone
  else
    .type == "cloudflare_r2_bucket"
    and .change.actions == ["create"]
    and .change.before == null
    and .change.after.account_id == $account
    and .change.after.name == "cloudflare-bootstrap-state"
    and .change.after.jurisdiction == "default"
    and .change.after.storage_class == "Standard"
  end
)
