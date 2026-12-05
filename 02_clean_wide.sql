/* ============================================================
   电商订单经营分析 · 第 2 步：清洗、宽表与体检
   前置条件：01_schema.sql 已执行，6 张 raw_ 表已导入
   执行方式：全选执行（Navicat 中会依次返回多个结果集）
   产出：dim_orders / dim_items / dim_customers / dim_products /
         dim_payments / wide_order_line
   ============================================================ */

USE olist;

/* ---------- 开跑前核对：这 6 个数不对就别往下走 ---------- */
SELECT 'raw_orders'              AS tbl, COUNT(*) AS c FROM raw_orders
UNION ALL SELECT 'raw_order_items',         COUNT(*) FROM raw_order_items
UNION ALL SELECT 'raw_customers',           COUNT(*) FROM raw_customers
UNION ALL SELECT 'raw_products',            COUNT(*) FROM raw_products
UNION ALL SELECT 'raw_payments',            COUNT(*) FROM raw_payments
UNION ALL SELECT 'raw_category_translation',COUNT(*) FROM raw_category_translation;


/* ============================================================
   第 2 节 清洗表
   NULLIF(col,'') → 空串变 NULL
   STR_TO_DATE    → 文本变日期
   CAST ... DECIMAL → 文本变金额
   ============================================================ */

DROP TABLE IF EXISTS dim_orders;
CREATE TABLE dim_orders AS
SELECT
  order_id,
  customer_id,
  order_status,
  STR_TO_DATE(NULLIF(TRIM(order_purchase_timestamp), ''),      '%Y-%m-%d %H:%i:%s') AS purchase_at,
  STR_TO_DATE(NULLIF(TRIM(order_delivered_customer_date), ''), '%Y-%m-%d %H:%i:%s') AS delivered_at,
  STR_TO_DATE(NULLIF(TRIM(order_estimated_delivery_date), ''), '%Y-%m-%d %H:%i:%s') AS estimated_at
FROM raw_orders;

ALTER TABLE dim_orders ADD PRIMARY KEY (order_id);

DROP TABLE IF EXISTS dim_items;
CREATE TABLE dim_items AS
SELECT
  order_id,
  order_item_id,
  product_id,
  seller_id,
  CAST(NULLIF(TRIM(price), '')         AS DECIMAL(10,2)) AS price,
  CAST(NULLIF(TRIM(freight_value), '') AS DECIMAL(10,2)) AS freight
FROM raw_order_items;

DROP TABLE IF EXISTS dim_customers;
CREATE TABLE dim_customers AS
SELECT customer_id, customer_unique_id, customer_city, customer_state
FROM raw_customers;

ALTER TABLE dim_customers ADD PRIMARY KEY (customer_id);

DROP TABLE IF EXISTS dim_products;
CREATE TABLE dim_products AS
SELECT
  product_id,
  NULLIF(TRIM(product_category_name), '') AS category_pt
FROM raw_products;

ALTER TABLE dim_products ADD PRIMARY KEY (product_id);

DROP TABLE IF EXISTS dim_payments;
CREATE TABLE dim_payments AS
SELECT
  order_id,
  payment_sequential,
  payment_type,
  CAST(payment_installments AS SIGNED) AS installments,
  CAST(NULLIF(TRIM(payment_value), '') AS DECIMAL(10,2)) AS pay_value
FROM raw_payments;


/* ============================================================
   第 3 节 分析宽表（明细粒度：一行 = 一个商品）
   六条查询全部从这张表出发，不再各写各的 JOIN
   ============================================================ */

DROP TABLE IF EXISTS wide_order_line;
CREATE TABLE wide_order_line AS
SELECT
  o.order_id,
  o.purchase_at,
  DATE_FORMAT(o.purchase_at, '%Y-%m') AS ym,
  o.order_status,
  c.customer_unique_id,
  c.customer_state,
  i.product_id,
  COALESCE(t.product_category_name_english, p.category_pt, 'unknown') AS category,
  i.price,
  i.freight,
  DATEDIFF(o.delivered_at, o.purchase_at) AS delivery_days
FROM dim_orders      o
JOIN dim_items       i ON i.order_id    = o.order_id
JOIN dim_customers   c ON c.customer_id = o.customer_id
LEFT JOIN dim_products p ON p.product_id = i.product_id
LEFT JOIN raw_category_translation t ON t.product_category_name = p.category_pt
WHERE o.order_status NOT IN ('canceled','unavailable')
  AND i.price > 0;

ALTER TABLE wide_order_line ADD INDEX idx_ym (ym);
ALTER TABLE wide_order_line ADD INDEX idx_cust (customer_unique_id);

/* 宽表行数应 ≈ 110,000 上下；明显偏小说明 JOIN 丢了数据 */


/* ============================================================
   第 4 节 数据体检（4 项，逐条看）
   ============================================================ */

/* ① 时间范围：首尾是不完整的月，画趋势时必须剔除 */
SELECT MIN(purchase_at) AS first_order,
       MAX(purchase_at) AS last_order,
       COUNT(*)         AS rows_cnt
FROM dim_orders;

/* ② 订单状态分布：取消 + 不可用约占 0.6%，已在宽表剔除 */
SELECT order_status, COUNT(*) AS c
FROM dim_orders
GROUP BY order_status
ORDER BY c DESC;

/* ③ 孤儿行：明细找不到主单的数量，应为 0 */
SELECT COUNT(*) AS orphan_items
FROM dim_items i
LEFT JOIN dim_orders o ON o.order_id = i.order_id
WHERE o.order_id IS NULL;

/* ④ 金额异常：price <= 0 或为 NULL 的测试单，已排除 */
SELECT SUM(price IS NULL)                AS null_price,
       SUM(price <= 0)                   AS nonpositive_price,
       ROUND(MIN(price),2)               AS min_price,
       ROUND(MAX(price),2)               AS max_price,
       ROUND(AVG(price),2)               AS avg_price
FROM dim_items;


