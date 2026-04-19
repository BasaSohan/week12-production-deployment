-- V3__inventory_notifications.sql
-- Inventory tracking, notifications, and product reviews tables

-- ── Inventory ──────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS inventory_transactions (
    id              UUID          PRIMARY KEY DEFAULT gen_random_uuid(),
    product_id      UUID          NOT NULL REFERENCES products(id),
    order_id        UUID          REFERENCES orders(id),
    transaction_type VARCHAR(50)  NOT NULL, -- SALE, RESTOCK, ADJUSTMENT, RETURN
    quantity_delta   INTEGER      NOT NULL,  -- positive=in, negative=out
    quantity_before  INTEGER      NOT NULL,
    quantity_after   INTEGER      NOT NULL,
    reference        VARCHAR(255),
    notes            TEXT,
    created_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    created_by       UUID         REFERENCES users(id)
);

CREATE INDEX idx_inv_tx_product   ON inventory_transactions(product_id, created_at DESC);
CREATE INDEX idx_inv_tx_order     ON inventory_transactions(order_id) WHERE order_id IS NOT NULL;
CREATE INDEX idx_inv_tx_type      ON inventory_transactions(transaction_type);

-- Low-stock threshold tracking
ALTER TABLE products ADD COLUMN IF NOT EXISTS low_stock_threshold INTEGER NOT NULL DEFAULT 10;
ALTER TABLE products ADD COLUMN IF NOT EXISTS reorder_point       INTEGER NOT NULL DEFAULT 5;

-- ── Notifications ─────────────────────────────────────────────────────────────
CREATE TYPE notification_channel AS ENUM ('EMAIL', 'SMS', 'PUSH', 'IN_APP');
CREATE TYPE notification_status  AS ENUM ('PENDING', 'SENT', 'DELIVERED', 'FAILED', 'CANCELLED');

CREATE TABLE IF NOT EXISTS notifications (
    id           UUID                 PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id      UUID                 NOT NULL REFERENCES users(id),
    channel      notification_channel NOT NULL,
    status       notification_status  NOT NULL DEFAULT 'PENDING',
    template_id  VARCHAR(100)         NOT NULL,
    subject      VARCHAR(255),
    body         TEXT,
    metadata     JSONB                DEFAULT '{}',
    sent_at      TIMESTAMPTZ,
    delivered_at TIMESTAMPTZ,
    failed_at    TIMESTAMPTZ,
    failure_reason TEXT,
    created_at   TIMESTAMPTZ          NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_notifications_user    ON notifications(user_id, created_at DESC);
CREATE INDEX idx_notifications_status  ON notifications(status) WHERE status IN ('PENDING', 'FAILED');
CREATE INDEX idx_notifications_channel ON notifications(channel, status);

-- ── Product reviews ───────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS product_reviews (
    id          UUID    PRIMARY KEY DEFAULT gen_random_uuid(),
    product_id  UUID    NOT NULL REFERENCES products(id),
    user_id     UUID    NOT NULL REFERENCES users(id),
    order_id    UUID    REFERENCES orders(id),
    rating      SMALLINT NOT NULL CHECK (rating BETWEEN 1 AND 5),
    title       VARCHAR(255),
    body        TEXT,
    verified    BOOLEAN NOT NULL DEFAULT FALSE,
    is_visible  BOOLEAN NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (product_id, user_id, order_id)
);

CREATE INDEX idx_reviews_product ON product_reviews(product_id, is_visible, created_at DESC);
CREATE INDEX idx_reviews_user    ON product_reviews(user_id);

-- Materialized view for fast average rating queries
CREATE MATERIALIZED VIEW IF NOT EXISTS product_rating_summary AS
SELECT
    product_id,
    COUNT(*)                                         AS review_count,
    ROUND(AVG(rating)::NUMERIC, 2)                  AS avg_rating,
    COUNT(*) FILTER (WHERE rating = 5)              AS five_star,
    COUNT(*) FILTER (WHERE rating = 4)              AS four_star,
    COUNT(*) FILTER (WHERE rating <= 3)             AS three_or_below
FROM product_reviews
WHERE is_visible = TRUE
GROUP BY product_id;

CREATE UNIQUE INDEX idx_rating_summary_product ON product_rating_summary(product_id);

-- Audit triggers for new tables
CREATE TRIGGER trg_reviews_updated_at BEFORE UPDATE ON product_reviews
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();
