#!/usr/bin/env bash
set -euo pipefail

SECRETS_DIR="${1:-secrets}"
mkdir -p "$SECRETS_DIR"

for CLIENT in laptop mobile; do
  KEY="$SECRETS_DIR/${CLIENT}.key"
  PUB="$SECRETS_DIR/${CLIENT}.pub"
  if [ -f "$KEY" ]; then
    echo "Exists: $KEY — skipping (re-run with 'rm $KEY' to regenerate)"
    continue
  fi
  wg genkey | tee "$KEY" | wg pubkey > "$PUB"
  chmod 600 "$KEY"
  echo "Created: $KEY + $PUB"
done

echo
echo "Client pubkeys (pass these to setup-wireguard.sh):"
echo "  LAPTOP_PUB=$(cat "$SECRETS_DIR/laptop.pub")"
echo "  MOBILE_PUB=$(cat "$SECRETS_DIR/mobile.pub")"
