#!/usr/bin/env bash
set -euo pipefail

SSH_USER="${SSH_USER:-ubuntu}"
SSH_HOST="${SSH_HOST:-$(terraform -chdir=infra/terraform output -raw reserved_public_ip 2>/dev/null || echo "129.80.226.126")}"

echo "=== Checking VM at ${SSH_USER}@${SSH_HOST} ==="

# Check SSH reachability
if ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new "${SSH_USER}@${SSH_HOST}" -- echo "SSH: OK" 2>&1; then
  echo

  # System info
  ssh "${SSH_USER}@${SSH_HOST}" -- sudo bash -s <<'REMOTE'
printf "Uptime:     "; uptime -p
printf "CPU:        "; nproc
printf "Memory:     "; free -h | awk '/^Mem:/{print $2 " total, " $4 " free"}'
printf "Disk:       "; df -h / | awk 'NR==2{print $2 " total, " $4 " free"}'
printf "Docker:     "; docker --version 2>/dev/null || echo "NOT_INSTALLED"
printf "WireGuard:  "; wg show 2>/dev/null | head -3 || echo "NOT_RUNNING"
REMOTE
else
  echo "VM is NOT reachable via SSH"
  exit 1
fi
