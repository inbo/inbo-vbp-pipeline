# Weekly automatic GBIF update.
#
# EventBridge Scheduler starts the gbif-update state machine at the time set in
# gbif_update_schedule_expression. The schedule is created DISABLED by default, so nothing
# runs until gbif_update_schedule_state is set to "ENABLED" for an environment.

# The role that lets the scheduler start the gbif-update state machine, and nothing else.
resource "aws_iam_role" "gbif_update_scheduler" {
  name = "${var.resource_prefix}gbif-update-scheduler"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "scheduler.amazonaws.com" }
        Action    = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_role_policy" "gbif_update_scheduler" {
  name = "start-gbif-update"
  role = aws_iam_role.gbif_update_scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "states:StartExecution"
        Resource = aws_sfn_state_machine.gbif_update.arn
      }
    ]
  })
}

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
    role_arn = aws_iam_role.gbif_update_scheduler.arn

    # The input the state machine receives every time the schedule fires.
    input = jsonencode({
      scope          = var.gbif_update_scope
      providerUid    = var.gbif_update_provider_uid
      solrCollection = var.gbif_update_solr_collection
    })
  }
}
