terraform {
  backend "s3" {
    bucket         = "iykeori-terraform-remote-state"
    key            = "nest/ecs-module/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-state-lock"
    profile        = "iykeori"
  }
}
