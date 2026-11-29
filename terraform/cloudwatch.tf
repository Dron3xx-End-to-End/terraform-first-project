resource "aws_cloudwatch_log_group" "application-log-group" {
  name = "terraform-first-project-log-group"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "monitoring-log-group" {
  name = "terraform-first-project-monitoring-log-group"
  retention_in_days = 30
}