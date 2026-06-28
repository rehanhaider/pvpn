# Implementation Plan — Private On-Demand WireGuard VPN on OCI Always Free

**Audience:** an executor LLM with shell access (Terraform + SSH configured) and the ability to SSH into a freshly created VM.
**Goal:** stand up a personal WireGuard VPN on Oracle Cloud Infrastructure (OCI) Always Free that the human turns on/off per device (laptop + phone), used occasionally, at **zero cost**.

---

## 0. How to use this document

1. The **human** fills in the *Decisions* table in §1 and confirms the *Parameters* in §2.
2. The **executor** reads §1–§2, then performs **Phase 0 → Phase 6 in order**.
3. Stop at every **⛔ CHECKPOINT** and get explicit human confirmation before continuing.
4. Run every **✅ VERIFY** step; do not proceed if it fails — jump to the matching entry in *Appendix A: Troubleshooting*.
5. Treat *Appendix B: Guardrails* as hard rules.

This plan assumes **single-stack WireGuard** (no Docker, no wg-easy, no Pi-hole) — the right amount of machinery for two static peers. The server is IPv4-only; client configs route **both** `0.0.0.0/0` and `::/0` so the app blackholes any IPv6 traffic, preventing leaks on networks that hand out IPv6 (common on Airtel mobile).

---

## 1. Decisions required from the human (fill before execution)

| #   | Decision                   | Options                                                                                                                                                                | Default / Recommendation                                                                     | Chosen                                       |
| --- | -------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- | -------------------------------------------- |
| D1  | Compute shape              | `VM.Standard.E2.1.Micro` (AMD, always available) **or** `VM.Standard.A1.Flex` (ARM, faster, often capacity-constrained in Ashburn)                                     | **AMD micro** — guaranteed to launch; plenty for occasional use                              | `VM.Standard.E2.1.Micro` (AMD, us-ashburn-1) |
| D2  | OS image                   | Ubuntu 22.04 / Ubuntu 24.04 / Oracle Linux                                                                                                                             | **Ubuntu 24.04** (in-kernel WireGuard, easiest tooling)                                      | ______                                       |
| D3  | Tunnel mode (per device)   | Full tunnel (`0.0.0.0/0`, `::/0`) or split tunnel (specific CIDRs)                                                                                                     | **Full tunnel** for both — simplest, matches "route my traffic when I turn it on"            | ______                                       |
| D4  | Client DNS                 | `1.1.1.1` (Cloudflare) / `9.9.9.9` (Quad9) / other                                                                                                                     | **1.1.1.1**                                                                                  | ______                                       |
| D5  | WireGuard UDP port         | `51820` (standard) or `443` (disguises as HTTPS if the ISP ever blocks it)                                                                                             | **51820** (Airtel does not block it; change only if §Verify fails)                           | ______                                       |
| D6  | Durability vs idle reclaim | Keep account on Always Free (idle VMs can be reclaimed by Oracle) **or** upgrade to Pay-As-You-Go (Always-Free resources stay free, but reclamation no longer applies) | Decide in **Phase 5**; default is to leave on Always Free and accept occasional reclaim risk | ______                                       |

> ⚠️ **Region is fixed.** The OCI *home region* was set at signup and cannot be changed. The executor must use whatever home region the tenancy already has. Confirm it in Phase 0.

---

## 2. Parameters (executor: keep consistent across all phases)

| Name                 | Value                     | Notes                                                                  |
| -------------------- | ------------------------- | ---------------------------------------------------------------------- |
| `WG_PORT`            | `51820`                   | From D5                                                                |
| `WG_SUBNET`          | `10.8.0.0/24`             | The VPN's internal network                                             |
| `SERVER_WG_IP`       | `10.8.0.1`                | WireGuard server (inside tunnel)                                       |
| `LAPTOP_WG_IP`       | `10.8.0.2`                |                                                                        |
| `MOBILE_WG_IP`       | `10.8.0.3`                |                                                                        |
| `CLIENT_DNS`         | `1.1.1.1`                 | From D4                                                                |
| `VCN_CIDR`           | `10.0.0.0/16`             | OCI cloud network                                                      |
| `SUBNET_CIDR`        | `10.0.0.0/24`             | Public subnet                                                          |
| `RESERVED_PUBLIC_IP` | *(Terraform output)*      | The stable endpoint clients dial. **Must be reserved, not ephemeral.** |
| `WAN_IFACE`          | *(discovered in Phase 2)* | The VM's primary NIC, usually `ens3`                                   |

`<angle-bracket>` values are placeholders the executor resolves at runtime from prior step output (OCIDs, IPs). **Never fabricate OCIDs.**

---

## Phase 0 — Pre-flight

**Executor:**
1. Confirm OCI Terraform provider is configured (see `infra/terraform/terraform.tfvars` for the required creds).
2. Fill in `infra/terraform/terraform.tfvars` with your **user OCID**, **tenancy OCID**, **region** (home region, fixed at signup — the tenancy is `us-ashburn-1`), and **fingerprint** from the uploaded API signing key.
3. Confirm `~/.ssh/id_rsa` exists and is in PEM format (already done in this session).
4. **Generate client keypairs locally** — only the **public** keys go to the server; client private keys never leave this machine:
   ```bash
   bash scripts/gen-keys.sh
   ```
   This creates `secrets/laptop.key`, `secrets/laptop.pub`, `secrets/mobile.key`, `secrets/mobile.pub`. The `secrets/` directory is gitignored.
5. Record the client public keys printed by the script — you'll need them in Phase 2.

**⛔ CHECKPOINT 0:** Confirm the region (us-ashburn-1), shape (D1), and that client keys are generated locally before creating resources.

---

## Phase 1 — Terraform (infrastructure-as-code)

All OCI resources are defined in `infra/terraform/main.tf`. Run from the repo root:

```bash
terraform -chdir=infra/terraform init
terraform -chdir=infra/terraform plan -out pvpn.tfplan
terraform -chdir=infra/terraform apply pvpn.tfplan
```

This creates **in a single apply:**
- **VCN** (`10.0.0.0/16`) + **Internet Gateway** + **Route table** (`0.0.0.0/0` → IGW)
- **Security list** — ingress: UDP `WG_PORT` (51820), TCP `22`, ICMP type 3/code 4; egress: all
- **Public subnet** (`10.0.0.0/24`)
- **Compute instance** (shape from D1, Ubuntu 24.04, public key from `~/.ssh/id_rsa.pub`) — cloud-init pre-installs WireGuard packages
- **Reserved (static) public IP** attached to the VNIC — replaces the ephemeral IP. This is the stable endpoint clients dial.

> Why reserved: an ephemeral IP can change on stop/start and silently break every client config. Reserved IPs are free on OCI.

Terraform outputs the reserved public IP on completion.

**⛔ CHECKPOINT 1:** Report the reserved public IP and confirm SSH succeeds before proceeding.

```bash
terraform -chdir=infra/terraform output reserved_public_ip
ssh ubuntu@$(terraform -chdir=infra/terraform output -raw reserved_public_ip) "cloud-init status --wait"
```

---

## Phase 2 — WireGuard server install & configuration

**Executor:** Run the setup script from the repo root. It SSHs into the instance, installs WireGuard, enables forwarding, generates the **server** keypair only, writes the server config with the client **public** keys (which you generated locally in Phase 0), applies the OCI-specific firewall fix, and starts the service.

> ⚠️ Two non-obvious but mandatory fixes are baked into the script:
> - **Local iptables:** OCI's Ubuntu images ship rules that REJECT inbound traffic even after the security list allows it. The `PostUp` lines insert an ACCEPT for `WG_PORT` ahead of the default REJECT.
> - **NAT + forwarding:** `ip_forward=1` plus a `MASQUERADE` rule on `WAN_IFACE` — without these the tunnel connects but no traffic reaches the internet.

```bash
SSH_HOST=$(terraform -chdir=infra/terraform output -raw reserved_public_ip) \
LAPTOP_PUB=$(cat secrets/laptop.pub) \
MOBILE_PUB=$(cat secrets/mobile.pub) \
bash scripts/setup-wireguard.sh
```

The script:
1. SSHs into the VM
2. Ensures WireGuard packages are installed (cloud-init already pre-installed them)
3. Enables `net.ipv4.ip_forward`
4. Generates the **server** keypair on the box (server private key stays there)
5. Writes `/etc/wireguard/wg0.conf` with the client **public** keys
6. Starts `wg-quick@wg0`
7. Prints `wg show` output and the **server public key**

> **Key model:** Laptop and mobile keypairs were generated **locally** in Phase 0. Only the **public** keys were sent to the server. Client private keys never touched the VM. Client configs are assembled in Phase 3.

> `PersistentKeepalive = 25` on the client side keeps the NAT mapping open through Airtel's CGNAT and lets the tunnel re-establish after idle. Keep it.

**✅ VERIFY 2 (on the server, via script output):**
- `systemctl status wg-quick@wg0` is `active (exited)` with no errors.
- `wg show` lists both peers.
- `iptables -L INPUT -n -v | grep 51820` shows the ACCEPT rule.
- `sysctl net.ipv4.ip_forward` returns `1`.

---

## Phase 3 — Assemble and deliver client configs

**Executor:** Assemble each client config **locally** using the client's **private** key (generated in Phase 0, never left this machine), the server **public** key (from Phase 2 script output), and the reserved public IP (from Phase 1 Terraform output).

```bash
# Laptop
bash scripts/make-config.sh laptop \
  secrets/laptop.key \
  '<server_pub_key>' \
  "$(terraform -chdir=infra/terraform output -raw reserved_public_ip)"

# Mobile
bash scripts/make-config.sh mobile \
  secrets/mobile.key \
  '<server_pub_key>' \
  "$(terraform -chdir=infra/terraform output -raw reserved_public_ip)"
```

This produces `laptop.conf` and `mobile.conf` in the current directory. Each config contains:
- `AllowedIPs = 0.0.0.0/0, ::/0` — full tunnel for both IPv4 and IPv6 (the `::/0` blackholes any IPv6 traffic on the device, preventing leaks)
- `PersistentKeepalive = 25` — keeps NAT mappings alive over Airtel's CGNAT

**Deliver:**
- **Laptop:** import `laptop.conf` into the WireGuard client (Windows/macOS app, or `wg-quick up ./laptop.conf` on Linux).
- **Mobile:** the script prints a QR code — scan it in the WireGuard app.

> **Security:** client `.conf` files contain device **private keys**. Store them securely and never commit them to the repo (the `secrets/` directory is gitignored). Once both configs are imported on the devices, consider moving them to a password manager and deleting the local files.

**✅ VERIFY 3:** Both devices show the tunnel imported (not yet necessarily connected).

---

## Phase 4 — End-to-end verification

With the laptop tunnel **toggled ON**, run from the laptop:

1. **Handshake:** server `wg show` shows a recent `latest handshake` for the laptop peer.
2. **Tunnel reachability:** `ping 10.8.0.1` succeeds.
3. **Exit IP is OCI:** `curl -4 https://ifconfig.me` returns `RESERVED_PUBLIC_IP` (full tunnel) — confirms traffic egresses via OCI.
4. **IPv6 leak check:** `curl -6 --connect-timeout 5 https://ifconfig.me` should **fail** (timeout or connection refused). If it returns an IP, IPv6 is leaking outside the tunnel — ensure the client config has `AllowedIPs = 0.0.0.0/0, ::/0`.
5. **DNS works & no leak:** `nslookup example.com` resolves; visit `https://dnsleaktest.com` and confirm the resolver is the chosen DNS / not Airtel's.
6. **Toggle OFF:** `curl -4 https://ifconfig.me` now returns the home/ISP IP — confirms it is genuinely on-demand.
7. Repeat 1–6 on **mobile**.

**⛔ CHECKPOINT 4:** Report all results. Do not proceed to hardening until the VPN works end-to-end on both devices with no IPv6 leak.

---

## Phase 5 — Hardening & durability

1. **SSH lockdown** (only after Phase 4 passes):
   - On the server: disable password auth and root login in `/etc/ssh/sshd_config` (`PasswordAuthentication no`, `PermitRootLogin no`), then `systemctl restart ssh`.
   - **Optional, stronger:** restrict port `22` so the box is reachable only *through* the VPN. In the OCI security list, change the SSH ingress source from `0.0.0.0/0` to `WG_SUBNET` (`10.8.0.0/24`). After this, SSH works only when a VPN tunnel is up. **Do not do this until VPN connectivity is confirmed**, or you can lock yourself out. (Because the home line is CGNAT with a changing address, pinning SSH to a home IP is not a reliable alternative.)
2. **Idle-reclaim decision (D6):** Always-Free instances may be reclaimed by Oracle when they look idle for ~7 days, and an occasional VPN can look exactly that idle. If the human wants it dependable:
   - **Preferred:** upgrade the tenancy to **Pay-As-You-Go**. Always-Free resources remain free, and reclamation no longer applies. (Set a $0 budget alert for peace of mind.)
   - **Or:** keep light periodic activity on the box (e.g. a cron job that does a small outbound transfer) — a workaround, not a guarantee.
3. **Patching:** enable unattended security upgrades: `apt-get install -y unattended-upgrades && dpkg-reconfigure -plow unattended-upgrades`.

**✅ VERIFY 5:** SSH still reachable per the chosen policy; VPN still connects on both devices after the changes.

---

## Phase 6 — Operations reference (for the human, post-handoff)

- **Use it:** toggle the WireGuard tunnel ON on the device when needed, OFF when done. The VM stays running 24/7 (free).
- **Add a device later:** generate a keypair locally (`wg genkey | tee new.key | wg pubkey > new.pub`), then add the peer **without dropping existing tunnels** — SSH in and run:
  ```bash
  wg set wg0 peer <NEW_PUBKEY> allowed-ips 10.8.0.4/32
  ```
  Then add the corresponding `[Peer]` block to `/etc/wireguard/wg0.conf` so it persists across reboots. Assemble the client config locally with `scripts/make-config.sh`.
- **Switch a device to split tunnel:** edit that device's config — change `AllowedIPs` from `0.0.0.0/0, ::/0` to the specific CIDRs you want routed.
- **If the IP ever changes** (shouldn't, since it's reserved): update `Endpoint` in each client config.

### Teardown (to remove everything, no charges)
```bash
terraform -chdir=infra/terraform destroy
```
Confirm in OCI billing that no resources remain. The reserved public IP is released together with the instance.

---

## Appendix A — Troubleshooting (symptom → cause → fix)

| Symptom                                                 | Likely cause                                                       | Fix                                                                                                                |
| ------------------------------------------------------- | ------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------ |
| No handshake; client stuck "connecting"                 | OCI **local iptables** dropping UDP, or security-list rule missing | Confirm `PostUp` INPUT-ACCEPT rule loaded (`iptables -L INPUT -n -v`); confirm security-list UDP `WG_PORT` ingress |
| Handshake OK, but no internet                           | `ip_forward` off or no `MASQUERADE`                                | `sysctl net.ipv4.ip_forward` = 1; verify `iptables -t nat -L POSTROUTING -n -v` shows MASQUERADE on `WAN_IFACE`    |
| `MASQUERADE` on wrong interface                         | WAN auto-detect picked wrong NIC                                   | Re-detect with `ip -o -4 route show to default`; fix `WAN_IFACE` in `wg0.conf`, restart                            |
| Tunnel up, DNS fails / leaks                            | Linux client ignoring `DNS=`                                       | Ensure `openresolv` (or systemd-resolved) installed on Linux client; mobile/desktop apps handle DNS natively       |
| Works on WiFi, not on some networks                     | MTU / fragmentation                                                | Lower client MTU: add `MTU = 1380` under `[Interface]`; keep the ICMP type-3 security-list rule                    |
| Connects then drops after idle                          | NAT mapping expired                                                | Confirm `PersistentKeepalive = 25` in client config                                                                |
| Suspected port blocking on a hostile network            | ISP blocking `51820/udp` (rare on Airtel)                          | Switch `WG_PORT` to `443` (D5) on server, security list, and all client configs                                    |
| Cannot SSH after Phase 5                                | SSH restricted to VPN subnet but VPN is down                       | Bring the tunnel up first; or temporarily re-open `22` to `0.0.0.0/0` in the security list                         |
| Instance vanished                                       | Idle reclaim                                                       | See Phase 5 / D6 — upgrade to PAYG or keep light activity                                                          |
| IPv6 leaking (client IP exposed on v6-enabled networks) | `AllowedIPs` missing `::/0`                                        | Add `::/0` to client config `AllowedIPs`; regenerate with `scripts/make-config.sh`                                 |

## Appendix B — Guardrails (hard rules for the executor)

- **Do NOT** use an ephemeral public IP for the endpoint — Terraform creates a reserved one (Phase 1).
- **Do NOT** skip the local-iptables `PostUp` rules — the security list alone is not enough on OCI.
- **Do NOT** hardcode `WAN_IFACE` without detecting it on the actual instance.
- **Do NOT** restrict SSH to the VPN subnet before Phase 4 passes (lockout risk).
- **Do NOT** transmit `.conf` files or private keys over insecure channels or commit them to any repo.
- **Do NOT** assume specific free-tier quota numbers — read the tenancy's own *Limits, Quotas and Usage* page; figures change.
- **STOP** and ask the human at every ⛔ CHECKPOINT and before deleting any resource.
