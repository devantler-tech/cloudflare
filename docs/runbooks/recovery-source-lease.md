# Delegate Cloudflare R2 reads for a recovery generation

The independent publisher uses the approved Platform source plan to collect
one OpenBao snapshot, its matching unseal copy and the selected mail backup.
The Cloudflare broker prepares a short-lived read-only credential for that
collection. The restore runner retrieves the published generation from its
independently held copy during an outage.
[Platform recovery runbook](https://github.com/devantler-tech/platform/pull/7592)

## Prepare an isolated rehearsal source

Use the [review example](../../examples/recovery-rehearsal-source/rehearsal-source.tfvars.example.json)
to propose a dedicated private Standard bucket for synthetic recovery data.
The guarded storage plan adds only the fixture bucket to the complete
owner configuration. Provisioning and provider charges need separate
approval. The fixture bucket uses the default R2 endpoint supported by the
publisher, and test objects can be removed after the rehearsal.
[Guarded bucket plan and apply](bootstrap-and-recovery.md#provision-a-reviewed-bucket-addition)

Before seeding, record a byte and request cap and the current Standard
operation usage for the account. Use a separately approved fixture writer
and a read-only parent for issuing the publisher's temporary lease. Verify
the bucket starts empty and use freshly generated synthetic native backup
records and an encrypted disposable Kopia repository. Bind the source plan
to the rehearsal bucket and the exact fixture paths. Preserve the seed
inventory for cleanup. The permanent recovery archive has its own
retention and permissions.
[R2 usage and pricing](https://developers.cloudflare.com/r2/pricing/)

After the rehearsal, reconcile the seed inventory against the fixture bucket
and approve deletion of those exact test objects. Verify that each is absent,
the bucket is empty and the temporary credentials have expired or been
revoked. Record the empty rehearsal bucket as a retained prerequisite for
the next run. Keep its ownership and deletion protection under the
declarative owner.

## Review the scope

Use the same private source plan that the Platform collector will receive.
Choose a lease duration that fits the approved collection window and the
expected time to copy the encrypted Kopia repository. Allow at least 26
seconds beyond the requested lifetime for the provider call and clock
rounding. The request keeps the exact lifetime from the reviewed scope.

```sh
bash scripts/r2-recovery-source-lease.sh render "$SOURCE_PLAN" "$LEASE_SECONDS"
```

The offline output includes a digest and the proposed provider request.
Review the account, bucket, read-only permission, lifetime, two exact backup
receipt paths, exact Raft snapshot path, unseal inventory prefix and mail
Kopia repository prefix. Approve the exact scope digest and expected
provider charges. Use an existing parent token scoped to object reads in
the approved bucket. Changing the parent permission or creating an
additional credential requires separate approval.
[Cloudflare temporary R2 credentials](https://developers.cloudflare.com/r2/api/s3/temporary-credentials/)

## Hand the lease to the publisher

On the approved independent Linux publisher, create an owner-only directory
on its private tmpfs. The existing private credential store supplies
a JSON record on descriptor 4 with the Cloudflare API bearer, the
parent R2 access key ID and the existing Kopia repository password, under
`api_token`, `parent_access_key_id` and `kopia_password`. Supply that
descriptor directly from the credential store. Keep the parent material
out of the agent's invocation and output.

```sh
RECOVERY_R2_MINT_APPROVED=yes bash scripts/r2-recovery-source-lease.sh mint \
  "$SOURCE_PLAN" "$LEASE_SECONDS" "$APPROVED_SCOPE_SHA256" "$PRIVATE_TMPFS_DIR" 4<&"$PARENT_LEASE_FD"
```

`R2_RECOVERY_SOURCE=LEASE_READY` confirms a mode-`0600`
`r2-source-lease.json` in the supplied directory. The credential broker
hands that file to the Platform collector as descriptor 4. Remove it after
the collector exits. The collector deadline uses the request start. Cloudflare
starts the lifetime at issuance and returns no expiration timestamp. The broker
only hands off a lease when the lifetime measured from response receipt also
fits the approval window. Treat a provider timeout as an unknown issuance
result and check parent credential custody before retrying. Keep the CLI
response and raw request private.

The synthetic fixture verifies the exact provider request, delayed response,
conservative expiry, private handoff and refusal before provider contact when
the approval window or digest is insufficient. A local integration passed the
broker handoff to the Platform collector and used native Kopia to recover the
earlier selected synthetic mailbox message.

Before using the live path, verify the existing parent permission
and test that the temporary lease can enumerate its two approved prefixes,
read the exact objects and cannot read another prefix or write an isolated
test object. Exercise the expired-lease denial under the same rehearsal
approval. [Cloudflare temporary credential API](https://developers.cloudflare.com/api/r2/temporary-credentials/methods/create/)
