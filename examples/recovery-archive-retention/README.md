# Recovery archive retention

This input example uses the existing bucket and retention owner. Setting
`recovery_generation_archive` on an approved dedicated archive scopes its
lock to the `generations/` prefix. Existing archive and journal settings retain
their bucket-wide lock. The example is outside the active configuration.

Use the Cloudflare owner's pinned toolchain for schema review.

```sh
tofu init -backend=false -input=false
tofu test -filter=tests/r2-retention-lock.tftest.hcl
```

Before adoption, identify the archive owner, the retention window, and the
separately authorized writer and reader. Read and preserve the archive's
existing rules because the provider replaces the full rule set. Add the approved
entry to the existing bucket map through the owner review. Keep the
operational backup repository outside the archive retention rule. Publish new
generations with conditional creation and retain a complete encrypted copy in
a separate administrative failure domain. Confirm lock behavior and readback
before relying on the archive.

The normal owner review and separate activation approval apply to any account
or bucket change. [Cloudflare bucket locks](https://developers.cloudflare.com/r2/buckets/bucket-locks/) · [Replacement API](https://developers.cloudflare.com/api/r2/buckets/locks/methods/replace/)

The independent publisher uses a [separately approved read-only source
lease](../../docs/runbooks/recovery-source-lease.md) to collect a generation
before publishing it to the retained archive.
