#!/bin/bash
set -e -o pipefail

echo -e 'Installing CloudWatch Agent... \n'
# rpm does not wait when another process holds its lock while the node boots, and a failing
# bootstrap action terminates the whole cluster, so retry for about 5 minutes.
max_attempts=30
for ((attempt = 1; attempt <= max_attempts; attempt++)); do
  if sudo rpm -ivv -Uvh --force https://amazoncloudwatch-agent.s3.amazonaws.com/amazon_linux/arm64/latest/amazon-cloudwatch-agent.rpm; then
    break
  fi
  if ((attempt == max_attempts)); then
    echo "Installing CloudWatch Agent failed after ${max_attempts} attempts" >&2
    exit 1
  fi
  echo "Installing CloudWatch Agent failed (attempt ${attempt}/${max_attempts}), retrying in 10s..." >&2
  sleep 10
done

echo -e 'Allow CloudWatch Agent to read hadoop logs... \n'
sudo usermod -a -G yarn cwagent

echo -e 'Starting CloudWatch Agent... \n'
sudo amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -c ssm:EMRCloudwatchConfig.json -s