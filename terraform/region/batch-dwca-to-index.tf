resource "aws_batch_job_definition" "la_pipelines" {
  name = "${var.resource_prefix}dwca-to-index"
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
      set -e -o pipefail

      mkdir -p /tmp/spark
      mkdir -p /tmp/dwca
      mkdir -p /tmp/beam
      mkdir -p /tmp/config
      mkdir -p /data/pipelines-shp

      aws s3 sync s3://${aws_s3_bucket.pipelines.bucket}/shp-layers/ /data/pipelines-shp
      aws s3 sync s3://${aws_s3_bucket.pipelines.bucket}/pipelines-vocabularies/ /data/pipelines-vocabularies

      aws s3 cp s3://${aws_s3_bucket.pipelines.bucket}/${aws_s3_object.batch_pipelines_config.id} /tmp/config/la-pipelines.yaml
      aws s3 cp s3://${aws_s3_bucket.pipelines.bucket}/${aws_s3_object.batch_pipelines_log_config.id} /tmp/config/log4j.properties
      sed -i "s\\\$${APIKEY}\\$${APIKEY}\\g" /tmp/config/la-pipelines.yaml
      sed -i "s\\inbo-vbp-dev-pipelines\\${aws_s3_bucket.pipelines.bucket}\\g" /tmp/config/la-pipelines.yaml

      # Print the effective config for debugging, with the API key masked.
      sed -E 's/^(\s*(apiKey|Authorization):).*/\1 ***/' /tmp/config/la-pipelines.yaml

      export LOG_CONFIG="/tmp/config/log4j.properties"

      $(aws configure export-credentials | yq -r '"export AWS_ACCESS_KEY_ID=" + .AccessKeyId + "\nexport AWS_SECRET_ACCESS_KEY="  + .SecretAccessKey + "\nexport AWS_SESSION_TOKEN=" + .SessionToken')

      set -x
      ./la-pipelines dwca-avro                            $${DATA_RESOURCE_ID} --config /tmp/config/la-pipelines.yaml --extra-args=awsRegion=eu-west-1,gbifDownload=$${GBIF_DOWNLOAD:-false}
      ./la-pipelines interpret  --$${COMPUTE_ENVIRONMENT} $${DATA_RESOURCE_ID} --config /tmp/config/la-pipelines.yaml --extra-args=awsRegion=eu-west-1,matchOnTaxonId=$${GBIF_DOWNLOAD:-false}
      ./la-pipelines validate   --$${COMPUTE_ENVIRONMENT} $${DATA_RESOURCE_ID} --config /tmp/config/la-pipelines.yaml --extra-args=awsRegion=eu-west-1
      ./la-pipelines uuid       --$${COMPUTE_ENVIRONMENT} $${DATA_RESOURCE_ID} --config /tmp/config/la-pipelines.yaml --extra-args=awsRegion=eu-west-1

      # Interpret always writes this file: failing to read it (403, missing) must fail the job (set -e),
      # only a missing multimediaRecordsCountAttempted line means there is no multimedia.
      INTERPRETATION_METRICS=$(aws s3 cp s3://${aws_s3_bucket.pipelines.bucket}/data/pipelines-data/$${DATA_RESOURCE_ID}/0/interpretation-metrics.yml -)
      MULTI_MEDIA_RECORDS=$(echo "$${INTERPRETATION_METRICS}" | sed -nE 's/.*multimediaRecordsCountAttempted: ([0-9]+).*/\1/p' | head -n 1)
      MULTI_MEDIA_RECORDS=$${MULTI_MEDIA_RECORDS:-0}
      if [ $${MULTI_MEDIA_RECORDS} -gt 0 ]; then
        echo "Detected Multimedia Records $${MULTI_MEDIA_RECORDS}"
        # Load first: it uploads media missing from the image-service, sync then links image-service ids to the records.
        ./la-pipelines image-load --$${COMPUTE_ENVIRONMENT} $${DATA_RESOURCE_ID} --config /tmp/config/la-pipelines.yaml --extra-args=awsRegion=eu-west-1
        ./la-pipelines image-sync --$${COMPUTE_ENVIRONMENT} $${DATA_RESOURCE_ID} --config /tmp/config/la-pipelines.yaml --extra-args=awsRegion=eu-west-1
      fi

      ./la-pipelines index      --$${COMPUTE_ENVIRONMENT} $${DATA_RESOURCE_ID} --config /tmp/config/la-pipelines.yaml --extra-args=awsRegion=eu-west-1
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
        value = "4"
      },
      {
        type  = "MEMORY"
        value = tostring(30 * 1024)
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
        awslogs-group             = var.log_group_name,
        awslogs-region            = var.aws_region,
        awslogs-stream-prefix     = "batch/dwca-to-index"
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
