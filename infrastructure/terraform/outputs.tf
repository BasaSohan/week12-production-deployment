output "vpc_id"              { value = module.vpc.vpc_id }
output "eks_cluster_name"    { value = module.eks.cluster_name }
output "eks_cluster_endpoint"{ value = module.eks.cluster_endpoint;  sensitive = true }
output "rds_endpoint"        { value = module.rds.db_endpoint;        sensitive = true }
output "redis_primary_endpoint" {
  value     = aws_elasticache_replication_group.redis.primary_endpoint_address
  sensitive = true
}
output "cloudfront_domain"   { value = aws_cloudfront_distribution.cdn.domain_name }
output "s3_assets_bucket"    { value = aws_s3_bucket.assets.id }
output "s3_backups_bucket"   { value = aws_s3_bucket.backups.id }
output "s3_logs_bucket"      { value = aws_s3_bucket.logs.id }
output "eks_oidc_provider_arn"           { value = module.eks.oidc_provider_arn }
output "cluster_autoscaler_role_arn"     { value = module.eks.cluster_autoscaler_role_arn }
output "db_secret_arn"                   { value = module.rds.db_secret_arn; sensitive = true }
output "db_replica_endpoints"            { value = module.rds.replica_endpoints; sensitive = true }
