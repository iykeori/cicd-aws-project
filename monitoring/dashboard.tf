# =============================================================================
# DASHBOARD: one screen with the app's health
#   Row 1: alarm status
#   Row 2: traffic, errors, response time, healthy containers
#   Row 3: container CPU and memory, database CPU, connections, free storage
# =============================================================================

locals {
  lb = data.aws_lb.app.arn_suffix
  tg = data.aws_lb_target_group.app.arn_suffix

  # A small helper so each graph is one line below
  graph = {
    type   = "metric"
    width  = 6
    height = 6
  }
}

resource "aws_cloudwatch_dashboard" "app" {
  dashboard_name = "${local.name}-health"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "alarm"
        x      = 0
        y      = 0
        width  = 24
        height = 3
        properties = {
          title = "Alarms"
          alarms = [
            aws_cloudwatch_metric_alarm.site_down.arn,
            aws_cloudwatch_metric_alarm.app_5xx.arn,
            aws_cloudwatch_metric_alarm.alb_5xx.arn,
            aws_cloudwatch_metric_alarm.slow_responses.arn,
            aws_cloudwatch_metric_alarm.ecs_cpu_high.arn,
            aws_cloudwatch_metric_alarm.ecs_memory_high.arn,
            aws_cloudwatch_metric_alarm.rds_cpu_high.arn,
            aws_cloudwatch_metric_alarm.rds_low_storage.arn,
          ]
        }
      },

      # --- Row 2: what visitors experience ---
      merge(local.graph, { x = 0, y = 3, properties = {
        title = "Requests", region = var.region, stat = "Sum", period = 60
        metrics = [["AWS/ApplicationELB", "RequestCount", "LoadBalancer", local.lb]]
      } }),
      merge(local.graph, { x = 6, y = 3, properties = {
        title = "5xx errors", region = var.region, stat = "Sum", period = 60
        metrics = [
          ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", local.lb, "TargetGroup", local.tg, { label = "from the app" }],
          ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", local.lb, { label = "from the ALB" }],
        ]
      } }),
      merge(local.graph, { x = 12, y = 3, properties = {
        title = "Response time (seconds)", region = var.region, stat = "Average", period = 60
        metrics = [["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", local.lb, "TargetGroup", local.tg]]
      } }),
      merge(local.graph, { x = 18, y = 3, properties = {
        title = "Healthy containers", region = var.region, stat = "Minimum", period = 60
        metrics = [["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", local.lb, "TargetGroup", local.tg]]
      } }),

      # --- Row 3: why it's happening ---
      merge(local.graph, { x = 0, y = 9, properties = {
        title = "Container CPU and memory (%)", region = var.region, stat = "Average", period = 60
        metrics = [
          ["AWS/ECS", "CPUUtilization", "ClusterName", local.ecs_dimensions.ClusterName, "ServiceName", local.ecs_dimensions.ServiceName],
          ["AWS/ECS", "MemoryUtilization", "ClusterName", local.ecs_dimensions.ClusterName, "ServiceName", local.ecs_dimensions.ServiceName],
        ]
      } }),
      merge(local.graph, { x = 6, y = 9, properties = {
        title = "Database CPU (%)", region = var.region, stat = "Average", period = 60
        metrics = [["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", local.rds_dimensions.DBInstanceIdentifier]]
      } }),
      merge(local.graph, { x = 12, y = 9, properties = {
        title = "Database connections", region = var.region, stat = "Average", period = 60
        metrics = [["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", local.rds_dimensions.DBInstanceIdentifier]]
      } }),
      merge(local.graph, { x = 18, y = 9, properties = {
        title = "Database free storage (bytes)", region = var.region, stat = "Minimum", period = 300
        metrics = [["AWS/RDS", "FreeStorageSpace", "DBInstanceIdentifier", local.rds_dimensions.DBInstanceIdentifier]]
      } }),
    ]
  })
}
