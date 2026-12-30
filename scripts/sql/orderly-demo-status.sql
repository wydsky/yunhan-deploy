-- =============================================================================
-- 订单管家（yunhan-orderly）演示数据
-- 由 scripts/tools/gen_orderly_demo_sql.py 生成，请勿手工修改。
-- 主数据统一带 DEMO- 前缀，不占用 biz_sequence；日期相对 CURRENT_DATE 生成。
-- 仅支持 PostgreSQL（部署栈只使用 PostgreSQL 17）。
-- =============================================================================
-- 用途：查看当前演示数据量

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

SELECT status AS 订单状态, count(*) AS 数量
FROM biz_order
WHERE tenant_id = 1 AND order_no LIKE 'DEMO-%'
GROUP BY status
ORDER BY status;
