#tfsec:ignore:s3-bucket-logging tfsec:ignore:aws-s3-enable-bucket-logging tfsec:ignore:aws-s3-enable-versioning
resource "aws_s3_bucket" "pipelines" {
  bucket = "${var.resource_prefix}${var.aws_env}-pipelines"

  tags = {
    Backup = "false"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "pipelines" {
  bucket = aws_s3_bucket.pipelines.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = var.s3_kms_key_arn
      sse_algorithm     = "aws:kms"
    }
  }
}

# Abort multipart uploads that were never completed or aborted, e.g. when a Beam
# copy/write fails half-way. Their parts are invisible in listings but are billed.
resource "aws_s3_bucket_lifecycle_configuration" "pipelines" {
  bucket = aws_s3_bucket.pipelines.id

  rule {
    id     = "Abort incomplete multipart uploads after 48 hours"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 2
    }
  }

  # Spark event logs used to die with the EMR cluster; on S3 they would pile up.
  # Only objects larger than 0 bytes expire, so the empty logs/spark-events/
  # marker (aws_s3_object.spark_event_logs_dir) stays and Spark can still start.
  rule {
    id     = "Expire Spark event logs after 30 days"
    status = "Enabled"

    filter {
      and {
        prefix                   = "logs/spark-events/"
        object_size_greater_than = 0
      }
    }

    expiration {
      days = 30
    }
  }
}

resource "aws_s3_bucket_public_access_block" "biodiversiteitsportaal_downloads" {
  bucket = aws_s3_bucket.pipelines.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Deny any request that is not made over TLS
# (prowler: s3_bucket_secure_transport_policy).
data "aws_iam_policy_document" "pipelines_tls" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.pipelines.arn,
      "${aws_s3_bucket.pipelines.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "pipelines_tls" {
  bucket = aws_s3_bucket.pipelines.id
  policy = data.aws_iam_policy_document.pipelines_tls.json

  # Avoid S3 "conflicting conditional operation" errors from concurrent
  # bucket-level updates.
  depends_on = [aws_s3_bucket_public_access_block.biodiversiteitsportaal_downloads]
}


locals {
  # Drop unset optional attributes (yearColumn) so they are left out of the JSON instead of written as null
  conservation_lists = [for l in var.conservation_lists : { for k, v in l : k => v if v != null }]

  # JSON is valid YAML, so the list goes in as a flow sequence
  emr_pipelines_config = replace(
    replace(file("${path.module}/config/la-pipelines.yaml"), "$${SOLR_ZK_HOST}", var.solr.zk_host),
    "$${CONSERVATION_LISTS}", jsonencode(local.conservation_lists)
  )
  batch_pipelines_config = replace(
    replace(file("${path.module}/config/la-pipelines-batch.yaml"), "$${SOLR_ZK_HOST}", var.solr.zk_host),
    "$${CONSERVATION_LISTS}", jsonencode(local.conservation_lists)
  )
}

resource "aws_s3_object" "emr_pipelines_config" {
  bucket  = aws_s3_bucket.pipelines.bucket
  key     = "config/la-pipelines.yaml"
  content = local.emr_pipelines_config
  etag    = md5(local.emr_pipelines_config)
}

resource "aws_s3_object" "batch_pipelines_config" {
  bucket  = aws_s3_bucket.pipelines.bucket
  key     = "config/la-pipelines-batch.yaml"
  content = local.batch_pipelines_config
  etag    = md5(local.batch_pipelines_config)
}

resource "aws_s3_object" "batch_pipelines_log_config" {
  bucket = aws_s3_bucket.pipelines.bucket
  key    = "config/log4j.properties"
  source = "${path.module}/config/log4j.properties"
  etag   = filemd5("${path.module}/config/log4j.properties")
}

resource "aws_s3_object" "emr_pipelines_elastic_schema" {
  bucket = aws_s3_bucket.pipelines.bucket
  key    = "config/es-event-core-schema.json"
  source = "${path.module}/config/es-event-core-schema.json"
  etag   = filemd5("${path.module}/config/es-event-core-schema.json")
}

resource "aws_s3_object" "pipelines-vocabularies" {
  for_each = fileset("${path.module}/config/pipelines-vocabularies", "*")

  bucket = aws_s3_bucket.pipelines.bucket
  key    = "pipelines-vocabularies/${each.value}"
  source = "${path.module}/config/pipelines-vocabularies/${each.value}"

  etag = filemd5("${path.module}/config/pipelines-vocabularies/${each.value}")
}

resource "aws_s3_object" "bootstrap_actions" {
  for_each = fileset("${path.module}/bootstrap-actions", "*")

  bucket = aws_s3_bucket.pipelines.bucket
  key    = "bootstrap-actions/${each.value}"
  source = "${path.module}/bootstrap-actions/${each.value}"

  etag = filemd5("${path.module}/bootstrap-actions/${each.value}")
}

resource "aws_ssm_parameter" "emr_cloudwatch_agent_config" {
  name = "EMRCloudwatchConfig.json"
  type = "String"
  value = templatefile("${path.module}/config/cloudwatch-agent.json", {
    log_group_name = var.log_group_name
  })
}

resource "null_resource" "shp-layers" {
  triggers = {
    s3_bucket = aws_s3_bucket.pipelines.id
  }

  provisioner "local-exec" {
    command = <<EOF
set -e -o pipefail

$(aws sts assume-role --role-arn ${var.aws_iam_role} --role-session-name tf-${var.application}-upload-branding --query 'Credentials.[`export#AWS_ACCESS_KEY_ID=`,AccessKeyId,`#AWS_SECRET_ACCESS_KEY=`,SecretAccessKey,`#AWS_SESSION_TOKEN=`,SessionToken]' --output text | sed $'s/\t//g' | sed 's/#/ /g')

# Download layers
curl -sf https://pipelines-shp.s3-ap-southeast-2.amazonaws.com/pipelines-shapefiles.zip -o /tmp/pipelines-shapefiles.zip

# Unzip
mkdir -p /tmp/shp-layers
unzip -o -d /tmp/shp-layers /tmp/pipelines-shapefiles.zip

# Upload jar to S3
aws s3 sync /tmp/shp-layers s3://${aws_s3_bucket.pipelines.bucket}/shp-layers

# Clean up
rm -rf /tmp/shp-layers
rm /tmp/pipelines-shapefiles.zip
EOF
  }
}


# Spark writes its event logs here (spark.eventLog.dir on the EMR cluster), not
# to HDFS: core nodes come and go with managed scaling, and a Spark app fails at
# start-up when HDFS has no datanode that takes writes. Spark also refuses to
# start when the log directory is missing, so this marker makes the prefix exist.
resource "aws_s3_object" "spark_event_logs_dir" {
  bucket  = aws_s3_bucket.pipelines.bucket
  key     = "logs/spark-events/"
  content = ""
}
