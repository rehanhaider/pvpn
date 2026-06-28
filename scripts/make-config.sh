#!/usr/bin/env bash
set -euo pipefail

NAME="${1:-}"
CLIENT_KEY="${2:-}"
SERVER_PUB="${3:-}"
ENDPOINT="${4:-}"
CLIENT_IP="${5:-}"

if [ -z "$NAME" ] || [ -z "$CLIENT_KEY" ] || [ -z "$SERVER_PUB" ] || [ -z "$ENDPOINT" ]; then
  echo "Usage: $0 <name> <client-key-file> <server-pub-key> <endpoint-ip> [wg-ip]"
  echo
  echo "  Known names and their IPs:"
  echo "    laptop → 10.8.0.2"
  echo "    mobile → 10.8.0.3"
  echo "    <any>  → specify the WG IP as the 5th argument"
  echo
  echo "  bash scripts/make-config.sh laptop secrets/laptop.key '<server_pub>' 1.2.3.4"
  echo "  bash scripts/make-config.sh mobile secrets/mobile.key '<server_pub>' 1.2.3.4"
  echo "  bash scripts/make-config.sh ipad secrets/ipad.key '<server_pub>' 1.2.3.4 10.8.0.4"
  exit 1
fi

CLIENT_PRIV=$(cat "$CLIENT_KEY")
: "${WG_PORT:=51820}"
: "${CLIENT_DNS:=1.1.1.1}"
: "${CLIENT_MTU:=}"

case "$NAME" in
  laptop) CLIENT_IP="${CLIENT_IP:-10.8.0.2}" ;;
  mobile) CLIENT_IP="${CLIENT_IP:-10.8.0.3}" ;;
  *)
    if [ -z "$CLIENT_IP" ]; then
      echo "Error: for '$NAME' you must provide the WG IP as the 5th argument."
      exit 1
    fi
    ;;
esac

OUTPUT="${NAME}.conf"
cat > "$OUTPUT" <<EOF
[Interface]
PrivateKey = ${CLIENT_PRIV}
Address = ${CLIENT_IP}/32
DNS = ${CLIENT_DNS}
${CLIENT_MTU:+MTU = ${CLIENT_MTU}}

[Peer]
PublicKey = ${SERVER_PUB}
Endpoint = ${ENDPOINT}:${WG_PORT}
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
chmod 600 "$OUTPUT"

echo "Wrote: $OUTPUT"
echo "Import this into the WireGuard client on your $NAME."

if [ "$NAME" = "mobile" ]; then
  echo
  echo "Or scan this QR code in the WireGuard app:"
  qrencode -t ansiutf8 < "$OUTPUT"
fi
