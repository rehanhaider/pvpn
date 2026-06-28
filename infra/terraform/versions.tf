terraform {
  required_version = ">= 1.15.0"

  backend "oci" {
    bucket           = "pvpn-tfstate"
    namespace        = "idnigofzhxtl"
    region           = "us-ashburn-1"
    tenancy_ocid     = "ocid1.tenancy.oc1..aaaaaaaagsys2sppitlfpefwiobviv7vs2cmcbrtg3th457pao22dx45urea"
    user_ocid        = "ocid1.user.oc1..aaaaaaaamftvwptrfgoxx37z6hhpfe62dqufq3jmtb3gwtcoq6uiia2yb3dq"
    fingerprint      = "24:dd:14:b7:68:c8:5e:47:d9:15:e4:da:03:03:fd:20"
    private_key_path = "~/.ssh/id_rsa"
  }

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 8.0, < 9.0"
    }
  }
}

provider "oci" {
  user_ocid        = var.oci_user_ocid
  tenancy_ocid     = var.oci_tenancy_ocid
  region           = var.oci_region
  fingerprint      = var.oci_fingerprint
  private_key_path = var.oci_private_key_path
}
