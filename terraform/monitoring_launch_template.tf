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
      test -f "$RELEASE_DIR/docker-compose.yml" || { echo "docker-compose.yml is missing in release"; return 1; }
      test -d "$RELEASE_DIR/prometheus" || { echo "prometheus directory is missing in release"; return 1; }
      test -d "$RELEASE_DIR/grafana" || { echo "grafana directory is missing in release"; return 1; }
      test -d "$RELEASE_DIR/alertmanager" || { echo "alertmanager directory is missing in release"; return 1; }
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

      test -f "$TEMP_DIR/docker-compose.yml" || { echo "docker-compose.yml is missing in temp"; return 1; }
      test -d "$TEMP_DIR/prometheus" || { echo "prometheus directory is missing in temp"; return 1; }
      test -d "$TEMP_DIR/grafana" || { echo "grafana directory is missing in temp"; return 1; }
      test -d "$TEMP_DIR/alertmanager" || { echo "alertmanager directory is missing in temp"; return 1; }

      rm "$TEMP_DIR/monitoring-config.tar.gz" || return 1

      mv "$TEMP_DIR/"* "$STAGING_DIR/" || return 1

      test -f "$STAGING_DIR/docker-compose.yml" || { echo "docker-compose.yml is missing in staging"; return 1; }
      test -d "$STAGING_DIR/prometheus" || { echo "prometheus directory is missing in staging"; return 1; }
      test -d "$STAGING_DIR/grafana" || { echo "grafana directory is missing in staging"; return 1; }
      test -d "$STAGING_DIR/alertmanager" || { echo "alertmanager directory is missing in staging"; return 1; }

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
    test -f "docker-compose.yml" || {
      echo "docker-compose.yml is missing"
      return 1
    }
    test -d "prometheus" || {
      echo "prometheus directory is missing"
      return 1
    }
    test -d "grafana" || {
      echo "grafana directory is missing"
      return 1
    }
    test -d "alertmanager" || {
      echo "alertmanager directory is missing"
      return 1
    }
    docker compose config --quiet || return 1
    return 0
  )

  handle_deployment_failure() {
    echo "Handling deployment failure"
    PREVIOUS_DIR="$1"
    
    if [ -z "$PREVIOUS_DIR" ]; then
      echo "No previous release available for rollback"
      return 1
    fi

    test -f "$PREVIOUS_DIR/docker-compose.yml" || {
        echo "Invalid previous release: docker-compose.yml is missing"
        return 1
    }

    test -d "$PREVIOUS_DIR/prometheus" || {
        echo "Invalid previous release: prometheus directory is missing"
        return 1
    }

    test -d "$PREVIOUS_DIR/grafana" || {
        echo "Invalid previous release: grafana directory is missing"
        return 1
    }

    test -d "$PREVIOUS_DIR/alertmanager" || {
        echo "Invalid previous release: alertmanager directory is missing"
        return 1
    }

    rollback_monitoring "$PREVIOUS_DIR" || return 1
    return 0
  }

  rollback_monitoring() {
    PREVIOUS_DIR="$1"

    if [ -z "$PREVIOUS_DIR" ]; then
      echo "No previous release directory specified"
      return 1
    elif [ ! -d "$PREVIOUS_DIR" ]; then
      echo "Previous release directory does not exist"
      return 1
    fi

    if [ -L /opt/monitoring/current.next ]; then
      echo "Removing existing current.next symlink"
      rm -- /opt/monitoring/current.next || return 1
    elif [ -e /opt/monitoring/current.next ]; then
      echo "Invalid previous release: current.next exists but is not a symlink"
      return 1
    fi

    ln -s "$PREVIOUS_DIR" /opt/monitoring/current.next || return 1
    mv -Tf /opt/monitoring/current.next /opt/monitoring/current || return 1

    if [[ "$(readlink -f /opt/monitoring/current)" != "$(readlink -f "$PREVIOUS_DIR")" ]]; then
      echo "Rollback failed: current does not point to the previous release directory"
      return 1
    else
      echo "Rollback succeeded: current points to the previous release directory"
    fi
    return 0
  }

  deploy_monitoring() {
    RELEASE_DIR="/opt/monitoring/releases/${var.monitoring_config_commit}"

    PREVIOUS_DIR=""
    if [ -L /opt/monitoring/current ]; then
      PREVIOUS_DIR="$(readlink -f /opt/monitoring/current || true)"
      if [ ! -d "$PREVIOUS_DIR" ]; then
        echo "Current release symlink is broken"
        return 1
      fi
    elif [ -d /opt/monitoring/current ]; then
      echo "Current release is a directory, not a symlink"
      return 1
    elif [ -e /opt/monitoring/current ]; then
      echo "Current exists but is not a symbolic link"
      return 1
    fi

    if ! deploy_monitoring_config "$RELEASE_DIR"; then
      echo "Deployment failed, attempting rollback"
      if [ -z "$PREVIOUS_DIR" ]; then
        echo "No previous release to rollback to"
        return 1
      fi
      handle_deployment_failure "$PREVIOUS_DIR" || { echo "Rollback failed"; return 1; }
      echo "Rollback completed"
      return 1
    fi

    if ! validate_monitoring_config; then
      echo "Monitoring configuration validation failed, attempting rollback"
      if [ -z "$PREVIOUS_DIR" ]; then
        echo "No previous release to rollback to"
        return 1
      fi
      handle_deployment_failure "$PREVIOUS_DIR" || { echo "Rollback failed"; return 1; }
      echo "Rollback completed"
      return 1
    fi
    docker compose -f "$RELEASE_DIR/docker-compose.yml" up -d || {
      echo "Failed to start monitoring services"
      if [ -n "$PREVIOUS_DIR" ]; then
        handle_deployment_failure "$PREVIOUS_DIR" || { echo "Rollback failed"; return 1; }
        echo "Rollback completed"
        docker compose -f "$PREVIOUS_DIR/docker-compose.yml" up -d || {
          echo "Failed to start monitoring services after rollback"
          return 1
        }
        echo "Monitoring services started successfully after rollback"
      fi
      return 1
    }
    return 0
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

  run_with_retries() {
    local cmd="$1"
    local i
    local attempt=3

    if [ -z "$cmd" ]; then
      echo "No command provided"
      return 1
    fi

    if ! declare -f "$cmd" > /dev/null; then
      echo "function $cmd is not defined"
      return 1
    fi

    if [[ "$cmd" == "deploy_monitoring" ]]; then
      echo "Starting deployment"
      attempt=1
    fi
    for ((i = 1; i <= attempt; i++)); do
      if "$cmd"; then
        echo "function $cmd succeeded on attempt $i"
        return 0
      else
        if [ "$i" -eq "$attempt" ]; then
          echo "function $cmd failed all $attempt attempts"
          if [[ "$cmd" == "get_instance_metadata" ]]; then
            echo "Failed to get instance metadata"
            return 1
          fi
          report_instance_failure || return 1
          return 1
        fi
        sleep 15
      fi
    done
  }

  run_with_retries get_instance_metadata
  run_with_retries install_dependencies
  run_with_retries passwords
  run_with_retries prepare_monitoring
  run_with_retries deploy_monitoring
  run_with_retries configure_cloudwatch_agent
  EOF
  )
}