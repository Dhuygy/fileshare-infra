terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0"
    }
  }
  # 1.17.3 is de latest version beginnen te maken op 04/12/26
  required_version = "1.17.3"
}
