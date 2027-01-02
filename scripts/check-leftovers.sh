#!/usr/bin/env bash
# 환경에 시간당 과금되는 자원이 남았는지 확인합니다.
#   ./scripts/check-leftovers.sh dev
# 종료 코드: 0 없음, 1 남아 있음, 2 확인 실패
set -euo pipefail
trap 'echo "자원을 확인하지 못했습니다." >&2; exit 2' ERR

env="${1:-}"
[[ "$env" == "dev" || "$env" == "demo" ]] || { echo "사용법: $0 <dev|demo>" >&2; exit 2; }

prefix="korus-${env}"
tags=("Name=tag:Project,Values=korus" "Name=tag:Environment,Values=${env}")
found=0

report() {
  local label="$1" items="$2"
  [[ -z "$items" || "$items" == "None" ]] && return 0
  printf '%s: %s\n' "$label" "$(tr '\t\n' '  ' <<<"$items")"
  found=1
}

# 할당문으로 나눠 받아야 aws 실패가 ERR trap에 걸립니다.
out=$(aws ec2 describe-instances --filters "${tags[@]}" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'Reservations[].Instances[].InstanceId' --output text)
report "EC2" "$out"
out=$(aws ec2 describe-nat-gateways --filter "${tags[@]}" "Name=state,Values=pending,available,deleting" --query 'NatGateways[].NatGatewayId' --output text)
report "NAT Gateway" "$out"
out=$(aws ec2 describe-addresses --filters "${tags[@]}" --query 'Addresses[].AllocationId' --output text)
report "Elastic IP" "$out"
out=$(aws ec2 describe-volumes --filters "${tags[@]}" --query 'Volumes[].VolumeId' --output text)
report "EBS 볼륨" "$out"
out=$(aws elbv2 describe-load-balancers --query "LoadBalancers[?starts_with(LoadBalancerName, '${prefix}')].LoadBalancerName" --output text)
report "ALB" "$out"
out=$(aws autoscaling describe-auto-scaling-groups --query "AutoScalingGroups[?starts_with(AutoScalingGroupName, '${prefix}')].AutoScalingGroupName" --output text)
report "ASG" "$out"
out=$(aws rds describe-db-instances --query "DBInstances[?starts_with(DBInstanceIdentifier, '${prefix}')].DBInstanceIdentifier" --output text)
report "RDS" "$out"

if [[ "$found" -eq 0 ]]; then
  echo "${env}: 시간당 과금 자원이 없습니다."
fi
exit "$found"
