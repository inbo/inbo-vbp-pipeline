# Weekly automatic GBIF update.
#
# EventBridge Scheduler starts the gbif-update state machine at the time set in
# gbif_update_schedule_expression. The schedule is created DISABLED by default, so nothing
# runs until gbif_update_schedule_state is set to "ENABLED" for an environment.
#
# The scheduler role (gbif-update-scheduler) lives in the global module.

resource "aws_scheduler_schedule" "gbif_update" {
  name       = "${var.resource_prefix}gbif-update"
  group_name = "default"

  flexible_time_window {
    mode = "OFF"
  }

  schedule_expression          = var.gbif_update_schedule_expression
  schedule_expression_timezone = var.gbif_update_schedule_timezone
  state                        = var.gbif_update_schedule_state

  target {
    arn      = aws_sfn_state_machine.gbif_update.arn
    role_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.resource_prefix}gbif-update-scheduler"

    # The input the state machine receives every time the schedule fires. The state machine writes
    # to the inactive collection of solrCollections and switches the active index to it at the end.
    input = jsonencode({
      scope           = var.gbif_update_scope
      providerUid     = var.gbif_update_provider_uid
      solrCollections = var.gbif_update_solr_collections
    })
  }
}
