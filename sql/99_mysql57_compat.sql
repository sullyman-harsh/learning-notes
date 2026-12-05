/* ============================================================
   项目一：Olist 电商订单经营分析（MySQL 5.7 兼容版）
   ------------------------------------------------------------
   为什么有这一版：
     MySQL 5.7 不支持 WITH（CTE）和窗口函数
     （LAG / SUM() OVER / NTILE），8.0 才有。
     所以本文件用「视图 + 派生表 + 自连接 + CASE WHEN」
     实现同样的六条分析，跑出来的业务结论完全一致。

   和 8.0 版的功能对应关系：
     月度环比        LAG          →  视图自连接（上一个月）
     品类累计占比    SUM() OVER   →  自连接求和（>= 当前行）
     RFM 八群        NTILE(2)     →  CASE WHEN 阈值打标
     复用中间结果    WITH         →  CREATE VIEW

   执行方式：全选 → 运行
   ============================================================ */

USE olist;/* ============================================================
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
   第 3.5 节 视图：5.7 里用来替代 WITH 的中间层
   把常用汇总结果存成视图，后面查询直接 FROM 它，
   不用每次重写一长串 GROUP BY
   ============================================================ */

DROP VIEW IF EXISTS v_month;
CREATE VIEW v_month AS
SELECT ym,
       COUNT(DISTINCT order_id) AS orders,
       SUM(price)               AS gmv,
       SUM(price) / COUNT(DISTINCT order_id) AS aov
FROM wide_order_line
WHERE purchase_at >= '2017-01-01' AND purchase_at < '2018-09-01'
GROUP BY ym;

DROP VIEW IF EXISTS v_category;
CREATE VIEW v_category AS
SELECT category, SUM(price) AS gmv
FROM wide_order_line
WHERE purchase_at >= '2017-01-01' AND purchase_at < '2018-09-01'
GROUP BY category;

DROP VIEW IF EXISTS v_customer;
CREATE VIEW v_customer AS
SELECT customer_unique_id,
       DATEDIFF('2018-10-01', MAX(purchase_at)) AS r_days,
       COUNT(DISTINCT order_id)                 AS f,
       SUM(price)                               AS m
FROM wide_order_line
WHERE purchase_at < '2018-10-01'
GROUP BY customer_unique_id;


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
SELECT SUM(price IS NULL)  AS null_price,
       SUM(price <= 0)     AS nonpositive_price,
       ROUND(MIN(price),2) AS min_price,
       ROUND(MAX(price),2) AS max_price,
       ROUND(AVG(price),2) AS avg_price
FROM dim_items;


/* ============================================================
   第 5 节 六条业务查询（5.7 写法）
   ============================================================ */

/* ---------- 查询一：月度 GMV / 订单量 / 客单价 / 环比 ----------
   环比 = 本月 GMV ÷ 上月 GMV - 1
   5.7 没有 LAG，就让表自己和自己按「月份 = 上个月」连接
   注意 LEFT JOIN：第一个月没有上个月，环比会是 NULL，正常
   ------------------------------------------------------------- */
SELECT a.ym,
       a.orders,
       ROUND(a.gmv, 2)                                            AS gmv,
       ROUND(a.aov, 2)                                            AS aov,
       ROUND(100 * (a.gmv - b.gmv) / NULLIF(b.gmv, 0), 1)         AS gmv_mom_pct,
       ROUND(100 * (a.orders - b.orders) / NULLIF(b.orders, 0), 1) AS orders_mom_pct
FROM v_month a
LEFT JOIN v_month b
       ON b.ym = DATE_FORMAT(
                  DATE_SUB(STR_TO_DATE(CONCAT(a.ym, '-01'), '%Y-%m-%d'), INTERVAL 1 MONTH),
                  '%Y-%m')
ORDER BY a.ym;


/* ---------- 查询二：品类销售额 Top10 + 累计占比 ----------
   累计占比 = 比当前品类卖得多的品类之和 ÷ 总额
   5.7 没有 SUM() OVER，就用自连接把「大于等于当前 gmv 的行」加起来
   --------------------------------------------------------- */
SELECT a.category,
       ROUND(a.gmv, 2)                       AS gmv,
       ROUND(100 * a.gmv / t.total_gmv, 2)   AS share_pct,
       ROUND(100 * (SELECT SUM(b.gmv) FROM v_category b WHERE b.gmv >= a.gmv)
             / t.total_gmv, 2)               AS cum_pct
FROM v_category a
CROSS JOIN (SELECT SUM(gmv) AS total_gmv FROM v_category) t
ORDER BY a.gmv DESC
LIMIT 10;


/* ---------- 查询三：各州订单量 + 平均配送时长 ---------- */
SELECT customer_state,
       COUNT(DISTINCT order_id)     AS orders,
       ROUND(AVG(delivery_days), 1) AS avg_days,
       ROUND(AVG(freight), 2)       AS avg_freight,
       ROUND(SUM(price), 2)         AS gmv
FROM wide_order_line
WHERE delivery_days BETWEEN 0 AND 120
  AND purchase_at >= '2017-01-01' AND purchase_at < '2018-09-01'
GROUP BY customer_state
ORDER BY orders DESC;


/* ---------- 查询四：复购率 ----------
   必须以 customer_unique_id 分组（customer_id 是每单一个新号）
   --------------------------------------------------------- */
SELECT COUNT(*)                                      AS customers,
       SUM(f >= 2)                                   AS repeat_customers,
       ROUND(100 * SUM(f >= 2) / COUNT(*), 2)        AS repeat_rate_pct,
       ROUND(AVG(f), 2)                              AS avg_orders_per_customer,
       ROUND(AVG(m), 2)                              AS avg_amount_per_customer
FROM v_customer;


/* ---------- 查询五：支付方式分布 + 分期占比 ---------- */
SELECT p.payment_type,
       COUNT(DISTINCT p.order_id) AS orders,
       ROUND(SUM(p.pay_value), 2) AS amount,
       ROUND(100 * SUM(p.pay_value) / t.total_amt, 2) AS amount_pct,
       ROUND(AVG(p.installments), 2) AS avg_installments,
       ROUND(100 * SUM(CASE WHEN p.installments > 1 THEN p.pay_value ELSE 0 END)
             / NULLIF(SUM(p.pay_value), 0), 2) AS installment_amt_pct
FROM dim_payments p
CROSS JOIN (SELECT SUM(pay_value) AS total_amt FROM dim_payments) t
GROUP BY p.payment_type
ORDER BY amount DESC;


/* ---------- 查询六：RFM 八群（CASE WHEN 版，5.7 友好） ----------
   三个维度各切两档，2×2×2 = 八群。
   阈值先按经验定：
     R：180 天内买过算「近」    F：2 单及以上算「勤」
     M：200 雷亚尔及以上算「高」
   跑完查询七看分布，再回来调这三个数字，调到接近中位数最稳。
   ------------------------------------------------------------- */
SELECT CONCAT('R', r_flag, 'F', f_flag, 'M', m_flag) AS segment,
       COUNT(*)                 AS customers,
       ROUND(AVG(r_days), 0)    AS avg_recency_days,
       ROUND(AVG(f), 2)         AS avg_orders,
       ROUND(AVG(m), 2)         AS avg_amount,
       ROUND(SUM(m), 2)         AS total_amount
FROM (
  SELECT customer_unique_id, r_days, f, m,
         CASE WHEN r_days <= 180 THEN 1 ELSE 2 END AS r_flag,   -- 1 = 最近买过
         CASE WHEN f >= 2      THEN 1 ELSE 2 END AS f_flag,     -- 1 = 买得勤
         CASE WHEN m >= 200    THEN 1 ELSE 2 END AS m_flag      -- 1 = 花得多
  FROM v_customer
) x
GROUP BY segment
ORDER BY total_amount DESC;


/* ---------- 查询七：RFM 分布（用来校准上面三个阈值） ----------
   看每一档人数占比，哪一档太悬殊就说明阈值偏了
   -------------------------------------------------------------- */
SELECT COUNT(*)                        AS customers,
       ROUND(AVG(r_days), 0)           AS avg_r,
       SUM(r_days <= 90)               AS r_within_90,
       SUM(r_days <= 180)              AS r_within_180,
       SUM(r_days <= 365)              AS r_within_365,
       SUM(f >= 2)                     AS f_ge2,
       SUM(m >= 100)                   AS m_ge100,
       SUM(m >= 200)                   AS m_ge200,
       SUM(m >= 500)                   AS m_ge500
FROM v_customer;


/* ---------- 查询八：高价值客群（R1F1M1）买了什么、在哪 ---------- */
SELECT w.category,
       COUNT(*)               AS lines,
       ROUND(SUM(w.price), 2) AS gmv
FROM wide_order_line w
JOIN (
  SELECT customer_unique_id
  FROM (
    SELECT customer_unique_id, r_days, f, m
    FROM v_customer
  ) y
  WHERE r_days <= 180 AND f >= 2 AND m >= 200
) vip ON vip.customer_unique_id = w.customer_unique_id
GROUP BY w.category
ORDER BY gmv DESC
LIMIT 10;


/* ============================================================
   完 · 六条查询（含两条辅助）跑通后，
   按「钱从哪来 / 履约卡在哪 / 人怎么留」写三页结论
   ============================================================ */
