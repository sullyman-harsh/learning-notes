/* ============================================================
   项目一：Olist 电商订单经营分析
   环境：MySQL 8.0 + Navicat
   数据：Kaggle / Brazilian E-Commerce Public Dataset by Olist
   使用说明：
     1. 先在 Navicat 里建好 olist 库（或直接跑本文件第 0 节）
   本文件 = 第 1 步：建库 + 建 6 张原始表
   跑完这个文件，再去 Navicat 导入向导导入 6 个 CSV，
   然后运行另一个文件 2_清洗与分析.sql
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
