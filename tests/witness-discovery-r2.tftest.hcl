mock_provider "cloudflare" {}

variables {
  account_id = "00000000000000000000000000000000"
  zone_name  = "example.com"
}

run "ordinary_buckets_have_no_public_endpoint" {
  command = plan

  variables {
    r2_buckets = { archive = {} }
  }

  assert {
    condition     = length(cloudflare_r2_managed_domain.witness_discovery) == 0
    error_message = "A regular bucket must never receive the witness development URL."
  }
}

run "dedicated_bucket_starts_private" {
  command = plan

  variables {
    r2_buckets = { world-at-ruin-witness-discovery = {} }
  }

  assert {
    condition     = !cloudflare_r2_managed_domain.witness_discovery["world-at-ruin-witness-discovery"].enabled
    error_message = "The witness development URL must be disabled until explicitly enabled."
  }
}

run "only_the_dedicated_bucket_can_be_published" {
  command = plan

  variables {
    r2_buckets = {
      archive = {}
      world-at-ruin-witness-discovery = {
        witness_discovery_public = true
      }
    }
  }

  assert {
    condition = (
      length(cloudflare_r2_managed_domain.witness_discovery) == 1 &&
      cloudflare_r2_managed_domain.witness_discovery["world-at-ruin-witness-discovery"].enabled &&
      cloudflare_r2_managed_domain.witness_discovery["world-at-ruin-witness-discovery"].bucket_name == "world-at-ruin-witness-discovery"
    )
    error_message = "The explicit opt-in must affect exactly the dedicated bucket."
  }
}

run "publication_refuses_another_bucket" {
  command = plan

  variables {
    r2_buckets = { archive = { witness_discovery_public = true } }
  }

  expect_failures = [var.r2_buckets]
}

run "publication_refuses_a_locked_bucket" {
  command = plan

  variables {
    r2_buckets = {
      world-at-ruin-witness-discovery = {
        jurisdiction             = "eu"
        retention_lock_days      = 90
        witness_discovery_public = true
      }
    }
  }

  expect_failures = [var.r2_buckets]
}
