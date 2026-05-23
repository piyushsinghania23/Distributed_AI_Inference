data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  name_prefix = var.project_name
  common_tags = {
    Project   = var.project_name
    ManagedBy = "terraform"
  }

  worker_roles = {
    "model-worker"  = "bootstrap-model-worker.sh"
    "caller-worker" = "bootstrap-caller-worker.sh"
    "state-worker"  = "bootstrap-state-worker.sh"
  }
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpc"
  })
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-igw"
  })
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-subnet"
    Tier = "public"
  })
}

resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.private_subnet_cidr
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = false

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-private-subnet"
    Tier = "private"
  })
}

resource "aws_eip" "nat" {
  domain = "vpc"
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-nat-eip"
  })
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-nat"
  })

  depends_on = [aws_internet_gateway.main]
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-rt"
  })
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-private-rt"
  })
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

resource "aws_security_group" "api_gateway" {
  name        = "${local.name_prefix}-api-sg"
  description = "Public ingress for API gateway only."
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "JSON API"
    from_port   = var.api_port
    to_port     = var.api_port
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ssh_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-api-sg"
  })
}

resource "aws_security_group" "workers" {
  name        = "${local.name_prefix}-workers-sg"
  description = "Private worker nodes with no public ingress."
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "SSH from API gateway VM"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    security_groups = [
      aws_security_group.api_gateway.id
    ]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-workers-sg"
  })
}

resource "aws_security_group" "engine" {
  name        = "${local.name_prefix}-engine-sg"
  description = "Private engine accepts RPC mesh traffic only from known nodes."
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "Engine websocket port"
    from_port   = 49134
    to_port     = 49134
    protocol    = "tcp"
    security_groups = [
      aws_security_group.workers.id,
      aws_security_group.api_gateway.id
    ]
  }

  ingress {
    description = "SSH from API gateway VM"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    security_groups = [
      aws_security_group.api_gateway.id
    ]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-engine-sg"
  })
}

resource "aws_instance" "engine" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.engine.id]
  key_name               = var.key_name
  associate_public_ip_address = false

  user_data = templatefile("${path.module}/templates/user_data.sh.tmpl", {
    role      = "engine"
    repo_url  = var.repo_url
    repo_ref  = var.repo_ref
    engine_url = ""
    api_port  = var.api_port
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-engine"
    Role = "engine"
  })
}

resource "aws_instance" "workers" {
  for_each = local.worker_roles

  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.workers.id]
  key_name               = var.key_name
  associate_public_ip_address = false

  user_data = templatefile("${path.module}/templates/user_data.sh.tmpl", {
    role      = each.key
    repo_url  = var.repo_url
    repo_ref  = var.repo_ref
    engine_url = "ws://${aws_instance.engine.private_ip}:49134"
    api_port  = var.api_port
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-${each.key}"
    Role = each.key
  })
}

resource "aws_instance" "api_gateway" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.api_gateway.id]
  key_name               = var.key_name
  associate_public_ip_address = true

  user_data = templatefile("${path.module}/templates/user_data.sh.tmpl", {
    role      = "api-gateway"
    repo_url  = var.repo_url
    repo_ref  = var.repo_ref
    engine_url = "ws://${aws_instance.engine.private_ip}:49134"
    api_port  = var.api_port
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-api-gateway"
    Role = "api-gateway"
  })
}
