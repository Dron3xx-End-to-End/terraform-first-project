resource "aws_cloudwatch_log_group" "application-log-group" {
  name              = "application-log-group"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "monitoring-log-group" {
  name              = "monitoring-log-group"
  retention_in_days = 30
}