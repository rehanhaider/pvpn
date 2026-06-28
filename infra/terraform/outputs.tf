output "reserved_public_ip" {
  description = "Stable public IPv4 address for the VPN endpoint."
  value       = oci_core_public_ip.vpn_reserved.ip_address
}

output "ssh_command" {
  description = "SSH command to connect to the VPN instance."
  value       = "ssh ubuntu@${oci_core_public_ip.vpn_reserved.ip_address}"
}

output "wireguard_endpoint" {
  description = "WireGuard endpoint for client configs."
  value       = "${oci_core_public_ip.vpn_reserved.ip_address}:${var.wg_port}"
}
