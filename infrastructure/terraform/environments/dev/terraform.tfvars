project_name        = "ecommerce"
environment         = "dev"
aws_region          = "us-east-1"
vpc_cidr            = "10.1.0.0/16"
availability_zones  = ["us-east-1a", "us-east-1b"]
eks_cluster_version = "1.28"

eks_node_groups = {
  on_demand = {
    instance_types = ["t3.small"]
    min_size       = 1
    max_size       = 3
    desired_size   = 1
    capacity_type  = "ON_DEMAND"
  }
}

db_instance_class = "db.t3.micro"
db_name           = "ecommerce_dev"
db_username       = "ecommerce_admin"
redis_node_type   = "cache.t3.micro"
