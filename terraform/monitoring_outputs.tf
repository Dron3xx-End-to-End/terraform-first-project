output "monitoring_autoscaling_group_name" {
  description = "The name of the monitoring autoscaling group"
  value = aws_autoscaling_group.monitoring.name
}

output "monitoring_asg_launch_template_id" {
  description = "The ID of the monitoring launch template"
  value = aws_launch_template.monitoring.id
}

output "monitoring_asg_version" {
  description = "The version of the monitoring autoscaling group"
  value = aws_autoscaling_group.monitoring.launch_template[0].version
}

output "monitoring_asg_min_size" {
  description = "The minimum size of the monitoring autoscaling group"
  value = aws_autoscaling_group.monitoring.min_size
}

output "monitoring_asg_max_size" {
  description = "The maximum size of the monitoring autoscaling group"
  value = aws_autoscaling_group.monitoring.max_size
}

output "monitoring_asg_desired_capacity" {
  description = "The desired capacity of the monitoring autoscaling group"
  value = aws_autoscaling_group.monitoring.desired_capacity
}

output "monitoring_asg_health_check_type" {
  description = "The health check type of the monitoring autoscaling group"
  value = aws_autoscaling_group.monitoring.health_check_type
}

output "monitoring_asg_health_check_grace_period" {
  description = "The health check grace period of the monitoring autoscaling group"
  value = aws_autoscaling_group.monitoring.health_check_grace_period
}