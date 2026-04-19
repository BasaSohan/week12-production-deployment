project_name        = "ecommerce"
environment         = "production"
aws_region          = "us-east-1"
vpc_cidr            = "10.0.0.0/16"
availability_zones  = ["us-east-1a", "us-east-1b", "us-east-1c"]
eks_cluster_version = "1.28"

eks_node_groups = {
  on_demand = {
    instance_types = ["t3.large"]
    min_size       = 2
    max_size       = 10
    desired_size   = 3
    capacity_type  = "ON_DEMAND"
  }
  spot = {
    instance_types = ["t3.large", "t3.xlarge"]
    min_size       = 0
    max_size       = 8
    desired_size   = 1
    capacity_type  = "SPOT"
  }
}

db_instance_class = "db.t3.medium"
db_name           = "ecommerce_prod"
db_username       = "ecommerce_admin"
redis_node_type   = "cache.t3.small"
