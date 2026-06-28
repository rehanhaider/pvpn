variable "oci_user_ocid" {
  description = "OCID of the OCI user with API access."
  type        = string
  sensitive   = true
}

variable "oci_tenancy_ocid" {
  description = "OCID of the OCI tenancy."
  type        = string
  sensitive   = true
}

variable "oci_region" {
  description = "OCI home region identifier (e.g. us-ashburn-1)."
  type        = string
}

variable "oci_fingerprint" {
  description = "Fingerprint of the API signing key uploaded to OCI Console."
  type        = string
  sensitive   = true
}

variable "oci_private_key_path" {
  description = "Path to the RSA private key in PEM format for OCI API signing."
  type        = string
  default     = "~/.ssh/id_rsa"
}

variable "compartment_ocid" {
  description = "OCID of the compartment to deploy into. Defaults to root/tenancy OCID."
  type        = string
  default     = null
}

variable "instance_shape" {
  description = "OCI instance shape. VM.Standard.E2.1.Micro (AMD, always available, 1 GB RAM) or VM.Standard.A1.Flex (ARM, up to 4 OCPU + 24 GB on PAYG; Always Free equivalent is 2 OCPU + 12 GB, capacity-dependent)."
  type        = string
  default     = "VM.Standard.E2.1.Micro"
}

variable "instance_ocpus" {
  description = "Number of OCPUs for flexible shapes (VM.Standard.A1.Flex). Set to null for fixed shapes."
  type        = number
  default     = null
}

variable "instance_memory_in_gbs" {
  description = "Memory in GB for flexible shapes (VM.Standard.A1.Flex). Set to null for fixed shapes."
  type        = number
  default     = null
}

variable "availability_domain_index" {
  description = "Index into the region's availability domains (0, 1, 2)."
  type        = number
  default     = 0
}

variable "wg_port" {
  description = "WireGuard UDP listen port."
  type        = number
  default     = 51820
}
