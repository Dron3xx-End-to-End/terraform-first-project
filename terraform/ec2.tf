
data "aws_ami" "terraform-first-project-ami" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

resource "aws_launch_template" "terraform-first-project-lt" {
  name     = "terraform-first-project-lt"
  image_id = data.aws_ami.terraform-first-project-ami.id

  instance_type = var.ec2_instance_type

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [aws_security_group.terraform-first-project-sg.id]
  }

  iam_instance_profile {
    name = aws_iam_instance_profile.application-role-profile.name
  }

  user_data = base64encode(<<-USER_DATA
        #!/bin/bash
        set -euo pipefail
        install_dependencies() {
          dnf update -y
          dnf install -y httpd amazon-cloudwatch-agent
        }

        prepare_apache() {
          echo "<h1>Terraform first project</h1>" > /var/www/html/index.html
          systemctl enable httpd
          systemctl start httpd
          systemctl is-active --quiet httpd
        }

        install_node_exporter() {
          if ! id -u node_exporter >/dev/null 2>&1; then
            useradd --system --no-create-home -s /sbin/nologin node_exporter
          fi

          if [ ! -f /usr/local/bin/node_exporter ]; then
            mkdir -p /tmp/node_exporter
            trap 'rm -rf /tmp/node_exporter' EXIT

            curl -fL https://github.com/prometheus/node_exporter/releases/download/v1.13.1/node_exporter-1.13.1.linux-amd64.tar.gz \
                 -o /tmp/node_exporter/node_exporter-1.13.1.linux-amd64.tar.gz

            curl -fL https://github.com/prometheus/node_exporter/releases/download/v1.13.1/sha256sums.txt \
                 -o /tmp/node_exporter/sha256sums.txt

            (cd /tmp/node_exporter && grep " node_exporter-1.13.1.linux-amd64.tar.gz" sha256sums.txt | sha256sum -c -)

            tar xvfz /tmp/node_exporter/node_exporter-1.13.1.linux-amd64.tar.gz -C /tmp/node_exporter
            install -o root -g root -m 0755 /tmp/node_exporter/node_exporter-1.13.1.linux-amd64/node_exporter /usr/local/bin/node_exporter          
          fi
        }
        
        configure_node_exporter() {
          cat <<'NODE_SERVICE' >/etc/systemd/system/node-exporter.service
        [Unit]
        Description=Node Exporter
        Wants=network-online.target
        After=network-online.target

        [Service]
        User=node_exporter
        Group=node_exporter
        Type=simple
        Restart=on-failure
        RestartSec=5s
        ExecStart=/usr/local/bin/node_exporter --web.listen-address=:9100

        [Install]
        WantedBy=multi-user.target
NODE_SERVICE
          systemctl daemon-reload
          systemctl enable --now node-exporter
          systemctl is-active --quiet node-exporter
        }

        configure_cloudwatch_agent() {
          mkdir -p /opt/aws/amazon-cloudwatch-agent/etc
          cat <<'CW_CONFIG' >/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
          ${file("${path.module}/cloudwatch_config.json")}
CW_CONFIG

          /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
            -a fetch-config \
            -m ec2 \
            -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json \
            -s
          systemctl enable amazon-cloudwatch-agent
          systemctl is-active --quiet amazon-cloudwatch-agent
        }

        install_dependencies
        prepare_apache
        install_node_exporter
        configure_node_exporter
        configure_cloudwatch_agent

        USER_DATA
  )

  metadata_options {
    http_tokens = "required"
  }

  tags = merge(local.compute_tags, {
    Role = "launch-template"
  })

  tag_specifications {
    resource_type = "instance"

    tags = merge(local.compute_tags, {
      Role = "ec2-instance"
    })
  }
}

resource "aws_autoscaling_group" "terraform-first-project-asg" {
  name                = "terraform-first-project-asg"
  max_size            = var.ec2_scaling_config.max_size
  min_size            = var.ec2_scaling_config.min_size
  desired_capacity    = var.ec2_scaling_config.desired_capacity
  vpc_zone_identifier = module.vpc.private_subnets

  launch_template {
    id      = aws_launch_template.terraform-first-project-lt.id
    version = "$Latest"
  }

  target_group_arns         = [aws_lb_target_group.terraform-first-project-tg.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 300

  tag {
    key                 = "Name"
    value               = "terraform-first-project-ec2"
    propagate_at_launch = true
  }

  dynamic "tag" {
    for_each = merge(local.compute_tags, {
      Role = "autoscaling-group"
    })

    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = false
    }
  }
}

data "aws_instances" "terraform-first-project-asg" {
  instance_tags = {
    Name = "terraform-first-project-ec2"
  }

  filter {
    name   = "vpc-id"
    values = [module.vpc.vpc_id]
  }

  filter {
    name   = "tag:aws:autoscaling:groupName"
    values = ["terraform-first-project-asg"]
  }

  depends_on = [aws_autoscaling_group.terraform-first-project-asg]
}