# 모니터링 EC2와 Grafana 대상 그룹(tg-grafana)의 CloudWatch 경보를 공용 SNS 토픽(이메일)에 연결합니다.
# 모니터링 EC2 자체가 멈추면 Grafana의 디스코드 알림도 멈추므로,
# 서버·대상 그룹 중단과 지표 누락(treat_missing_data = "breaching")을 CloudWatch에서 따로 감시합니다.

resource "aws_cloudwatch_metric_alarm" "monitoring_status_check" {
  alarm_name          = "${var.name_prefix}-monitoring-status-check"
  alarm_description   = "모니터링 EC2 상태 검사에 실패했거나 서버가 중단되어 지표가 끊겼습니다."
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"

  dimensions = {
    InstanceId = aws_instance.monitoring.id
  }

  alarm_actions = [var.alerts_topic_arn]
  ok_actions    = [var.alerts_topic_arn]
}

# t3 기본 모니터링의 CPUCreditBalance는 5분 간격으로 집계되며, 최초 부팅 시 0에서 시작합니다.
resource "aws_cloudwatch_metric_alarm" "monitoring_cpu_credit_low" {
  alarm_name          = "${var.name_prefix}-monitoring-cpu-credit-low"
  alarm_description   = "모니터링 EC2(t3.small)의 CPU 크레딧 잔량이 15분 연속 5 미만입니다."
  namespace           = "AWS/EC2"
  metric_name         = "CPUCreditBalance"
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "LessThanThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"

  dimensions = {
    InstanceId = aws_instance.monitoring.id
  }

  alarm_actions = [var.alerts_topic_arn]
  ok_actions    = [var.alerts_topic_arn]
}

# enable_monitor_ingress = false이면 ALB가 tg-grafana 상태 검사를 멈추므로 경보도 함께 끕니다.
resource "aws_cloudwatch_metric_alarm" "grafana_unhealthy" {
  count = var.enable_monitor_ingress ? 1 : 0

  alarm_name          = "${var.name_prefix}-grafana-unhealthy"
  alarm_description   = "Grafana 대상 그룹(tg-grafana)의 정상 대상이 0개이거나 지표가 끊겼습니다."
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
