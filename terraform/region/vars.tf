variable "application" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "name" {
  type = string
}

variable "organisation" {
  type    = string
  default = "inbo"
}

variable "resource_prefix" {
  type    = string
  default = "inbo-vbp-"
}

variable "docker_version" {
  type = string
}

variable "base_domain" {
  type = string
}

variable "collectory_data_volume" {
  type = object({
    volume_id         = string
    access_point_id   = string
    security_group_id = string
  })
}

variable "secrets_kms_key_arn" {
  type = string
}

variable "dynamodb_kms_key_arn" {
  type = string
}

variable "s3_kms_key_arn" {
  type = string
}

variable "log_group_name" {
  type = string
}

variable "states_log_group_name" {
  type = string
}

variable "main_vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  type = list(string)
}
variable "ecr_repo" {
  type = string
}
variable "aws_iam_role" {
  type = string
}

variable "aws_env" {
  type = string
}

variable "solr" {
  type = object({
    base_url          = string
    security_group_id = string
    zk_host           = string
  })
}

variable "lambdas" {
  type = object({
    bucket         = string
    log_group_name = string
    versions = object({
      biocache-index-management = string
    })
  })
}

variable "oauth" {
  type = object({
    token_endpoint = string
    jwks_uri       = string
    client_id      = string
    client_secret  = string
  })
  sensitive = true
}

# Automatic GBIF update (see schedule.tf). Start with DISABLED and enable it in dev only after a manual test.
variable "gbif_update_schedule_state" {
  type    = string
  default = "DISABLED"

  validation {
    condition     = contains(["ENABLED", "DISABLED"], var.gbif_update_schedule_state)
    error_message = "gbif_update_schedule_state must be ENABLED or DISABLED."
  }
}

variable "gbif_update_schedule_expression" {
  type    = string
  default = "cron(0 2 ? * SAT *)"
}

variable "gbif_update_schedule_timezone" {
  type    = string
  default = "Europe/Brussels"
}

# Which GBIF datasets the scheduled run checks: "all", "orphans", or "provider" (with providerUid).
variable "gbif_update_scope" {
  type    = string
  default = "all"
}

variable "gbif_update_provider_uid" {
  type    = string
  default = ""
}

# The two Solr collections the weekly GBIF update alternates between. Each run writes to the one that
# is not active and switches the active index to it at the end. One of them must be active already.
variable "gbif_update_solr_collections" {
  type    = list(string)
  default = []

  validation {
    condition     = length(var.gbif_update_solr_collections) == 0 || (length(var.gbif_update_solr_collections) == 2 && length(distinct(var.gbif_update_solr_collections)) == 2)
    error_message = "gbif_update_solr_collections must be empty or hold two different collection names."
  }
}

# Header injected by the EventBridge connection on every outgoing HTTP request
# to the portal, so the portal WAF can whitelist pipeline step-function
# invocations (ChallengeBots rule). Both must be set together or left null.
# Values come from the portal's bridge_header_key Secrets Manager secret.
variable "bridge_header_name" {
  type      = string
  default   = null
  sensitive = true
}

variable "bridge_header_value" {
  type      = string
  default   = null
  sensitive = true
}


# Species lists whose status is indexed into a multi-valued Solr field conservation_<field>,
# for every record of a listed taxon (see ConservationListConfig in vbp-gbif-pipelines).
# List ids differ per environment; keep the field names the same, the portal facets use them.
# yearColumn: only a taxon's statuses from its most recent year are kept.
variable "conservation_lists" {
  type = list(object({
    listId     = string
    field      = string
    yearColumn = optional(string)
  }))
  default = []
}
