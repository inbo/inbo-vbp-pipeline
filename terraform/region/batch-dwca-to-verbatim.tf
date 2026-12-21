locals {
  bundle_size = 50 * 1024 * 1024
}

resource "aws_batch_job_definition" "dwca_to_verbatim" {
  name = "${var.resource_prefix}dwca-to-verbatim"
  type = "container"

  platform_capabilities = [
    "FARGATE",
  ]

  container_properties = jsonencode({
    name = var.name
    environment = [
      { name : "COMPUTE_ENVIRONMENT", value : "embedded" },
      { name : "DATA_RESOURCE_ID", value : "Ref::DATA_RESOURCE_ID" },
      { name : "LOG_CONFIG", value : "/tmp/config/log4j.properties" },
    ],
    secrets = [
      {
        name      = "APIKEY"
        valueFrom = aws_secretsmanager_secret.apikey_credentials.arn
      }
    ],
    command = [
      <<-EOT
      #!/usr/bin/env bash
      set -e -x -o pipefail

      mkdir -p /tmp/spark
      mkdir -p /tmp/dwca
      mkdir -p /tmp/beam
      mkdir -p /tmp/config
      
      aws s3 cp s3://${aws_s3_bucket.pipelines.bucket}/${aws_s3_object.batch_pipelines_config.id} /tmp/config/la-pipelines.yaml
      aws s3 cp s3://${aws_s3_bucket.pipelines.bucket}/${aws_s3_object.batch_pipelines_log_config.id} /tmp/config/log4j.properties
      sed -i "s\\\$${APIKEY}\\$${APIKEY}\\g" /tmp/config/la-pipelines.yaml
      sed -i "s\\inbo-vbp-dev-pipelines\\${aws_s3_bucket.pipelines.bucket}\\g" /tmp/config/la-pipelines.yaml

      export LOG_CONFIG="/tmp/configs/log4j.properties"

      $(aws configure export-credentials | yq -r '"export AWS_ACCESS_KEY_ID=" + .AccessKeyId + "\nexport AWS_SECRET_ACCESS_KEY="  + .SecretAccessKey + "\nexport AWS_SESSION_TOKEN=" + .SessionToken')

      ./la-pipelines dwca-avro $${DATA_RESOURCE_ID} --config /tmp/config/la-pipelines.yaml --extra-args=awsRegion=eu-west-1,bundleSize=${local.bundle_size},gbifDownload=$${GBIF_DOWNLOAD:-false}
 EOT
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
        value = "1"
      },
      {
        type  = "MEMORY"
        value = tostring(2 * 1024)
      }
    ]

    ephemeralStorage = {
      sizeInGiB = 200
    }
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
        awslogs-group             = var.log_group_name,
        awslogs-region            = var.aws_region,
        awslogs-stream-prefix     = "batch/dwca-to-verbatim"
        awslogs-multiline-pattern = "^\\S" # new event for every line not starting with whitespace; indented stack trace lines stay attached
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
