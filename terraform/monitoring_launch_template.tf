resource "aws_launch_template" "monitoring" {
  name_prefix            = "monitoring-"
  image_id               = data.aws_ami.terraform-first-project-ami.id
  instance_type          = "t3.small"
  vpc_security_group_ids = [aws_security_group.monitoring.id]

  iam_instance_profile {
    name = aws_iam_instance_profile.monitoring-role-profile.name
  }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = data.aws_ami.terraform-first-project-ami.root_device_name
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = base64encode(<<-EOF
  #!/bin/bash
  set -e

  get_instance_metadata() {
    TOKEN=$(curl -fsS \
      http://169.254.169.254/latest/api/token \
      -X PUT -H "X-aws-ec2-metadata-token-ttl-seconds: 21600") || return 1

    INSTANCE_ID=$(curl -fsS \
      http://169.254.169.254/latest/meta-data/instance-id \
      -H "X-aws-ec2-metadata-token: $TOKEN") || return 1
    [ -n "$INSTANCE_ID" ] || return 1
    echo "Instance ID: $INSTANCE_ID"
    return 0
  }

  install_dependencies() {
    dnf update -y || return 1
    dnf install -y docker awscli amazon-cloudwatch-agent || return 1
    aws --version || return 1
    return 0
  }

  passwords() {
    umask 077 || return 1
    mkdir -p /opt/monitoring/secrets || return 1
    mkdir -p /opt/monitoring/secrets/grafana || return 1
    mkdir -p /opt/monitoring/secrets/alertmanager || return 1

    echo "Monitoring secrets directory prepared"

    GROUP_GID=$(getent group grafana-secrets | cut -d: -f3)
    if [ -n "$GROUP_GID" ]; then
      echo "Grafana secrets group found"
      if [ "$GROUP_GID" -ne 20001 ]; then
        echo "Grafana secrets group has incorrect GID"
        return 1
      fi
    else
      echo "Grafana secrets group not found"
      if getent group 20001 >/dev/null; then
        echo "Group with GID 20001 already exists"
        return 1
      else
        echo "GID 20001 is available"
        groupadd -g 20001 grafana-secrets || return 1
      fi
    fi

    GROUP_GID=$(getent group alertmanager-secrets | cut -d: -f3)
    if [ -n "$GROUP_GID" ]; then
      echo "Alertmanager secrets group found"
      if [ "$GROUP_GID" -ne 20002 ]; then
        echo "Alertmanager secrets group has incorrect GID"
        return 1
      fi
    else
      echo "Alertmanager secrets group not found"
      if getent group 20002 >/dev/null; then
        echo "Group with GID 20002 already exists"
        return 1
      else
        echo "GID 20002 is available"
        groupadd -g 20002 alertmanager-secrets || return 1
      fi
    fi

    chown root:root /opt/monitoring/secrets || return 1
    chmod 750 /opt/monitoring/secrets || return 1
    chown root:grafana-secrets /opt/monitoring/secrets/grafana || return 1
    chmod 750 /opt/monitoring/secrets/grafana || return 1
    chown root:alertmanager-secrets /opt/monitoring/secrets/alertmanager || return 1
    chmod 750 /opt/monitoring/secrets/alertmanager || return 1

    aws ssm get-parameter \
      --region "${var.aws_region}" \
      --name "grafana-admin-password" \
      --with-decryption \
      --query "Parameter.Value" \
      --output text > /opt/monitoring/secrets/grafana/grafana_admin_password.txt || return 1

    chown root:grafana-secrets /opt/monitoring/secrets/grafana/grafana_admin_password.txt || return 1
    chmod 640 /opt/monitoring/secrets/grafana/grafana_admin_password.txt || return 1

    aws ssm get-parameter \
      --region "${var.aws_region}" \
      --name "alertmanager-smtp-password" \
      --with-decryption \
      --query "Parameter.Value" \
      --output text > /opt/monitoring/secrets/alertmanager/smtp_password.txt || return 1

    chown root:alertmanager-secrets /opt/monitoring/secrets/alertmanager/smtp_password.txt || return 1
    chmod 640 /opt/monitoring/secrets/alertmanager/smtp_password.txt || return 1

    return 0
  }

  prepare_monitoring() {

    # Install Docker Compose plugin
    COMPOSE_VERSION="v5.6.0"

    mkdir -p /usr/local/lib/docker/cli-plugins || return 1

    curl -fSL \
      "https://github.com/docker/compose/releases/download/$${COMPOSE_VERSION}/docker-compose-linux-x86_64" \
      -o /usr/local/lib/docker/cli-plugins/docker-compose || return 1

    chmod +x /usr/local/lib/docker/cli-plugins/docker-compose || return 1

    systemctl enable --now docker || return 1
    systemctl is-active --quiet docker || return 1
    docker compose version || return 1
    docker info --format '{{.LoggingDriver}}' || return 1

    mkdir -p /opt/monitoring || return 1
    chown root:root /opt/monitoring || return 1
    chmod 755 /opt/monitoring || return 1

    mkdir -p /opt/monitoring/releases || return 1
    mkdir -p /opt/monitoring/.temp || return 1

    echo "Monitoring instance setup"
    return 0
  }

  deploy_monitoring_config() (
    TEMP_DIR=""
    STAGING_DIR=""

    trap 'rm -rf -- "$TEMP_DIR" "$STAGING_DIR"' EXIT

    RELEASE_DIR="$1"

    if [ -d "$RELEASE_DIR" ]; then
      echo "Checking existing release directory"
      test -f "$RELEASE_DIR/docker-compose.yml" || return 1
      test -d "$RELEASE_DIR/prometheus" || return 1
      test -d "$RELEASE_DIR/grafana" || return 1
      test -d "$RELEASE_DIR/alertmanager" || return 1
    else
      echo "Release directory does not exist, proceeding with deployment"
      TEMP_DIR=$(mktemp -d /opt/monitoring/.temp/monitoring-config-XXXXXX) || return 1
      STAGING_DIR=$(mktemp -d "/opt/monitoring/releases/${var.monitoring_config_commit}.staging-XXXXXX") || return 1

      curl -fSL \
        "https://github.com/Dron3xx-End-to-End/terraform-first-project/archive/${var.monitoring_config_commit}.tar.gz" \
        -o "$TEMP_DIR/monitoring-config.tar.gz" || return 1
      tar -xzf "$TEMP_DIR/monitoring-config.tar.gz" \
        -C "$TEMP_DIR" \
        --strip-components=1 || return 1

      test -f "$TEMP_DIR/docker-compose.yml" || return 1
      test -d "$TEMP_DIR/prometheus" || return 1
      test -d "$TEMP_DIR/grafana" || return 1
      test -d "$TEMP_DIR/alertmanager" || return 1

      rm "$TEMP_DIR/monitoring-config.tar.gz" || return 1

      mv "$TEMP_DIR/"* "$STAGING_DIR/" || return 1

      test -f "$STAGING_DIR/docker-compose.yml" || return 1
      test -d "$STAGING_DIR/prometheus" || return 1
      test -d "$STAGING_DIR/grafana" || return 1
      test -d "$STAGING_DIR/alertmanager" || return 1

      mv "$STAGING_DIR" "$RELEASE_DIR" || return 1
    fi

    if [ -L "/opt/monitoring/current.next" ]; then
      rm -- "/opt/monitoring/current.next" || return 1
    elif [ -e "/opt/monitoring/current.next" ]; then
      echo "current.next exists but is not a symbolic link"
      return 1
    fi

    ln -s "$RELEASE_DIR" /opt/monitoring/current.next || return 1

    if [ ! -L "/opt/monitoring/current" ] && [ -e "/opt/monitoring/current" ]; then
      echo "current exists but is not a symbolic link"
      return 1
    fi

    mv -Tf /opt/monitoring/current.next /opt/monitoring/current || return 1

    if [[ "$(readlink -f /opt/monitoring/current)" != "$(readlink -f "$RELEASE_DIR")" ]]; then
      echo "Deployment failed: current does not point to the expected release directory"
      return 1
    else
      echo "Deployment succeeded: current points to the expected release directory"
    fi

    return 0
  )

  validate_monitoring_config() (
    cd /opt/monitoring/current || return 1
    test -f "docker-compose.yml" || return 1
    test -d "prometheus" || return 1
    test -d "grafana" || return 1
    test -d "alertmanager" || return 1
    docker compose config --quiet
  )

  rollback_monitoring() {
    CURRENT_DIR="$1"

    if [ -z "$CURRENT_DIR" ]; then
      echo "No previous release available for rollback"
      return 1
    fi

    if [ -L "/opt/monitoring/current.next" ]; then
      rm -- "/opt/monitoring/current.next" || return 1
    elif [ -e "/opt/monitoring/current.next" ]; then
      echo "current.next exists but is not a symbolic link"
      return 1
    fi

    ln -s "$CURRENT_DIR" /opt/monitoring/current.next || return 1
    mv -Tf /opt/monitoring/current.next /opt/monitoring/current || return 1

    if [[ "$(readlink -f /opt/monitoring/current)" != "$CURRENT_DIR" ]]; then
      echo "Rollback failed: current does not point to the previous release directory"
      return 1
    else
      echo "Rollback succeeded: current points to the previous release directory"
    fi
  }

  configure_cloudwatch_agent() {
    mkdir -p /opt/aws/amazon-cloudwatch-agent/etc || return 1
    cat <<'CW_CONFIG' > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
    ${file("${path.module}/monitoring_cloudwatch_config.json")}
CW_CONFIG
    /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
      -a fetch-config \
      -m ec2 \
      -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json \
      -s || return 1
    systemctl enable amazon-cloudwatch-agent || return 1
    systemctl is-active --quiet amazon-cloudwatch-agent || return 1
    return 0
  }

  report_instance_failure() {
    aws autoscaling set-instance-health \
    --instance-id "$INSTANCE_ID" \
    --health-status Unhealthy \
    --no-should-respect-grace-period || return 1
    echo "Reporting instance failure"
    return 0
  }

  for i in {1..3}; do
    if get_instance_metadata; then
      echo "Instance metadata retrieval succeeded"
      break
    else
      echo "Instance metadata retrieval failed, attempt $i"
      if [ $i -eq 3 ]; then
        echo "Instance metadata retrieval failed all 3 attempts"
        exit 1
      fi
      sleep 15
      continue
    fi
  done

  for i in {1..3}; do
    if install_dependencies; then
      echo "Dependencies installation succeeded"
      break
    else
      echo "Dependencies installation failed, attempt $i"
      if [ $i -eq 3 ]; then
        echo "Dependencies installation failed all 3 attempts"
        report_instance_failure || exit 1
        exit 1
      fi
      sleep 15
      continue
    fi
  done

  for i in {1..3}; do
    if passwords; then
      echo "Passwords retrieval succeeded"
      break
    else
      echo "Passwords retrieval failed, attempt $i"
      if [ $i -eq 3 ]; then
        echo "Passwords retrieval failed all 3 attempts"
        report_instance_failure || exit 1
        exit 1
      fi
      sleep 15
      continue
    fi
  done

  for i in {1..3}; do
    if prepare_monitoring; then
      echo "Monitoring preparation succeeded"
      break
    else
      echo "Monitoring preparation failed, attempt $i"
      if [ $i -eq 3 ]; then
        echo "Monitoring preparation failed all 3 attempts"
        report_instance_failure || exit 1
        exit 1
      fi
      sleep 15
      continue
    fi
  done

  for i in {1..3}; do
    if deploy_monitoring_config; then
      echo "Monitoring config deployment succeeded"
      break
    else
      echo "Monitoring config deployment failed, attempt $i"
      if [ $i -eq 3 ]; then
        echo "Monitoring config deployment failed all 3 attempts"
        report_instance_failure || exit 1
        exit 1
      fi
      sleep 15
      continue
    fi
  done

  for i in {1..3}; do
    if validate_monitoring_config; then
      echo "Monitoring config validation succeeded"
      break
    else
      echo "Monitoring config validation failed, attempt $i"
      if [ $i -eq 3 ]; then
        echo "Monitoring config validation failed all 3 attempts"
        report_instance_failure || exit 1
        exit 1
      fi
      sleep 15
      continue
    fi
  done

  for i in {1..3}; do
    if configure_cloudwatch_agent; then
      echo "CloudWatch agent configuration succeeded"
      break
    else
      echo "CloudWatch agent configuration failed, attempt $i"
      if [ $i -eq 3 ]; then
        echo "CloudWatch agent configuration failed all 3 attempts"
        report_instance_failure || exit 1
        exit 1
      fi
      sleep 15
      continue
    fi
  done

  EOF
  )
}