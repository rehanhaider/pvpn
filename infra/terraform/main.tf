locals {
  compartment_id = var.compartment_ocid != null ? var.compartment_ocid : var.oci_tenancy_ocid
  ssh_public_key = file(pathexpand("~/.ssh/id_rsa.pub"))
}

# ── Data sources ─────────────────────────────────────────────────────

data "oci_identity_availability_domains" "ads" {
  compartment_id = local.compartment_id
}

data "oci_core_images" "ubuntu" {
  compartment_id           = local.compartment_id
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = var.instance_shape
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

# ── VCN ──────────────────────────────────────────────────────────────

resource "oci_core_vcn" "vpn" {
  compartment_id = local.compartment_id
  display_name   = "pvpn-vcn"
  cidr_blocks    = ["10.0.0.0/16"]
  dns_label      = "pvpn"
}

resource "oci_core_internet_gateway" "vpn" {
  compartment_id = local.compartment_id
  display_name   = "pvpn-igw"
  vcn_id         = oci_core_vcn.vpn.id
  enabled        = true
}

resource "oci_core_route_table" "vpn" {
  compartment_id = local.compartment_id
  display_name   = "pvpn-rt"
  vcn_id         = oci_core_vcn.vpn.id

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.vpn.id
  }
}

resource "oci_core_security_list" "vpn" {
  compartment_id = local.compartment_id
  display_name   = "pvpn-sl"
  vcn_id         = oci_core_vcn.vpn.id

  egress_security_rules {
    destination = "0.0.0.0/0"
    protocol    = "all"
  }

  ingress_security_rules {
    protocol = "17"
    source   = "0.0.0.0/0"

    udp_options {
      min = var.wg_port
      max = var.wg_port
    }
  }

  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"

    tcp_options {
      min = 22
      max = 22
    }
  }

  ingress_security_rules {
    protocol = "1"
    source   = "0.0.0.0/0"

    icmp_options {
      type = 3
      code = 4
    }
  }
}

resource "oci_core_subnet" "vpn" {
  compartment_id    = local.compartment_id
  display_name      = "pvpn-subnet"
  vcn_id            = oci_core_vcn.vpn.id
  cidr_block        = "10.0.0.0/24"
  dns_label         = "public"
  route_table_id    = oci_core_route_table.vpn.id
  security_list_ids = [oci_core_security_list.vpn.id]

  prohibit_public_ip_on_vnic = false
}

# ── Compute instance ────────────────────────────────────────────────

resource "oci_core_instance" "vpn" {
  compartment_id      = local.compartment_id
  display_name        = "pvpn"
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[var.availability_domain_index].name

  shape = var.instance_shape

  dynamic "shape_config" {
    for_each = var.instance_ocpus != null ? [1] : []
    content {
      ocpus         = var.instance_ocpus
      memory_in_gbs = var.instance_memory_in_gbs
    }
  }

  source_details {
    source_type = "image"
    source_id   = data.oci_core_images.ubuntu.images[0].id
  }

  create_vnic_details {
    subnet_id                 = oci_core_subnet.vpn.id
    display_name              = "pvpn-vnic"
    assign_public_ip          = false
    assign_private_dns_record = true
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
    user_data = base64encode(<<-EOF
      #cloud-config
      packages:
        - wireguard
        - wireguard-tools
        - qrencode
        - iptables
        - systemd-resolved
      write_files:
        - path: /etc/sysctl.d/99-wireguard.conf
          content: |
            net.ipv4.ip_forward = 1
          permissions: '0644'
      runcmd:
        - sysctl --system
    EOF
    )
  }
}

# ── Object Storage (state backend) ──────────────────────────────────

data "oci_objectstorage_namespace" "ns" {
  compartment_id = local.compartment_id
}

resource "oci_objectstorage_bucket" "tfstate" {
  compartment_id = local.compartment_id
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = "pvpn-tfstate"
  access_type    = "NoPublicAccess"
  versioning     = "Enabled"

  freeform_tags = {
    "project" = "pvpn"
    "purpose" = "terraform-state"
  }
}

# ── Reserved public IP ──────────────────────────────────────────────

data "oci_core_vnic_attachments" "vpn_vnics" {
  compartment_id = local.compartment_id
  instance_id    = oci_core_instance.vpn.id
}

data "oci_core_vnic" "vpn_primary_vnic" {
  vnic_id = data.oci_core_vnic_attachments.vpn_vnics.vnic_attachments[0].vnic_id
}

data "oci_core_private_ips" "vpn_primary" {
  vnic_id = data.oci_core_vnic.vpn_primary_vnic.id
}

resource "oci_core_public_ip" "vpn_reserved" {
  compartment_id = local.compartment_id
  display_name   = "pvpn-reserved-ip"
  lifetime       = "RESERVED"
  private_ip_id  = data.oci_core_private_ips.vpn_primary.private_ips[0].id
}
