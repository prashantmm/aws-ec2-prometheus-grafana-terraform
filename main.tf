terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  type    = string
  default = "ap-south-1"
}

variable "instance_type" {
  type    = string
  default = "t3.small"
}

variable "allowed_cidr" {
  type        = string
  default     = "0.0.0.0/0"
  description = "Restrict to <your-public-ip>/32 for better security"
}

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default_vpc_subnets" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_internet_gateway" "default_igw" {
  filter {
    name   = "attachment.vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

resource "aws_subnet" "fallback_public" {
  count                   = length(data.aws_subnets.default_vpc_subnets.ids) > 0 ? 0 : 1
  vpc_id                  = data.aws_vpc.default.id
  cidr_block              = "172.31.250.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true

  tags = {
    Name = "ec2-prom-grafana-fallback-subnet"
  }
}

resource "aws_route_table" "fallback_public_rt" {
  count  = length(data.aws_subnets.default_vpc_subnets.ids) > 0 ? 0 : 1
  vpc_id = data.aws_vpc.default.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = data.aws_internet_gateway.default_igw.id
  }

  tags = {
    Name = "ec2-prom-grafana-fallback-rt"
  }
}

resource "aws_route_table_association" "fallback_public_rta" {
  count          = length(data.aws_subnets.default_vpc_subnets.ids) > 0 ? 0 : 1
  subnet_id      = aws_subnet.fallback_public[0].id
  route_table_id = aws_route_table.fallback_public_rt[0].id
}

data "aws_ami" "ubuntu_2404" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "aws_security_group" "monitoring_sg" {
  name        = "ec2-prom-grafana-sg"
  description = "Allow SSH, Prometheus, and Grafana access"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_cidr]
  }

  ingress {
    description = "Prometheus UI"
    from_port   = 9090
    to_port     = 9090
    protocol    = "tcp"
    cidr_blocks = [var.allowed_cidr]
  }

  ingress {
    description = "Grafana UI"
    from_port   = 3000
    to_port     = 3000
    protocol    = "tcp"
    cidr_blocks = [var.allowed_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "ec2-prom-grafana-sg"
  }
}

resource "aws_instance" "monitoring_host" {
  ami                         = data.aws_ami.ubuntu_2404.id
  instance_type               = var.instance_type
  subnet_id                   = length(data.aws_subnets.default_vpc_subnets.ids) > 0 ? data.aws_subnets.default_vpc_subnets.ids[0] : aws_subnet.fallback_public[0].id
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.monitoring_sg.id]
  user_data                   = file("${path.module}/user_data.sh")

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
  }

  tags = {
    Name = "ec2-prometheus-grafana-mini"
  }

  depends_on = [aws_route_table_association.fallback_public_rta]
}

output "instance_public_ip" {
  value = aws_instance.monitoring_host.public_ip
}

output "prometheus_url" {
  value = "http://${aws_instance.monitoring_host.public_ip}:9090"
}

output "grafana_url" {
  value = "http://${aws_instance.monitoring_host.public_ip}:3000"
}