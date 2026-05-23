variable "aws_region" {
  description = "AWS region for the deployment."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix for all resource names."
  type        = string
  default     = "distributed-ai-inference"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.42.0.0/16"
}

variable "public_subnet_cidr" {
  description = "CIDR block for the public subnet (API gateway)."
  type        = string
  default     = "10.42.1.0/24"
}

variable "private_subnet_cidr" {
  description = "CIDR block for the private subnet (engine + workers)."
  type        = string
  default     = "10.42.2.0/24"
}

variable "allowed_ssh_cidr" {
  description = "CIDR block allowed to SSH into instances."
  type        = string
  default     = "0.0.0.0/0"
}

variable "instance_type" {
  description = "EC2 instance type for all machines."
  type        = string
  default     = "t3.small"
}

variable "key_name" {
  description = "Existing AWS key pair name for SSH access."
  type        = string
}

variable "repo_url" {
  description = "Git URL that instances clone during bootstrap."
  type        = string
}

variable "repo_ref" {
  description = "Git branch/tag/commit checked out during bootstrap."
  type        = string
  default     = "main"
}

variable "api_port" {
  description = "Public JSON API port."
  type        = number
  default     = 8080
}
