# Terraform — OCI VPN

## Apply

```bash
terraform init
terraform plan -out pvpn.tfplan
terraform apply pvpn.tfplan
```

After apply, Terraform outputs the reserved public IP. Use it for the next step.

## Setup WireGuard

Run the setup script (replaces the manual Phase 2 from PLAN.md):

```bash
SSH_HOST=$(terraform output -raw reserved_public_ip) bash ../../scripts/setup-wireguard.sh
```

This SSHs into the VM, installs WireGuard, generates all keys, writes configs, and starts the service. It prints the laptop config and a mobile QR code.

## Client configs

- **Laptop:** `scp ubuntu@$(terraform output -raw reserved_public_ip):/root/wg-clients/laptop.conf .` and import into the WireGuard client.
- **Mobile:** scan the QR code printed by the setup script in the WireGuard app.

## Destroy

```bash
terraform destroy
```
