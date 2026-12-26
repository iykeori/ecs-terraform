provider "aws" {
  region  = "us-east-1"
  profile = "iykeori"

  default_tags {
    tags = {
      "Automation"  = "terraform"
      "Project"     = "nest"
      "Environment" = "dev"
    }
  }
}
