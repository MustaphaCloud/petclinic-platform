# ─── VPC ────────────────────────────────────────────────────────────────────

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-vpc"
  })
}

# ─── Internet Gateway ────────────────────────────────────────────────────────

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-igw"
  })
}

# ─── Public Subnets ──────────────────────────────────────────────────────────

resource "aws_subnet" "public" {
  count             = length(var.public_subnet_cidrs)
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.public_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  map_public_ip_on_launch = true

  tags = merge(var.tags, {
    Name                                                      = "${var.project}-${var.environment}-public-${count.index + 1}"
    "kubernetes.io/cluster/${var.project}-${var.environment}" = "shared"
    "kubernetes.io/role/elb"                                  = "1"
  })
}

# ─── Route Table ─────────────────────────────────────────────────────────────

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-public-rt"
  })
}

resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ─── Security Groups ─────────────────────────────────────────────────────────
# All resources are in public subnets (ADR-0001). Security groups are the
# primary access control boundary — treat them like firewall rules.

resource "aws_security_group" "alb" {
  name        = "${var.project}-${var.environment}-alb-sg"
  description = "ALB: HTTP/HTTPS ingress from internet, egress to EKS nodes"
  vpc_id      = aws_vpc.main.id

  # revoke_rules_on_delete prevents dependency errors when this SG is
  # referenced by another SG that is destroyed in the same plan.
  revoke_rules_on_delete = true

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-alb-sg"
  })
}

resource "aws_security_group" "eks_cluster" {
  name        = "${var.project}-${var.environment}-cluster-sg"
  description = "EKS control plane: API server access from worker nodes"
  vpc_id      = aws_vpc.main.id

  revoke_rules_on_delete = true

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-cluster-sg"
  })
}

resource "aws_security_group" "eks_node" {
  name        = "${var.project}-${var.environment}-node-sg"
  description = "EKS worker nodes: inter-node, cluster control plane, ALB target"
  vpc_id      = aws_vpc.main.id

  revoke_rules_on_delete = true

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-node-sg"
  })
}

resource "aws_security_group" "rds" {
  name        = "${var.project}-${var.environment}-rds-sg"
  description = "RDS MySQL: ingress from EKS nodes only"
  vpc_id      = aws_vpc.main.id

  revoke_rules_on_delete = true

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-rds-sg"
  })
}

# ─── ALB Security Group Rules ────────────────────────────────────────────────

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
  description       = "HTTP from internet"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-alb-http-in" })
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "HTTPS from internet"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-alb-https-in" })
}

resource "aws_vpc_security_group_egress_rule" "alb_to_nodeport" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.eks_node.id
  from_port                    = 30000
  to_port                      = 32767
  ip_protocol                  = "tcp"
  description                  = "To EKS nodes NodePort range (ALB target group)"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-alb-nodeport-out" })
}

resource "aws_vpc_security_group_egress_rule" "alb_healthcheck_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.eks_node.id
  from_port                    = 8080
  to_port                      = 8080
  ip_protocol                  = "tcp"
  description                  = "Health checks to EKS nodes on port 8080"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-alb-healthcheck-out" })
}

# ─── EKS Cluster SG Rules ────────────────────────────────────────────────────

resource "aws_vpc_security_group_ingress_rule" "cluster_from_nodes_443" {
  security_group_id            = aws_security_group.eks_cluster.id
  referenced_security_group_id = aws_security_group.eks_node.id
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
  description                  = "API server (443) from worker nodes"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-cluster-apiserver-in" })
}

resource "aws_vpc_security_group_egress_rule" "cluster_all_outbound" {
  security_group_id = aws_security_group.eks_cluster.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "All outbound traffic"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-cluster-all-out" })
}

# ─── EKS Node SG Rules ───────────────────────────────────────────────────────

resource "aws_vpc_security_group_ingress_rule" "node_all_from_cluster" {
  security_group_id            = aws_security_group.eks_node.id
  referenced_security_group_id = aws_security_group.eks_cluster.id
  ip_protocol                  = "-1"
  description                  = "All traffic from EKS cluster SG (control plane)"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-node-from-cluster-in" })
}

resource "aws_vpc_security_group_ingress_rule" "node_all_from_self" {
  security_group_id            = aws_security_group.eks_node.id
  referenced_security_group_id = aws_security_group.eks_node.id
  ip_protocol                  = "-1"
  description                  = "Inter-node communication (self-reference)"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-node-self-in" })
}

resource "aws_vpc_security_group_ingress_rule" "node_kubelet_from_cluster" {
  security_group_id            = aws_security_group.eks_node.id
  referenced_security_group_id = aws_security_group.eks_cluster.id
  from_port                    = 10250
  to_port                      = 10250
  ip_protocol                  = "tcp"
  description                  = "Kubelet API from EKS cluster SG"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-node-kubelet-in" })
}

resource "aws_vpc_security_group_ingress_rule" "node_nodeport_from_alb" {
  security_group_id            = aws_security_group.eks_node.id
  referenced_security_group_id = aws_security_group.alb.id
  from_port                    = 30000
  to_port                      = 32767
  ip_protocol                  = "tcp"
  description                  = "NodePort services from ALB"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-node-nodeport-in" })
}

resource "aws_vpc_security_group_egress_rule" "node_all_outbound" {
  security_group_id = aws_security_group.eks_node.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "All outbound traffic (ECR, S3, Secrets Manager via IGW)"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-node-all-out" })
}

# ─── RDS Security Group Rules ────────────────────────────────────────────────

resource "aws_vpc_security_group_ingress_rule" "rds_mysql_from_nodes" {
  security_group_id            = aws_security_group.rds.id
  referenced_security_group_id = aws_security_group.eks_node.id
  from_port                    = 3306
  to_port                      = 3306
  ip_protocol                  = "tcp"
  description                  = "MySQL from EKS nodes only - never 0.0.0.0/0"

  tags = merge(var.tags, { Name = "${var.project}-${var.environment}-rds-mysql-in" })
}
