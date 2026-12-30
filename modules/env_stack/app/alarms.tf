# 앱 대상 그룹(tg-app)의 CloudWatch 경보를 공용 SNS 토픽(이메일)에 연결합니다.

resource "aws_cloudwatch_metric_alarm" "app_no_healthy_targets" {
  alarm_name          = "${var.name_prefix}-app-no-healthy-targets"
  alarm_description   = "앱 대상 그룹(tg-app)의 정상 대상이 0개이거나 지표가 끊겼습니다."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HealthyHostCount"
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  alarm_actions = [var.alerts_topic_arn]
  ok_actions    = [var.alerts_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "app_unhealthy_targets" {
  alarm_name          = "${var.name_prefix}-app-unhealthy-targets"
  alarm_description   = "앱 대상 그룹(tg-app)에 비정상 대상이 1개 이상 있습니다."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  alarm_actions = [var.alerts_topic_arn]
  ok_actions    = [var.alerts_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "app_target_5xx" {
  alarm_name          = "${var.name_prefix}-app-target-5xx"
  alarm_description   = "앱 대상 그룹(tg-app)에서 5xx 응답이 분당 5건 이상 발생했습니다."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  alarm_actions = [var.alerts_topic_arn]
  ok_actions    = [var.alerts_topic_arn]
}
