/* ============================================================
   项目一：Olist 电商订单经营分析
   环境：MySQL 8.0 + Navicat
   数据：Kaggle / Brazilian E-Commerce Public Dataset by Olist
   使用说明：
     1. 先在 Navicat 里建好 olist 库（或直接跑本文件第 0 节）
     2. 用「导入向导」把 6 个 CSV 导进 raw_ 开头的表（见第 1 节注释）
     3. 从第 2 节开始，全选 → 运行，一条条往下看结果
   文件结构：
     0. 建库
     1. 原始表（文本类型，专治导入报错）
     2. 清洗表（转日期、转金额、空串变 NULL）
     3. 分析宽表
     4. 数据体检（4 项必查）
     5. 六条业务查询
     6. 附录：CASE WHEN 版 RFM
   ============================================================ */


/* ============================================================
   第 0 节 建库
   ============================================================ */
CREATE DATABASE IF NOT EXISTS olist
  DEFAULT CHARACTER SET utf8mb4
  COLLATE utf8mb4_general_ci;

USE olist;


/* ============================================================
   第 1 节 原始表
   ------------------------------------------------------------
   【重要】所有字段一律用 VARCHAR / INT，日期和金额都先当文本存。
   原因：CSV 里的空值是 ''，直接往 DATETIME 灌会整行失败、
        导入中途中断，你还得重来一遍。

   【Navicat 导入向导操作】
   1) 右键表 → 导入向导 → 选 CSV
   2) 编码：UTF-8      分隔符：,      文本识别符（包围符）："
   3) 勾选「字段名在第 1 行」
   4) 一直下一步到底

   【坑】products 表 CSV 有 9 列，表里也必须建 9 列，
       否则导入向导会报「列数不匹配」。下面已建全。
   ============================================================ */

DROP TABLE IF EXISTS raw_orders;
CREATE TABLE raw_orders (
  order_id                      VARCHAR(50) PRIMARY KEY,
  customer_id                   VARCHAR(50),
  order_status                  VARCHAR(20),
  order_purchase_timestamp      VARCHAR(30),
  order_approved_at             VARCHAR(30),
  order_delivered_carrier_date  VARCHAR(30),
  order_delivered_customer_date VARCHAR(30),
  order_estimated_delivery_date VARCHAR(30)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

DROP TABLE IF EXISTS raw_order_items;
CREATE TABLE raw_order_items (
  order_id            VARCHAR(50),
  order_item_id       INT,
  product_id          VARCHAR(50),
  seller_id           VARCHAR(50),
  shipping_limit_date VARCHAR(30),
  price               VARCHAR(20),
  freight_value       VARCHAR(20),
  PRIMARY KEY (order_id, order_item_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

DROP TABLE IF EXISTS raw_customers;
CREATE TABLE raw_customers (
  customer_id              VARCHAR(50) PRIMARY KEY,
  customer_unique_id       VARCHAR(50),
  customer_zip_code_prefix VARCHAR(10),
  customer_city            VARCHAR(60),
  customer_state           VARCHAR(5)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

DROP TABLE IF EXISTS raw_products;
CREATE TABLE raw_products (
  product_id                 VARCHAR(50) PRIMARY KEY,
  product_category_name      VARCHAR(80),
  product_name_lenght        VARCHAR(20),
  product_description_lenght VARCHAR(20),
  product_photos_qty         VARCHAR(20),
  product_weight_g           VARCHAR(20),
  product_length_cm          VARCHAR(20),
  product_height_cm          VARCHAR(20),
  product_width_cm           VARCHAR(20)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

DROP TABLE IF EXISTS raw_payments;
CREATE TABLE raw_payments (
  order_id             VARCHAR(50),
  payment_sequential   INT,
  payment_type         VARCHAR(30),
  payment_installments INT,
  payment_value        VARCHAR(20),
  PRIMARY KEY (order_id, payment_sequential)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

DROP TABLE IF EXISTS raw_category_translation;
CREATE TABLE raw_category_translation (
  product_category_name         VARCHAR(80) PRIMARY KEY,
  product_category_name_english VARCHAR(80)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

/* --- 导入完成后核对行数（数量级对了就算成功） ----------------
   orders      约 99,441
   order_items 约 112,650
   customers   约 99,441
   products    约 32,951
   payments    约 103,886
   ----------------------------------------------------------- */
SELECT 'raw_orders'              AS tbl, COUNT(*) AS c FROM raw_orders
UNION ALL SELECT 'raw_order_items',         COUNT(*) FROM raw_order_items
UNION ALL SELECT 'raw_customers',           COUNT(*) FROM raw_customers
UNION ALL SELECT 'raw_products',            COUNT(*) FROM raw_products
UNION ALL SELECT 'raw_payments',            COUNT(*) FROM raw_payments;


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


/* ============================================================
   第 5 节 六条业务查询
   统一时间窗：2017-01-01 ~ 2018-08-31
   （砍掉 2016 年冷启动的几十单，以及 2018-09 之后的不完整月）
   ============================================================ */

/* ---------- 查询一：月度 GMV / 订单量 / 客单价 / 环比 ----------
   口径：GMV = SUM(price)，不含运费；订单数按 order_id 去重
   ------------------------------------------------------------- */
WITH m AS (
  SELECT ym,
         COUNT(DISTINCT order_id) AS orders,
         SUM(price)               AS gmv
  FROM wide_order_line
  WHERE purchase_at >= '2017-01-01' AND purchase_at < '2018-09-01'
  GROUP BY ym
)
SELECT ym,
       orders,
       ROUND(gmv, 2)                     AS gmv,
       ROUND(gmv / orders, 2)            AS aov,
       ROUND(100 * (gmv - LAG(gmv) OVER (ORDER BY ym))
                  / LAG(gmv) OVER (ORDER BY ym), 1)    AS gmv_mom_pct,
       ROUND(100 * (orders - LAG(orders) OVER (ORDER BY ym))
                  / LAG(orders) OVER (ORDER BY ym), 1) AS orders_mom_pct
FROM m
ORDER BY ym;


/* ---------- 查询二：品类销售额 Top10 + 累计占比 ----------
   累计占比跑到哪一行跨过 60%，就是「几个品类贡献六成」
   --------------------------------------------------------- */
WITH cat AS (
  SELECT category, SUM(price) AS gmv
  FROM wide_order_line
  WHERE purchase_at >= '2017-01-01' AND purchase_at < '2018-09-01'
  GROUP BY category
),
ranked AS (
  SELECT category, gmv, SUM(gmv) OVER () AS total_gmv
  FROM cat
)
SELECT category,
       ROUND(gmv, 2)                     AS gmv,
       ROUND(100 * gmv / total_gmv, 2)   AS share_pct,
       ROUND(100 * SUM(gmv) OVER (ORDER BY gmv DESC
                                  ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
             / total_gmv, 2)             AS cum_pct
FROM ranked
ORDER BY gmv DESC
LIMIT 10;


/* ---------- 查询三：各州订单量 + 平均配送时长 ----------
   过滤：已签收、天数在 0~120 之间（剔除负值与极端值）
   ------------------------------------------------------ */
SELECT customer_state,
       COUNT(DISTINCT order_id)      AS orders,
       ROUND(AVG(delivery_days), 1)  AS avg_days,
       ROUND(AVG(freight), 2)        AS avg_freight,
       ROUND(SUM(price), 2)          AS gmv
FROM wide_order_line
WHERE delivered_at IS NOT NULL
  AND delivery_days BETWEEN 0 AND 120
  AND purchase_at >= '2017-01-01' AND purchase_at < '2018-09-01'
GROUP BY customer_state
ORDER BY orders DESC;


/* ---------- 查询四：复购率 ----------
   必须以 customer_unique_id 分组（customer_id 是每单一个新号，
   用它算出来永远是 0）
   --------------------------------------------------------- */
WITH per_customer AS (
  SELECT customer_unique_id,
         COUNT(DISTINCT order_id) AS n_orders,
         SUM(price)               AS amount
  FROM wide_order_line
  WHERE purchase_at >= '2017-01-01' AND purchase_at < '2018-09-01'
  GROUP BY customer_unique_id
)
SELECT COUNT(*)                                        AS customers,
       SUM(n_orders >= 2)                              AS repeat_customers,
       ROUND(100 * SUM(n_orders >= 2) / COUNT(*), 2)   AS repeat_rate_pct,
       ROUND(AVG(n_orders), 2)                         AS avg_orders_per_customer,
       ROUND(AVG(amount), 2)                           AS avg_amount_per_customer
FROM per_customer;


/* ---------- 查询五：支付方式分布 + 分期占比 ----------
   支付表一个订单可能多行（分几张卡付），
   金额直接 SUM，订单数要 COUNT(DISTINCT order_id)
   ---------------------------------------------------- */
SELECT payment_type,
       COUNT(DISTINCT order_id) AS orders,
       ROUND(SUM(pay_value), 2) AS amount,
       ROUND(100 * SUM(pay_value)
             / (SELECT SUM(pay_value) FROM dim_payments), 2) AS amount_pct,
       ROUND(AVG(installments), 2) AS avg_installments,
       ROUND(100 * SUM(CASE WHEN installments > 1 THEN pay_value ELSE 0 END)
             / NULLIF(SUM(pay_value), 0), 2) AS installment_amt_pct
FROM dim_payments
GROUP BY payment_type
ORDER BY amount DESC;


/* ---------- 查询六：RFM 八群（NTILE 版） ----------
   基准日 2018-10-01（数据最后一天之后）
   三个维度统一方向：1 = 最好
     R：天数升序 → 1 = 最近买过
     F：单量降序 → 1 = 买得最勤
     M：金额降序 → 1 = 花得最多
   ---------------------------------------------------- */
WITH base AS (
  SELECT customer_unique_id,
         MAX(purchase_at)         AS last_buy,
         COUNT(DISTINCT order_id) AS f,
         SUM(price)               AS m
  FROM wide_order_line
  WHERE purchase_at < '2018-10-01'
  GROUP BY customer_unique_id
),
scored AS (
  SELECT customer_unique_id, f, m,
         DATEDIFF('2018-10-01', last_buy) AS r_days,
         NTILE(2) OVER (ORDER BY DATEDIFF('2018-10-01', last_buy) ASC) AS r_s,
         NTILE(2) OVER (ORDER BY f DESC) AS f_s,
         NTILE(2) OVER (ORDER BY m DESC) AS m_s
  FROM base
)
SELECT CONCAT('R', r_s, 'F', f_s, 'M', m_s)          AS segment,
       COUNT(*)                                       AS customers,
       ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS cust_pct,
       ROUND(AVG(r_days), 0)                          AS avg_recency_days,
       ROUND(AVG(f), 2)                               AS avg_orders,
       ROUND(AVG(m), 2)                               AS avg_amount,
       ROUND(SUM(m), 2)                               AS total_amount
FROM scored
GROUP BY segment
ORDER BY total_amount DESC;


/* ---------- 附加：高价值客群画像（接查询六，写结论用） ----------
   取 R1F1M1 群体（最近、最勤、最贵），看他们买了什么、在哪
   --------------------------------------------------------------- */
WITH base AS (
  SELECT customer_unique_id,
         MAX(purchase_at)         AS last_buy,
         COUNT(DISTINCT order_id) AS f,
         SUM(price)               AS m
  FROM wide_order_line
  WHERE purchase_at < '2018-10-01'
  GROUP BY customer_unique_id
),
vip AS (
  SELECT customer_unique_id FROM (
    SELECT customer_unique_id,
           NTILE(2) OVER (ORDER BY DATEDIFF('2018-10-01', last_buy) ASC) AS r_s,
           NTILE(2) OVER (ORDER BY f DESC) AS f_s,
           NTILE(2) OVER (ORDER BY m DESC) AS m_s
    FROM base
  ) x
  WHERE r_s = 1 AND f_s = 1 AND m_s = 1
)
SELECT w.category,
       COUNT(*)                AS lines,
       ROUND(SUM(w.price), 2)  AS gmv
FROM wide_order_line w
JOIN vip v ON v.customer_unique_id = w.customer_unique_id
GROUP BY w.category
ORDER BY gmv DESC
LIMIT 10;


/* ============================================================
   第 6 节 附录：CASE WHEN 版 RFM（不用窗口函数也能分层）
   阈值可自行调整，好处是结果稳定、可复现
   ============================================================ */
WITH base AS (
  SELECT customer_unique_id,
         DATEDIFF('2018-10-01', MAX(purchase_at)) AS r_days,
         COUNT(DISTINCT order_id)                 AS f,
         SUM(price)                               AS m
  FROM wide_order_line
  WHERE purchase_at < '2018-10-01'
  GROUP BY customer_unique_id
)
SELECT CASE WHEN r_days <= 180 THEN 'R高' ELSE 'R低' END AS r_level,
       CASE WHEN f >= 2      THEN 'F高' ELSE 'F低' END AS f_level,
       CASE WHEN m >= 200    THEN 'M高' ELSE 'M低' END AS m_level,
       COUNT(*)                 AS customers,
       ROUND(AVG(r_days), 0)    AS avg_recency_days,
       ROUND(AVG(m), 2)         AS avg_amount
FROM base
GROUP BY r_level, f_level, m_level
ORDER BY customers DESC;

/* ============================================================
   完 · 六条查询跑通后，把结果截图/导出，
   按「钱从哪来 / 履约卡在哪 / 人怎么留」写三页结论
   ============================================================ */
