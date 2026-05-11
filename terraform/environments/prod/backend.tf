terraform {
  backend "s3" {
    bucket = "petclinic-terraform-state-338593158888"

    key    = "petclinic/prod/terraform.tfstate"
    region = "us-east-1"

    encrypt      = true
    use_lockfile = true
  }
}
