#!/usr/bin/env bash
set -euo pipefail

SSH_USER="${SSH_USER:-ubuntu}"
SSH_HOST="${SSH_HOST:-}"
LAPTOP_PUB="${LAPTOP_PUB:-}"
MOBILE_PUB="${MOBILE_PUB:-}"

if [ -z "$SSH_HOST" ] || [ -z "$LAPTOP_PUB" ] || [ -z "$MOBILE_PUB" ]; then
  echo "Usage:"
  echo "  SSH_HOST=<ip> LAPTOP_PUB=<base64> MOBILE_PUB=<base64> $0"
  echo
  echo "  # Get pubkeys from gen-keys.sh output, or read files:"
  echo "  SSH_HOST=\$(terraform -chdir=infra/terraform output -raw reserved_public_ip) \\"
  echo "  LAPTOP_PUB=\$(cat secrets/laptop.pub) \\"
  echo "  MOBILE_PUB=\$(cat secrets/mobile.pub) \\"
  echo "  $0"
  exit 1
fi

echo ">>> Configuring WireGuard server on ${SSH_USER}@${SSH_HOST} ..."

ssh "${SSH_USER}@${SSH_HOST}" -- sudo bash -s -- "$LAPTOP_PUB" "$MOBILE_PUB" <<'REMOTE'
set -euo pipefail

LAPTOP_PUB=$1
MOBILE_PUB=$2

WG_PORT=51820
SERVER_WG_IP="10.8.0.1"
LAPTOP_WG_IP="10.8.0.2"
MOBILE_WG_IP="10.8.0.3"
CLIENT_DNS="1.1.1.1"

WAN_IFACE="$(ip -o -4 route show to default | awk '{print $5}' | head -n1)"
echo "Detected WAN interface: ${WAN_IFACE}"

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y wireguard wireguard-tools qrencode iptables systemd-resolved

echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-wireguard.conf
sysctl --system

umask 077
mkdir -p /etc/wireguard/keys
[ -f /etc/wireguard/keys/server.key ] || wg genkey > /etc/wireguard/keys/server.key
[ -f /etc/wireguard/keys/server.pub ] || wg pubkey < /etc/wireguard/keys/server.key > /etc/wireguard/keys/server.pub
SERVER_PRIV=$(cat /etc/wireguard/keys/server.key)
SERVER_PUB=$(cat /etc/wireguard/keys/server.pub)

cat >/etc/wireguard/wg0.conf <<EOF
[Interface]
Address = ${SERVER_WG_IP}/24
ListenPort = ${WG_PORT}
PrivateKey = ${SERVER_PRIV}

PostUp = iptables -I INPUT -p udp --dport ${WG_PORT} -j ACCEPT
PostUp = iptables -I FORWARD -i %i -j ACCEPT
PostUp = iptables -I FORWARD -o %i -j ACCEPT
PostUp = iptables -t nat -A POSTROUTING -o ${WAN_IFACE} -j MASQUERADE
PostDown = iptables -D INPUT -p udp --dport ${WG_PORT} -j ACCEPT
PostDown = iptables -D FORWARD -i %i -j ACCEPT
PostDown = iptables -D FORWARD -o %i -j ACCEPT
PostDown = iptables -t nat -D POSTROUTING -o ${WAN_IFACE} -j MASQUERADE

[Peer]
# Laptop
PublicKey = ${LAPTOP_PUB}
AllowedIPs = ${LAPTOP_WG_IP}/32

[Peer]
# Mobile
PublicKey = ${MOBILE_PUB}
AllowedIPs = ${MOBILE_WG_IP}/32
EOF
chmod 600 /etc/wireguard/wg0.conf

systemctl enable wg-quick@wg0
systemctl restart wg-quick@wg0

echo "===== wg show ====="
wg show
echo
echo "===== SERVER PUBLIC KEY ====="
echo "$SERVER_PUB"
REMOTE

echo
echo ">>> Server setup complete."
echo ">>> Save the SERVER PUBLIC KEY above, then assemble client configs:"
echo "  bash scripts/make-config.sh laptop \\
    secrets/laptop.key \\
    '<server_pub_key>' \\
    '\$(terraform -chdir=infra/terraform output -raw reserved_public_ip)'"
echo "  bash scripts/make-config.sh mobile \\
    secrets/mobile.key \\
    '<server_pub_key>' \\
    '\$(terraform -chdir=infra/terraform output -raw reserved_public_ip)'"
