-- =============================================================================
-- 订单管家（yunhan-orderly）演示数据
-- 由 scripts/tools/gen_orderly_demo_sql.py 生成，请勿手工修改。
-- 主数据统一带 DEMO- 前缀，不占用 biz_sequence；日期相对 CURRENT_DATE 生成。
-- 仅支持 PostgreSQL（部署栈只使用 PostgreSQL 17）。
-- =============================================================================
-- 用途：一键清空全部演示数据（含挂在 DEMO- 客户/产品/单据下的业务记录）
-- 用法：bash scripts/orderly-demo-data.sh clear（经 GitHub Actions「Orderly 演示数据」触发）

BEGIN;

CREATE TEMP TABLE _demo_customers ON COMMIT DROP AS
SELECT customer_id FROM crm_customer WHERE tenant_id = 1 AND customer_code LIKE 'DEMO-%';
CREATE TEMP TABLE _demo_products ON COMMIT DROP AS
SELECT product_id FROM biz_product WHERE tenant_id = 1 AND product_code LIKE 'DEMO-%';
CREATE TEMP TABLE _demo_quotes ON COMMIT DROP AS
SELECT quote_id FROM biz_quote WHERE tenant_id = 1
  AND (quote_no LIKE 'DEMO-%' OR customer_id IN (SELECT customer_id FROM _demo_customers));
CREATE TEMP TABLE _demo_orders ON COMMIT DROP AS
SELECT order_id FROM biz_order WHERE tenant_id = 1
  AND (order_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers)
       OR quote_id IN (SELECT quote_id FROM _demo_quotes));
CREATE TEMP TABLE _demo_order_items ON COMMIT DROP AS
SELECT item_id FROM biz_order_item WHERE tenant_id = 1
  AND order_id IN (SELECT order_id FROM _demo_orders);
CREATE TEMP TABLE _demo_plans ON COMMIT DROP AS
SELECT plan_id FROM biz_pay_plan WHERE tenant_id = 1
  AND order_id IN (SELECT order_id FROM _demo_orders);
CREATE TEMP TABLE _demo_payments ON COMMIT DROP AS
SELECT payment_id FROM biz_payment WHERE tenant_id = 1
  AND (payment_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers)
       OR payment_id IN (
            SELECT payment_id FROM biz_payment_alloc WHERE tenant_id = 1
              AND (order_id IN (SELECT order_id FROM _demo_orders)
                   OR plan_id IN (SELECT plan_id FROM _demo_plans))));
CREATE TEMP TABLE _demo_deliveries ON COMMIT DROP AS
SELECT delivery_id FROM biz_delivery WHERE tenant_id = 1
  AND (delivery_no LIKE 'DEMO-%' OR order_id IN (SELECT order_id FROM _demo_orders));
CREATE TEMP TABLE _demo_applies ON COMMIT DROP AS
SELECT apply_id FROM biz_invoice_apply WHERE tenant_id = 1
  AND (apply_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers)
       OR order_id IN (SELECT order_id FROM _demo_orders));
CREATE TEMP TABLE _demo_invoices ON COMMIT DROP AS
SELECT invoice_id FROM biz_invoice WHERE tenant_id = 1
  AND (invoice_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers)
       OR order_id IN (SELECT order_id FROM _demo_orders)
       OR apply_id IN (SELECT apply_id FROM _demo_applies));
CREATE TEMP TABLE _demo_statements ON COMMIT DROP AS
SELECT statement_id FROM biz_statement WHERE tenant_id = 1
  AND (statement_no LIKE 'DEMO-%' OR customer_id IN (SELECT customer_id FROM _demo_customers));
CREATE TEMP TABLE _demo_ar_batches ON COMMIT DROP AS
SELECT batch_id FROM biz_ar_opening_batch WHERE tenant_id = 1
  AND (file_name LIKE 'DEMO-%' OR remark LIKE 'DEMO-%'
       OR batch_id IN (SELECT batch_id FROM biz_ar_opening WHERE tenant_id = 1
                         AND (order_no LIKE 'DEMO-%' OR customer_id IN (SELECT customer_id FROM _demo_customers))));
CREATE TEMP TABLE _demo_instances ON COMMIT DROP AS
SELECT instance_id FROM sys_approval_instance WHERE tenant_id = 1
  AND (biz_no LIKE 'DEMO-%'
       OR (biz_type = 'quote' AND biz_id IN (SELECT quote_id FROM _demo_quotes))
       OR (biz_type = 'order' AND biz_id IN (SELECT order_id FROM _demo_orders)));
CREATE TEMP TABLE _demo_alerts ON COMMIT DROP AS
SELECT alert_id FROM biz_alert WHERE tenant_id = 1
  AND (biz_no LIKE 'DEMO-%'
       OR (biz_type = 'order' AND biz_id IN (SELECT order_id FROM _demo_orders))
       OR (biz_type = 'plan' AND biz_id IN (SELECT plan_id FROM _demo_plans))
       OR (biz_type = 'customer' AND biz_id IN (SELECT customer_id FROM _demo_customers))
       OR (biz_type = 'approval' AND biz_id IN (SELECT instance_id FROM _demo_instances)));

DELETE FROM biz_alert WHERE alert_id IN (SELECT alert_id FROM _demo_alerts);
DELETE FROM sys_approval_task WHERE instance_id IN (SELECT instance_id FROM _demo_instances);
DELETE FROM sys_approval_instance WHERE instance_id IN (SELECT instance_id FROM _demo_instances);
DELETE FROM biz_statement_line WHERE statement_id IN (SELECT statement_id FROM _demo_statements);
DELETE FROM biz_statement WHERE statement_id IN (SELECT statement_id FROM _demo_statements);
DELETE FROM biz_payment_alloc WHERE tenant_id = 1
  AND (payment_id IN (SELECT payment_id FROM _demo_payments)
       OR order_id IN (SELECT order_id FROM _demo_orders)
       OR plan_id IN (SELECT plan_id FROM _demo_plans));
DELETE FROM biz_payment WHERE payment_id IN (SELECT payment_id FROM _demo_payments);
DELETE FROM biz_ar_opening WHERE tenant_id = 1
  AND (batch_id IN (SELECT batch_id FROM _demo_ar_batches)
       OR order_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers));
DELETE FROM biz_ar_opening_batch WHERE batch_id IN (SELECT batch_id FROM _demo_ar_batches);
DELETE FROM biz_invoice_item WHERE invoice_id IN (SELECT invoice_id FROM _demo_invoices);
DELETE FROM biz_invoice WHERE invoice_id IN (SELECT invoice_id FROM _demo_invoices);
DELETE FROM biz_invoice_apply WHERE apply_id IN (SELECT apply_id FROM _demo_applies);
DELETE FROM biz_delivery_item WHERE tenant_id = 1
  AND (delivery_id IN (SELECT delivery_id FROM _demo_deliveries)
       OR order_item_id IN (SELECT item_id FROM _demo_order_items));
DELETE FROM biz_delivery WHERE delivery_id IN (SELECT delivery_id FROM _demo_deliveries);
DELETE FROM biz_pay_plan WHERE plan_id IN (SELECT plan_id FROM _demo_plans);
DELETE FROM biz_order_status_log WHERE order_id IN (SELECT order_id FROM _demo_orders);
DELETE FROM biz_order_change_log WHERE order_id IN (SELECT order_id FROM _demo_orders);
DELETE FROM biz_order_item WHERE item_id IN (SELECT item_id FROM _demo_order_items);
DELETE FROM biz_order WHERE order_id IN (SELECT order_id FROM _demo_orders);
DELETE FROM biz_quote_item WHERE quote_id IN (SELECT quote_id FROM _demo_quotes);
DELETE FROM biz_quote WHERE quote_id IN (SELECT quote_id FROM _demo_quotes);
DELETE FROM biz_attachment WHERE tenant_id = 1
  AND ((biz_type = 'customer' AND biz_id IN (SELECT customer_id FROM _demo_customers))
       OR (biz_type = 'quote' AND biz_id IN (SELECT quote_id FROM _demo_quotes))
       OR (biz_type = 'order' AND biz_id IN (SELECT order_id FROM _demo_orders))
       OR (biz_type = 'delivery' AND biz_id IN (SELECT delivery_id FROM _demo_deliveries))
       OR (biz_type = 'invoice' AND biz_id IN (SELECT invoice_id FROM _demo_invoices))
       OR (biz_type = 'payment' AND biz_id IN (SELECT payment_id FROM _demo_payments))
       OR (biz_type = 'statement' AND biz_id IN (SELECT statement_id FROM _demo_statements)));
DELETE FROM biz_product_price WHERE tenant_id = 1
  AND (product_id IN (SELECT product_id FROM _demo_products)
       OR (source_type = '10' AND source_id IN (SELECT quote_id FROM _demo_quotes))
       OR (source_type = '20' AND source_id IN (SELECT order_id FROM _demo_orders)));
DELETE FROM crm_follow_up WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
DELETE FROM crm_contact WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
DELETE FROM crm_invoice_title WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
DELETE FROM crm_owner_change WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
DELETE FROM biz_product WHERE product_id IN (SELECT product_id FROM _demo_products);
DELETE FROM crm_customer WHERE customer_id IN (SELECT customer_id FROM _demo_customers);

SELECT '客户' AS 项目, count(*)::text AS 数量 FROM crm_customer WHERE tenant_id = 1 AND customer_code LIKE 'DEMO-%'
UNION ALL
SELECT '联系人' AS 项目, count(*)::text AS 数量 FROM crm_contact WHERE tenant_id = 1 AND customer_id IN (SELECT customer_id FROM crm_customer WHERE customer_code LIKE 'DEMO-%')
UNION ALL
SELECT '产品' AS 项目, count(*)::text AS 数量 FROM biz_product WHERE tenant_id = 1 AND product_code LIKE 'DEMO-%'
UNION ALL
SELECT '报价' AS 项目, count(*)::text AS 数量 FROM biz_quote WHERE tenant_id = 1 AND quote_no LIKE 'DEMO-%'
UNION ALL
SELECT '订单' AS 项目, count(*)::text AS 数量 FROM biz_order WHERE tenant_id = 1 AND order_no LIKE 'DEMO-%'
UNION ALL
SELECT '订单明细' AS 项目, count(*)::text AS 数量 FROM biz_order_item WHERE tenant_id = 1 AND order_id IN (SELECT order_id FROM biz_order WHERE order_no LIKE 'DEMO-%')
UNION ALL
SELECT '发货单' AS 项目, count(*)::text AS 数量 FROM biz_delivery WHERE tenant_id = 1 AND delivery_no LIKE 'DEMO-%'
UNION ALL
SELECT '发票' AS 项目, count(*)::text AS 数量 FROM biz_invoice WHERE tenant_id = 1 AND invoice_no LIKE 'DEMO-%'
UNION ALL
SELECT '收款单' AS 项目, count(*)::text AS 数量 FROM biz_payment WHERE tenant_id = 1 AND payment_no LIKE 'DEMO-%'
UNION ALL
SELECT '回款计划' AS 项目, count(*)::text AS 数量 FROM biz_pay_plan WHERE tenant_id = 1 AND order_id IN (SELECT order_id FROM biz_order WHERE order_no LIKE 'DEMO-%')
UNION ALL
SELECT '对账单' AS 项目, count(*)::text AS 数量 FROM biz_statement WHERE tenant_id = 1 AND statement_no LIKE 'DEMO-%'
UNION ALL
SELECT '期初应收' AS 项目, count(*)::text AS 数量 FROM biz_ar_opening WHERE tenant_id = 1 AND order_no LIKE 'DEMO-%'
UNION ALL
SELECT '预警消息' AS 项目, count(*)::text AS 数量 FROM biz_alert WHERE tenant_id = 1 AND biz_no LIKE 'DEMO-%'
UNION ALL
SELECT '审批实例' AS 项目, count(*)::text AS 数量 FROM sys_approval_instance WHERE tenant_id = 1 AND biz_no LIKE 'DEMO-%';

COMMIT;
