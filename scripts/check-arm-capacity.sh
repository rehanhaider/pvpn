#!/usr/bin/env bash
set -euo pipefail

# Checks if OCI has A1.Flex (ARM) capacity by trying to launch
# a minimal instance via the OCI API. If capacity exists, the
# instance is immediately terminated.

TF_DIR="$(cd "$(dirname "$0")/../infra/terraform" && pwd)"
TFVARS="$TF_DIR/terraform.tfvars"

# Read OCI config from terraform variables
parse_tfvar() { grep -E "^[[:space:]]*$1[[:space:]]*=" "$TFVARS" | sed 's/.*=[[:space:]]*"\(.*\)"/\1/'; }
oci_user_ocid=$(parse_tfvar oci_user_ocid)
oci_tenancy_ocid=$(parse_tfvar oci_tenancy_ocid)
oci_fingerprint=$(parse_tfvar oci_fingerprint)
oci_region=$(parse_tfvar oci_region)
compartment_ocid=$(parse_tfvar compartment_ocid || true)
COMPARTMENT="${compartment_ocid:-$oci_tenancy_ocid}"
REGION="${oci_region:-us-ashburn-1}"
PRIV_KEY="${OCI_PRIVATE_KEY:-$HOME/.ssh/id_rsa}"
AD_INDEX="${1:-0}"

# Get the subnet ID from terraform state
SUBNET_ID=$(terraform -chdir="$TF_DIR" show -json 2>/dev/null \
  | python3 -c "
import sys, json
try:
    state = json.load(sys.stdin)
    for r in state.get('values', {}).get('root_module', {}).get('resources', []):
        if r.get('type') == 'oci_core_subnet':
            print(r.get('values', {}).get('id', ''))
except: pass
" 2>/dev/null || true)

echo "=== Checking A1.Flex capacity in ${REGION} ==="
echo

# Get latest Ubuntu ARM image ID (public endpoint to avoid auth)
fetch_image_id() {
  curl -sfL \
    "https://iaas.${REGION}.oraclecloud.com/20160918/images?operatingSystem=Canonical+Ubuntu&operatingSystemVersion=24.04&shape=VM.Standard.A1.Flex&sortBy=TIMECREATED&sortOrder=DESC" \
    -H "user-agent: capacity-check" 2>/dev/null \
  | python3 -c "
import sys, json
try:
    data = json.load(sys.stdin).get('data', [{}])[0]
    print(data.get('id', ''))
except: pass
" 2>/dev/null || true
}

IMAGE_ID=$(fetch_image_id)
if [ -z "$IMAGE_ID" ]; then
  IMAGE_ID="ocid1.image.oc1.iad.aaaaaaaaioyy7je3vndsccly24frkfptl5lggvyupubg74awcf2gmua7k3ra"
  echo "  (using fallback image ID: ${IMAGE_ID})"
fi

# Get availability domains
fetch_ads() {
  curl -sfL \
    "https://iaas.${REGION}.oraclecloud.com/20160918/availabilityDomains?compartmentId=${COMPARTMENT}" \
    -H "user-agent: capacity-check" 2>/dev/null \
  | python3 -c "
import sys, json
for a in json.load(sys.stdin).get('data', []):
    print(a['name'])
" 2>/dev/null || true
}

ADS=$(fetch_ads)
if [ -z "$ADS" ]; then
  ADS="SPLu:US-ASHBURN-AD-1
SPLu:US-ASHBURN-AD-2
SPLu:US-ASHBURN-AD-3"
fi

# Build minimal launch body
build_body() {
  local AD="$1"
  cat <<EOF
{
  "compartmentId": "${COMPARTMENT}",
  "shape": "VM.Standard.A1.Flex",
  "shapeConfig": {
    "ocpus": 1,
    "memoryInGBs": 6
  },
  "sourceDetails": {
    "sourceType": "image",
    "imageId": "${IMAGE_ID}"
  },
  "availabilityDomain": "${AD}",
  "displayName": "pvpn-capacity-check",
  "subnetId": "${SUBNET_ID}",
  "assignPublicIp": false
}
EOF
}

sign_and_send() {
  local AD="$1"
  local BODY=$(build_body "$AD")
  local DATE=$(date -u +"%a, %d %b %Y %H:%M:%S %Z")
  local HOST="iaas.${REGION}.oraclecloud.com"
  local URL_PATH="/20160918/instances"
  local CT="application/json"
  local SHA256=$(printf '%s' "$BODY" | openssl dgst -sha256 -binary | openssl base64 | tr -d '\n')
  local CLEN=$(printf '%s' "$BODY" | wc -c)

  local SIG_FILE=$(mktemp)
  printf "date: %s\n(request-target): post %s\nhost: %s\ncontent-type: %s\ncontent-length: %s\nx-content-sha256: %s" \
    "$DATE" "$URL_PATH" "$HOST" "$CT" "$CLEN" "$SHA256" > "$SIG_FILE"

  local SIG=$(openssl dgst -sha256 -sign "$PRIV_KEY" < "$SIG_FILE" | openssl base64 | tr -d '\n' 2>/dev/null || true)
  rm -f "$SIG_FILE"

  if [ -z "$SIG" ]; then
    echo "SIGNING_FAILED" >&2
    return 1
  fi

  local KEY_ID="${oci_tenancy_ocid}/${oci_user_ocid}/${oci_fingerprint}"
  local AUTH="Signature keyId=\"${KEY_ID}\",algorithm=\"rsa-sha256\",headers=\"date (request-target) host content-type content-length x-content-sha256\",signature=\"${SIG}\""

  curl -sL -X POST "https://${HOST}${URL_PATH}" \
    -H "host: ${HOST}" \
    -H "date: ${DATE}" \
    -H "content-type: ${CT}" \
    -H "content-length: ${CLEN}" \
    -H "x-content-sha256: ${SHA256}" \
    -H "Authorization: ${AUTH}" \
    -d "$BODY" 2>&1
}

terminate_instance() {
  local INST_ID="$1"
  local DATE=$(date -u +"%a, %d %b %Y %H:%M:%S %Z")
  local HOST="iaas.${REGION}.oraclecloud.com"
  local URL_PATH="/20160918/instances/${INST_ID}?preserveBootVolume=false"
  local CT="application/json"
  local SHA256=$(printf '' | openssl dgst -sha256 -binary | openssl base64 | tr -d '\n')
  local CLEN=0

  local SIG_FILE=$(mktemp)
  printf "date: %s\n(request-target): delete %s\nhost: %s\ncontent-type: %s\ncontent-length: %s\nx-content-sha256: %s" \
    "$DATE" "$URL_PATH" "$HOST" "$CT" "$CLEN" "$SHA256" > "$SIG_FILE"
  local SIG=$(openssl dgst -sha256 -sign "$PRIV_KEY" < "$SIG_FILE" | openssl base64 | tr -d '\n')
  rm -f "$SIG_FILE"

  local KEY_ID="${oci_tenancy_ocid}/${oci_user_ocid}/${oci_fingerprint}"
  local AUTH="Signature keyId=\"${KEY_ID}\",algorithm=\"rsa-sha256\",headers=\"date (request-target) host content-type content-length x-content-sha256\",signature=\"${SIG}\""

  curl -sL -X DELETE "https://${HOST}${URL_PATH}" \
    -H "host: ${HOST}" \
    -H "date: ${DATE}" \
    -H "content-type: ${CT}" \
    -H "content-length: ${CLEN}" \
    -H "x-content-sha256: ${SHA256}" \
    -H "Authorization: ${AUTH}" >/dev/null 2>&1
}

FOUND=0
FOUND_AD=""
FOUND_AD_IDX=-1
AD_LIST=()
while IFS= read -r ad; do
  [ -n "$ad" ] && AD_LIST+=("$ad")
done <<< "$ADS"

for i in "${!AD_LIST[@]}"; do
  AD="${AD_LIST[$i]}"
  printf "  %-40s " "[$AD]"

  RESULT=$(sign_and_send "$AD" 2>&1 || true)

  INST_ID=$(echo "$RESULT" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    if isinstance(d, dict) and d.get('id','').startswith('ocid1.instance'):
        print(d['id'])
except: pass
" 2>/dev/null || true)

  if [ -n "$INST_ID" ]; then
    echo "AVAILABLE"
    echo "  >>> Terminating test instance..."
    terminate_instance "$INST_ID"
    echo "  >>> Terminated."
    FOUND=1
    FOUND_AD="$AD"
    FOUND_AD_IDX=$i
    break
  fi

  if echo "$RESULT" | grep -qi "out of host capacity"; then
    echo "NO CAPACITY"
  else
    ERROR_MSG=$(echo "$RESULT" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    msg = d.get('message','') or str(d)[:80]
    print(msg)
except: print(str(sys.stdin.read())[:80])
" 2>/dev/null || echo "UNKNOWN")
    echo "ERROR: ${ERROR_MSG}"
  fi
done

echo
if [ "$FOUND" -eq 0 ]; then
  echo "✗ A1.Flex capacity is NOT available in ${REGION} right now."
  echo "  Try again later, or check a different region."
  exit 1
fi

# ── Capacity found — upgrade automatically ──────────────────────────

echo "✓ Capacity found in AD index ${FOUND_AD_IDX}"
echo ">>> Upgrading VM to VM.Standard.A1.Flex..."
echo

# Update tfvars with A1.Flex shape + AD
sed -i \
  's/instance_shape[[:space:]]*=.*/instance_shape           = "VM.Standard.A1.Flex"/' \
  "$TFVARS"
sed -i \
  's/#[[:space:]]*instance_ocpus[[:space:]]*=.*/instance_ocpus           = 2/' \
  "$TFVARS"
sed -i \
  's/#[[:space:]]*instance_memory_in_gbs[[:space:]]*=.*/instance_memory_in_gbs   = 12/' \
  "$TFVARS"
if grep -q '^availability_domain_index' "$TFVARS"; then
  sed -i "s/availability_domain_index[[:space:]]*=.*/availability_domain_index = ${FOUND_AD_IDX}/" "$TFVARS"
else
  echo "availability_domain_index = ${FOUND_AD_IDX}" >> "$TFVARS"
fi

echo "  Updated terraform.tfvars with A1.Flex (AD index ${FOUND_AD_IDX})"
echo "  Running terraform apply..."
echo

terraform -chdir="$TF_DIR" apply -auto-approve || {
  echo "  ERROR: terraform apply failed. Reverting tfvars..."
  sed -i 's/instance_shape[[:space:]]*=.*/instance_shape                 = "VM.Standard.E2.1.Micro"/' "$TFVARS"
  sed -i 's/instance_ocpus[[:space:]]*=.*/# instance_ocpus         = null/' "$TFVARS"
  sed -i 's/instance_memory_in_gbs[[:space:]]*=.*/# instance_memory_in_gbs = null/' "$TFVARS"
  sed -i '/^availability_domain_index/d' "$TFVARS"
  exit 1
}

echo
echo ">>> New VM is provisioning. Waiting for SSH..."
IP=""

for i in $(seq 1 30); do
  sleep 10
  IP=$(terraform -chdir="$TF_DIR" output -raw reserved_public_ip 2>/dev/null || echo "")
  [ -z "$IP" ] && continue
  ssh-keygen -f "$HOME/.ssh/known_hosts" -R "$IP" 2>/dev/null || true
  if ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "ubuntu@$IP" -- "cloud-init status --wait" 2>/dev/null; then
    echo "  Cloud-init finished."
    break
  fi
  IP=""
done

if [ -z "$IP" ]; then
  echo "  ERROR: VM did not become reachable within 5 minutes."
  echo "  Check the OCI console. Terraform state is set to A1.Flex."
  exit 1
fi

echo
echo ">>> Restoring WireGuard VPN config..."

source "$(dirname "$0")/wg-backup.sh"

ssh -o StrictHostKeyChecking=accept-new "ubuntu@$IP" -- sudo bash -s -- \
  "$SERVER_PRIVATE_KEY" "$LAPTOP_PUBKEY" "$MOBILE_PUBKEY" <<'REMOTE'
set -euo pipefail
SERVER_PRIV=$1; LAPTOP_PUB=$2; MOBILE_PUB=$3
WG_PORT=51820
WAN_IFACE=$(ip -o -4 route show to default | awk '{print $5}' | head -n1)
umask 077; mkdir -p /etc/wireguard/keys
cat >/etc/wireguard/wg0.conf <<EOF
[Interface]
Address = 10.8.0.1/24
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
AllowedIPs = 10.8.0.2/32
[Peer]
# Mobile
PublicKey = ${MOBILE_PUB}
AllowedIPs = 10.8.0.3/32
EOF
chmod 600 /etc/wireguard/wg0.conf
systemctl enable wg-quick@wg0
systemctl restart wg-quick@wg0
REMOTE

echo
echo "===== UPGRADE COMPLETE ====="
echo "  IP:       ${IP}"
echo "  Shape:    VM.Standard.A1.Flex (2 OCPU, 12 GB)"
echo "  Docker:   installed"
echo "  WireGuard: restored (same keys, same peers)"
echo
echo "Your client configs (laptop.conf / mobile.conf) still work as-is."
