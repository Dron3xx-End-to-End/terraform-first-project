data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

resource "aws_iam_role" "terraform-first-project-monitoring-role" {
    name = "terraform-first-project-monitoring-role"
    assume_role_policy = jsonencode({
        Version = "2012-10-17"
        Statement = [
            {
                Action = "sts:AssumeRole"
                Effect = "Allow"
                Principal = {
                    Service = "ec2.amazonaws.com"
                }
            }
        ]
    })

    tags = {
        Project = "terraform-first-project"
        ManagedBy = "Terraform"
        Environment = "Monitoring"
        Component = "IAM"
        Purpose = "SSM-Access"
    }
}

resource "aws_iam_role_policy_attachment" "monitoring-role-attachment" {
    role       = aws_iam_role.terraform-first-project-monitoring-role.name
    policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "monitoring-role-policy" {
    name = "monitoring-role-policy"
    role = aws_iam_role.terraform-first-project-monitoring-role.name

    policy = jsonencode({
        Version = "2012-10-17"
        Statement = [
            {
                Action = [
                    "autoscaling:SetInstanceHealth"
                ]
                Effect = "Allow"
                Resource = join("", [
                "arn:${data.aws_partition.current.partition}:",
                "autoscaling:${var.aws_region}:${data.aws_caller_identity.current.account_id}:",
                "autoScalingGroup:*:autoScalingGroupName/terraform-first-project-monitoring-asg",
                ])
            },
            {
                Action = "ec2:DescribeInstances"
                Effect = "Allow"
                Resource = "*"
            }
        ]
    })
}

resource "aws_iam_instance_profile" "monitoring-role-profile" {
    name = "monitoring-role-profile"
    role = aws_iam_role.terraform-first-project-monitoring-role.name

    tags = {
        Project = "terraform-first-project"
        ManagedBy = "Terraform"
        Environment = "Monitoring"
        Component = "IAM"
        Purpose = "SSM-Access"
    }
}

resource "aws_iam_policy" "cloudwatch-role-policy" {
    name = "cloudwatch-role-policy"

    policy = jsonencode({
        Version = "2012-10-17"
        Statement = [
            {
                Action = [
                    "logs:DescribeLogStreams"
                ]
                Effect = "Allow"
                Resource = [
                    "${aws_cloudwatch_log_group.application-log-group.arn}",
                    "${aws_cloudwatch_log_group.monitoring-log-group.arn}"
                ]
            },
            {
                Action = [
                    "logs:CreateLogStream",
                    "logs:PutLogEvents"
                ]
                Effect = "Allow"
                Resource = [
                    "${aws_cloudwatch_log_group.application-log-group.arn}:*",
                    "${aws_cloudwatch_log_group.monitoring-log-group.arn}:*"
                ]
            }
        ]
    })
}

resource "aws_iam_role_policy_attachment" "cloudwatch-role-attachment" {
    role       = aws_iam_role.terraform-first-project-monitoring-role.name
    policy_arn = aws_iam_policy.cloudwatch-role-policy.arn
}

resource "aws_iam_role" "application-role" {
    name = "application-role"

    assume_role_policy = jsonencode({
        Version = "2012-10-17"
        Statement = [
            {
                Action = "sts:AssumeRole"
                Effect = "Allow"
                Principal = {
                    Service = "ec2.amazonaws.com"
                }
            }
        ]
    })
}

resource "aws_iam_instance_profile" "application-role-profile" {
    name = "application-role-profile"
    role = aws_iam_role.application-role.name

    tags = {
        Project = "terraform-first-project"
        ManagedBy = "Terraform"
        Environment = "Application"
        Component = "IAM"
        Purpose = "SSM-Access"
    }
}

resource "aws_iam_role_policy_attachment" "application-role-attachment" {
    role       = aws_iam_role.application-role.name
    policy_arn = aws_iam_policy.cloudwatch-role-policy.arn
}

resource "aws_iam_role_policy_attachment" "application-role-ssm-attachment" {
    role       = aws_iam_role.application-role.name
    policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}