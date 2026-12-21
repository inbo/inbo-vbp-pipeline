resource "aws_batch_job_definition" "download_data_resource" {
  name = "${var.resource_prefix}download-data-resources"
  type = "container"

  platform_capabilities = [
    "FARGATE",
  ]

  container_properties = jsonencode({
    name = var.name
    environment = [
      { name : "DATA_RESOURCE_ID", value : "Ref::DATA_RESOURCE_ID" },
      { name : "DATA_RESOURCE_URL", value : "Ref::DATA_RESOURCE_URL" },
      { name : "DYNAMODB_FILE_HISTORY_TABLE", value : aws_dynamodb_table.biodiversiteitsportaal_pipelines.id },
    ],
    secrets = [
      {
        name      = "APIKEY"
        valueFrom = aws_secretsmanager_secret.apikey_credentials.arn
      }
    ],
    command = [
      # Script is too large to simply inline
      <<EOF
aws s3 cp s3://${aws_s3_bucket.pipelines.bucket}/bootstrap-actions/download-data-resource.sh /tmp/download-data-resource.sh
bash /tmp/download-data-resource.sh
EOF
    ]
    image      = "${var.ecr_repo}/${var.resource_prefix}pipelines:${var.docker_version}"
    jobRoleArn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.resource_prefix}pipelines-batch-role"

    fargatePlatformConfiguration = {
      platformVersion = "LATEST"
    }

    runtimePlatform = {
      operatingSystemFamily = "LINUX"
      cpuArchitecture       = "ARM64"
    }

    resourceRequirements = [
      {
        type  = "VCPU"
        value = "0.25"
      },
      {
        type  = "MEMORY"
        value = "512"
      }
    ]

    readonlyRootFilesystem = true
    mountPoints = [
      {
        sourceVolume  = "temp"
        containerPath = "/tmp"
        readOnly      = false
      },
      {
        sourceVolume  = "collectory"
        containerPath = "/data"
        readOnly      = false
      }
    ]
    volumes = [
      {
        name = "temp"
      },
      {
        name = "collectory"
        efsVolumeConfiguration = {
          fileSystemId          = var.collectory_data_volume.volume_id
          transitEncryption     = "ENABLED"
          transitEncryptionPort = 2049
          authorizationConfig = {
            accessPointId = var.collectory_data_volume.access_point_id
            iam           = "ENABLED"
          }
        }
      }
    ]

    executionRoleArn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.resource_prefix}pipelines-batch-exec-role"

    logConfiguration = {
      logDriver = "awslogs",
      options = {
        awslogs-group         = var.log_group_name,
        awslogs-region        = var.aws_region,
        awslogs-stream-prefix = "batch/download-data-resources"
      },
      secretOptions = []
    }
  })

  propagate_tags = true

  # The pipelines queue prefers FARGATE_SPOT. Retry a job when its Spot task is
  # reclaimed, and fail fast on anything else. A rule must match every other
  # outcome: when no evaluate_on_exit rule matches, Batch retries the job.
  retry_strategy {
    attempts = 3

    evaluate_on_exit {
      on_status_reason = "Your Spot Task was interrupted*"
      action           = "RETRY"
    }

    evaluate_on_exit {
      on_status_reason = "*"
      action           = "EXIT"
    }

    evaluate_on_exit {
      on_exit_code = "*"
      action       = "EXIT"
    }
  }
}
