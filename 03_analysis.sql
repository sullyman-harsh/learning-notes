/* ============================================================
   电商订单经营分析 · 第 3 步：六条业务查询
   前置条件：02_clean_wide.sql 已执行，wide_order_line 已生成
   执行方式：可整段执行，也可逐条运行看结果
   ============================================================ */

USE olist;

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
WHERE delivery_days BETWEEN 0 AND 120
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
