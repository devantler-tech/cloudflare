# DNS records this repository owns. Every value here is already published in
# public DNS, so the records are reviewed in the open; the account and zone
# identifiers stay in the encrypted configuration.
#
# Records that the platform's external-dns owns stay with it, together with
# their `_externaldns.` TXT registry. That includes the Email sender's SES
# `bounce` records. Certificate challenges stay with their issuer.
# `scripts/apply-dns.sh` imports a declared record when exactly one live
# record has the same name, type and content, and refuses an import that would
# change it.

# The site entry points. They stay separate resources so a reviewed change can
# hand one to external-dns with a `removed` block that keeps the record.
#
# The apex follows www, which external-dns points at the platform gateway, so
# the site keeps working if the gateway address changes. It was already a
# CNAME, so this is an in-place edit of one record and never leaves a gap.
# Roll back by restoring `devantler.github.io` with `proxied = false`.
resource "cloudflare_dns_record" "apex" {
  zone_id  = cloudflare_zone.primary.id
  name     = "devantler.tech"
  type     = "CNAME"
  content  = "www.devantler.tech"
  ttl      = 1
  proxied  = true
  comment  = "Follows www to the platform gateway"
  settings = { flatten_cname = false }
}

# external-dns serves www from the business site's public route. It took over
# the old www CNAME through a one-time ownership record (forgotten below),
# replaced it with the gateway addresses and owns them through its own
# `_externaldns.a-www` and `_externaldns.aaaa-www` records. This repository
# manages none of them.
removed {
  from = cloudflare_dns_record.www_external_dns_owner

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_dns_record.www

  lifecycle {
    destroy = false
  }
}

# These record sets move to the platform's external-dns, which declares each
# one in this tenant's `zone` DNSEndpoint (ADR 0003, decision 6). The first of
# three changes forgot them; they stayed in Cloudflare unchanged. This second
# change creates their ownership records below, so external-dns adopts the
# existing records as its own without rewriting them.
removed {
  from = cloudflare_dns_record.ksail_docs

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_dns_record.mail_dmarc

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_dns_record.github_organization_verification

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_dns_record.github_pages_verification_personal

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_dns_record.github_pages_verification_organization

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_dns_record.visual_studio_marketplace_verification

  lifecycle {
    destroy = false
  }
}

# The typed ownership record external-dns would write for each of those record
# sets, with its exact content: the platform's owner ID and the `zone`
# DNSEndpoint. .github/dns-handover.json lists the six records they claim. The
# third change forgets these, and external-dns keeps them as its own.
resource "cloudflare_dns_record" "ksail_docs_external_dns_owner" {
  zone_id  = cloudflare_zone.primary.id
  name     = "_externaldns.cname-ksail.devantler.tech"
  type     = "TXT"
  content  = "\"heritage=external-dns,external-dns/owner=platform.devantler.tech,external-dns/resource=crd/cloudflare/zone\""
  ttl      = 1
  proxied  = false
  settings = {}
}

resource "cloudflare_dns_record" "mail_dmarc_external_dns_owner" {
  zone_id  = cloudflare_zone.primary.id
  name     = "_externaldns.txt-_dmarc.devantler.tech"
  type     = "TXT"
  content  = "\"heritage=external-dns,external-dns/owner=platform.devantler.tech,external-dns/resource=crd/cloudflare/zone\""
  ttl      = 1
  proxied  = false
  settings = {}
}

resource "cloudflare_dns_record" "github_organization_verification_external_dns_owner" {
  zone_id  = cloudflare_zone.primary.id
  name     = "_externaldns.txt-_gh-devantler-tech-o.devantler.tech"
  type     = "TXT"
  content  = "\"heritage=external-dns,external-dns/owner=platform.devantler.tech,external-dns/resource=crd/cloudflare/zone\""
  ttl      = 1
  proxied  = false
  settings = {}
}

resource "cloudflare_dns_record" "github_pages_verification_personal_external_dns_owner" {
  zone_id  = cloudflare_zone.primary.id
  name     = "_externaldns.txt-_github-pages-challenge-devantler.devantler.tech"
  type     = "TXT"
  content  = "\"heritage=external-dns,external-dns/owner=platform.devantler.tech,external-dns/resource=crd/cloudflare/zone\""
  ttl      = 1
  proxied  = false
  settings = {}
}

resource "cloudflare_dns_record" "github_pages_verification_organization_external_dns_owner" {
  zone_id  = cloudflare_zone.primary.id
  name     = "_externaldns.txt-_github-pages-challenge-devantler-tech.devantler.tech"
  type     = "TXT"
  content  = "\"heritage=external-dns,external-dns/owner=platform.devantler.tech,external-dns/resource=crd/cloudflare/zone\""
  ttl      = 1
  proxied  = false
  settings = {}
}

resource "cloudflare_dns_record" "visual_studio_marketplace_verification_external_dns_owner" {
  zone_id  = cloudflare_zone.primary.id
  name     = "_externaldns.txt-_visual-studio-marketplace-devantler.devantler.tech"
  type     = "TXT"
  content  = "\"heritage=external-dns,external-dns/owner=platform.devantler.tech,external-dns/resource=crd/cloudflare/zone\""
  ttl      = 1
  proxied  = false
  settings = {}
}

# Company Email is delivered to the platform's own mail server
# (devantler-tech/platform#5481); mail.devantler.tech is published by the
# platform. It sends through Amazon SES, whose DKIM and `bounce` records
# external-dns owns. Nothing sends with devantler.tech itself as the envelope
# domain, so its SPF record authorizes no server. The iCloud DKIM record is
# retired through .github/dns-retirements.json. Changes and failure handling:
# "Company Email records" in docs/runbooks/bootstrap-and-recovery.md.
resource "cloudflare_dns_record" "mail_mx_01" {
  zone_id  = cloudflare_zone.primary.id
  name     = "devantler.tech"
  type     = "MX"
  content  = "mail.devantler.tech"
  priority = 10
  ttl      = 3600
  proxied  = false
  settings = {}
}

resource "cloudflare_dns_record" "mail_spf" {
  zone_id  = cloudflare_zone.primary.id
  name     = "devantler.tech"
  type     = "TXT"
  content  = "\"v=spf1 -all\""
  ttl      = 3600
  proxied  = false
  settings = {}
}

resource "cloudflare_dns_record" "apple_domain" {
  zone_id  = cloudflare_zone.primary.id
  name     = "devantler.tech"
  type     = "TXT"
  content  = "\"apple-domain=e9xblGFwUZq601pe\""
  ttl      = 3600
  proxied  = false
  settings = {}
}

# Domain ownership proofs for external services.
# Its TTL matches the other apex TXT records, because external-dns gives a
# record set one TTL and takes this set over (ADR 0003, decision 6).
resource "cloudflare_dns_record" "apple_business_verification" {
  zone_id  = cloudflare_zone.primary.id
  name     = "devantler.tech"
  type     = "TXT"
  content  = "\"apple-domain-verification=4dQV9V0uTcnCM2Vu\""
  ttl      = 3600
  proxied  = false
  comment  = "Apple Business identity verification"
  settings = {}
}

