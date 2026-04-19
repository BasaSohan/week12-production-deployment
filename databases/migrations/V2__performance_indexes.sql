-- V2__performance_indexes.sql
-- Performance indexes, partitioning and connection pool settings

-- Partial index: only active products (most queries filter by is_active=true)
CREATE INDEX CONCURRENTLY idx_products_active_category
  ON products(category_id, price)
  WHERE is_active = TRUE;

-- Partial index: open orders only
CREATE INDEX CONCURRENTLY idx_orders_open
  ON orders(user_id, created_at DESC)
  WHERE status NOT IN ('DELIVERED', 'CANCELLED', 'REFUNDED');

-- Covering index for order listing (avoids heap fetches)
CREATE INDEX CONCURRENTLY idx_orders_list
  ON orders(user_id, created_at DESC)
  INCLUDE (order_number, status, total);

-- Payments lookup by order (most common join)
CREATE INDEX CONCURRENTLY idx_payments_order_status
  ON payments(order_id, status);

-- Audit log partitioning hint comment (implement with pg_partman in future)
COMMENT ON TABLE audit_log IS
  'Consider range partitioning by changed_at monthly when row count exceeds 10M.';

-- Stats targets for better query plans on high-cardinality columns
ALTER TABLE orders    ALTER COLUMN status      SET STATISTICS 500;
ALTER TABLE products  ALTER COLUMN category_id SET STATISTICS 500;
ALTER TABLE payments  ALTER COLUMN status      SET STATISTICS 500;

-- pg_stat_statements configuration (already set in RDS parameter group)
-- Verify with: SELECT * FROM pg_stat_statements ORDER BY total_exec_time DESC LIMIT 20;
