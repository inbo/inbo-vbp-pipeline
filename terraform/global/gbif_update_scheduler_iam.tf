# The role that lets EventBridge Scheduler start the gbif-update state machine, and nothing else.
# Used by the weekly gbif-update schedule in region/schedule.tf.
data "aws_iam_policy_document" "gbif_update_scheduler_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "gbif_update_scheduler" {
  name = "${var.resource_prefix}gbif-update-scheduler"

  assume_role_policy = data.aws_iam_policy_document.gbif_update_scheduler_assume_role.json
}

data "aws_iam_policy_document" "gbif_update_scheduler" {
  statement {
    effect = "Allow"

    actions = ["states:StartExecution"]

    resources = [
      "arn:aws:states:${var.aws_region}:${data.aws_caller_identity.current.account_id}:stateMachine:${var.resource_prefix}gbif-update"
    ]
  }
}

resource "aws_iam_role_policy" "gbif_update_scheduler" {
  name   = "start-gbif-update"
  role   = aws_iam_role.gbif_update_scheduler.id
  policy = data.aws_iam_policy_document.gbif_update_scheduler.json
}
