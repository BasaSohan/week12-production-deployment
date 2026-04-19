variable "project_name"           {}
variable "environment"            {}
variable "vpc_id"                 {}
variable "database_subnet_ids"    { type = list(string) }
variable "app_security_group_id"  {}
variable "db_instance_class"      {}
variable "db_name"                {}
variable "db_username"            {}

resource "random_password" "db" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_secretsmanager_secret" "db_password" {
  name                    = "${var.project_name}/${var.environment}/db-password"
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "db_password" {
  secret_id     = aws_secretsmanager_secret.db_password.id
  secret_string = jsonencode({ username = var.db_username; password = random_password.db.result })
}

resource "aws_db_subnet_group" "main" {
  name       = "${var.project_name}-${var.environment}-db-subnet-group"
  subnet_ids = var.database_subnet_ids
}

resource "aws_db_parameter_group" "main" {
  family = "postgres15"
  name   = "${var.project_name}-${var.environment}-pg15"
  parameter { name = "shared_preload_libraries";      value = "pg_stat_statements" }
  parameter { name = "log_min_duration_statement";    value = "1000" }
  parameter { name = "log_connections";               value = "1" }
  parameter { name = "log_disconnections";            value = "1" }
}

resource "aws_iam_role" "rds_monitoring" {
  name = "${var.project_name}-${var.environment}-rds-monitoring"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Action = "sts:AssumeRole"; Effect = "Allow"; Principal = { Service = "monitoring.rds.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

resource "aws_db_instance" "main" {
  identifier            = "${var.project_name}-${var.environment}"
  engine                = "postgres"
  engine_version        = "15.4"
  instance_class        = var.db_instance_class
  allocated_storage     = 100
  max_allocated_storage = 500
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name  = var.db_name
  username = var.db_username
  password = random_password.db.result

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [var.app_security_group_id]
  parameter_group_name   = aws_db_parameter_group.main.name

  multi_az                     = true
  publicly_accessible          = false
  deletion_protection          = true
  skip_final_snapshot          = false
  final_snapshot_identifier    = "${var.project_name}-${var.environment}-final-snapshot"
  backup_retention_period      = 30
  backup_window                = "02:00-04:00"
  maintenance_window           = "Mon:04:00-Mon:05:00"
  monitoring_interval          = 60
  monitoring_role_arn          = aws_iam_role.rds_monitoring.arn
  performance_insights_enabled = true
  performance_insights_retention_period = 7
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
}

resource "aws_db_instance" "replica" {
  count               = 2
  identifier          = "${var.project_name}-${var.environment}-replica-${count.index}"
  replicate_source_db = aws_db_instance.main.identifier
  instance_class      = var.db_instance_class
  publicly_accessible = false
  skip_final_snapshot = true
  storage_encrypted   = true
}

output "db_endpoint"       { value = aws_db_instance.main.endpoint }
output "db_secret_arn"     { value = aws_secretsmanager_secret.db_password.arn }
output "replica_endpoints" { value = aws_db_instance.replica[*].endpoint }
