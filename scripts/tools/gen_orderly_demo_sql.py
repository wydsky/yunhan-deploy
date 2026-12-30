#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成订单管家（yunhan-orderly）演示数据 SQL（PostgreSQL 17）。

产物：
  scripts/sql/orderly-demo-seed.sql   写入演示数据（先清除旧演示数据，幂等）
  scripts/sql/orderly-demo-clear.sql  一键清空演示数据（按 DEMO- 前缀 + 关联关系）
  scripts/sql/orderly-demo-status.sql 查看当前演示数据量

约定：
  - 客户/产品/单号等主数据统一带 `DEMO-` 前缀；单号不占用 biz_sequence（不会影响后续正常单据编号）。
  - 日期全部写成相对 CURRENT_DATE 的 SQL 表达式，任何时候执行都能得到「最近几个月」的演示数据；
    驾驶舱月度趋势、逾期账龄、临期预警、本月订单/回款等都有数。
  - 金额按后端 money.rs 口径计算：含税金额按行四舍五入到分（ROUND_HALF_UP），
    行 `不含税 + 税额 == 含税`，表头合计 = 各行之和。
  - 仅支持 PostgreSQL（部署环境只使用 PostgreSQL 17）；清理覆盖演示客户/产品名下的全部业务单据，
    包括用户后续挂在演示客户上的单据、收付款核销、对账明细、审批与预警，清理后回到初始干净状态。

用法：
  python scripts/tools/gen_orderly_demo_sql.py
"""

from __future__ import annotations

from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path

TENANT = 1
OWNER = 1
DEPT = 103
OPERATOR = "admin"
OPERATOR_NAME = "管理员"

TWO = Decimal("0.01")
FOUR = Decimal("0.0001")


def D(v) -> Decimal:
    return v if isinstance(v, Decimal) else Decimal(str(v))


def q2(v: Decimal) -> Decimal:
    return v.quantize(TWO, rounding=ROUND_HALF_UP)


def q4(v: Decimal) -> Decimal:
    return v.quantize(FOUR, rounding=ROUND_HALF_UP)


class Raw(str):
    """原样写入 SQL 的表达式（日期、子查询等）。"""


# ---------------------------------------------------------------------------
# 日期表达式（全部相对 CURRENT_DATE，保证任何时候执行都落在最近几个月）
# ---------------------------------------------------------------------------
def d(offset: int) -> Raw:
    if offset == 0:
        return Raw("CURRENT_DATE")
    return Raw(f"(CURRENT_DATE - {-offset})") if offset < 0 else Raw(f"(CURRENT_DATE + {offset})")


def month_start(offset: int) -> Raw:
    if offset == 0:
        return Raw("(date_trunc('month', CURRENT_DATE)::date)")
    return Raw(f"((date_trunc('month', CURRENT_DATE)::date - INTERVAL '{abs(offset)} months')::date)")


def mdate(offset: int, day: int) -> Raw:
    base = month_start(offset)
    if day == 0:
        return base
    return Raw(f"({base} + {day})")


def month_end(offset: int) -> Raw:
    start = month_start(offset)
    return Raw(f"((({start} + INTERVAL '1 month')::date) - 1)")


def add_days(expr, n: int) -> Raw:
    s = str(expr)
    if n == 0:
        return Raw(s)
    return Raw(f"({s} + {n})") if n > 0 else Raw(f"({s} - {-n})")


def ts(date_expr, hhmm: str) -> Raw:
    return Raw(f"({date_expr} + TIME '{hhmm}')")


def mts(offset: int, day: int, hhmm: str) -> Raw:
    return ts(mdate(offset, day), hhmm)


def sql_val(v) -> str:
    if isinstance(v, Raw):
        return str(v)
    if v is None:
        return "NULL"
    if isinstance(v, bool):
        return "1" if v else "0"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, Decimal):
        return format(v, "f")
    return "'" + str(v).replace("'", "''") + "'"


def insert(table: str, cols: list[str], rows: list[list]) -> str:
    values = ",\n".join("(" + ", ".join(sql_val(v) for v in row) + ")" for row in rows)
    col_sql = ", ".join(cols)
    return f"INSERT INTO {table} ({col_sql}) VALUES\n{values};"


def sub(select: str) -> Raw:
    return Raw(f"({select})")


def customer_id(code: str) -> Raw:
    return sub(f"SELECT customer_id FROM crm_customer WHERE tenant_id = {TENANT} AND customer_code = '{code}'")


def product_id(code: str) -> Raw:
    return sub(f"SELECT product_id FROM biz_product WHERE tenant_id = {TENANT} AND product_code = '{code}'")


def quote_id(no: str) -> Raw:
    return sub(f"SELECT quote_id FROM biz_quote WHERE tenant_id = {TENANT} AND quote_no = '{no}'")


def order_id(no: str) -> Raw:
    return sub(f"SELECT order_id FROM biz_order WHERE tenant_id = {TENANT} AND order_no = '{no}'")


def order_item_id(order_no: str, line_no: int) -> Raw:
    return sub(
        f"SELECT item_id FROM biz_order_item WHERE tenant_id = {TENANT} "
        f"AND order_id = {order_id(order_no)} AND line_no = {line_no}"
    )


def delivery_id(no: str) -> Raw:
    return sub(f"SELECT delivery_id FROM biz_delivery WHERE tenant_id = {TENANT} AND delivery_no = '{no}'")


def invoice_id(no: str) -> Raw:
    return sub(f"SELECT invoice_id FROM biz_invoice WHERE tenant_id = {TENANT} AND invoice_no = '{no}'")


def payment_id(no: str) -> Raw:
    return sub(f"SELECT payment_id FROM biz_payment WHERE tenant_id = {TENANT} AND payment_no = '{no}'")


def plan_id(order_no: str, seq_no: int) -> Raw:
    return sub(
        f"SELECT plan_id FROM biz_pay_plan WHERE tenant_id = {TENANT} "
        f"AND order_id = {order_id(order_no)} AND seq_no = {seq_no}"
    )


def title_id(customer_code: str) -> Raw:
    return sub(
        f"SELECT title_id FROM crm_invoice_title WHERE tenant_id = {TENANT} "
        f"AND customer_id = {customer_id(customer_code)} AND is_default = '1'"
    )


def primary_contact(customer_code: str) -> Raw:
    return sub(
        f"SELECT contact_id FROM crm_contact WHERE tenant_id = {TENANT} "
        f"AND customer_id = {customer_id(customer_code)} AND is_primary = '1' LIMIT 1"
    )


def statement_id(no: str) -> Raw:
    return sub(f"SELECT statement_id FROM biz_statement WHERE tenant_id = {TENANT} AND statement_no = '{no}'")


def opening_batch_id(file_name: str) -> Raw:
    return sub(f"SELECT batch_id FROM biz_ar_opening_batch WHERE tenant_id = {TENANT} AND file_name = '{file_name}'")


def approval_instance_id(biz_no: str) -> Raw:
    return sub(
        f"SELECT instance_id FROM sys_approval_instance WHERE tenant_id = {TENANT} "
        f"AND biz_type = 'quote' AND biz_no = '{biz_no}'"
    )


# ---------------------------------------------------------------------------
# 基础资料
# ---------------------------------------------------------------------------
CUSTOMERS = [
    dict(
        code="DEMO-C001", name="华南智造科技有限公司", short="华南智造", industry="智能制造",
        level="A", source="展会", province="广东省", city="深圳市",
        address="深圳市南山区科技园南路 88 号", credit_limit=D("800000.00"), credit_days=30,
        pay_terms="月结 30 天", first_deal=mdate(-6, 8), tax_no="91440300MA5DEMO01A",
        bank_name="招商银行深圳科技园支行", bank_account="755900000000001",
        reg_phone="0755-88001001", remark="演示客户（可一键清理）",
        contacts=[
            dict(name="张伟", position="采购总监", phone="13800001001", wechat="wx_demo_c001", email="zhang.wei@example.com", primary=True),
            dict(name="李娜", position="采购专员", phone="13800001002", wechat="wx_demo_c001b", email="li.na@example.com", primary=False),
        ],
    ),
    dict(
        code="DEMO-C002", name="江南自动化设备有限公司", short="江南自动化", industry="自动化设备",
        level="B", source="老客户介绍", province="江苏省", city="苏州市",
        address="苏州市工业园区星湖街 168 号", credit_limit=D("300000.00"), credit_days=30,
        pay_terms="月结 30 天", first_deal=mdate(-8, 10), tax_no="91320500MA5DEMO02B",
        bank_name="中国建设银行苏州工业园区支行", bank_account="322501000000002",
        reg_phone="0512-66002002", remark="演示客户（可一键清理）",
        contacts=[
            dict(name="王强", position="采购经理", phone="13800002001", wechat="wx_demo_c002", email="wang.qiang@example.com", primary=True),
            dict(name="赵敏", position="财务主管", phone="13800002002", wechat="wx_demo_c002b", email="zhao.min@example.com", primary=False),
        ],
    ),
    dict(
        code="DEMO-C003", name="北方能源集团有限公司", short="北方能源", industry="新能源",
        level="A", source="招投标", province="北京市", city="北京市",
        address="北京市朝阳区建国路 99 号", credit_limit=D("1000000.00"), credit_days=45,
        pay_terms="月结 45 天", first_deal=mdate(-2, 10), tax_no="91110100MA5DEMO03C",
        bank_name="中国工商银行北京朝阳支行", bank_account="020000000000003",
        reg_phone="010-66003003", remark="演示客户（可一键清理）",
        contacts=[
            dict(name="刘洋", position="供应链总监", phone="13800003001", wechat="wx_demo_c003", email="liu.yang@example.com", primary=True),
            dict(name="陈静", position="采购主管", phone="13800003002", wechat="wx_demo_c003b", email="chen.jing@example.com", primary=False),
        ],
    ),
    dict(
        code="DEMO-C004", name="东海精密电子有限公司", short="东海精密", industry="电子制造",
        level="B", source="官网询盘", province="浙江省", city="宁波市",
        address="宁波市鄞州区科技路 66 号", credit_limit=D("400000.00"), credit_days=30,
        pay_terms="月结 30 天", first_deal=mdate(-1, 12), tax_no="91330200MA5DEMO04D",
        bank_name="宁波银行鄞州支行", bank_account="730100000000004",
        reg_phone="0574-87004004", remark="演示客户（可一键清理）",
        contacts=[
            dict(name="孙磊", position="采购经理", phone="13800004001", wechat="wx_demo_c004", email="sun.lei@example.com", primary=True),
        ],
    ),
    dict(
        code="DEMO-C005", name="西部物流装备有限公司", short="西部物流", industry="物流装备",
        level="C", source="渠道合作", province="四川省", city="成都市",
        address="成都市高新区天府大道 520 号", credit_limit=D("150000.00"), credit_days=15,
        pay_terms="月结 15 天", first_deal=mdate(-10, 5), tax_no="91510100MA5DEMO05E",
        bank_name="中国银行成都高新支行", bank_account="120200000000005",
        reg_phone="028-85005005", remark="演示客户（可一键清理）",
        contacts=[
            dict(name="周涛", position="采购主管", phone="13800005001", wechat="wx_demo_c005", email="zhou.tao@example.com", primary=True),
        ],
    ),
    dict(
        code="DEMO-C006", name="中原水务科技有限公司", short="中原水务", industry="环保水务",
        level="C", source="电话开发", province="河南省", city="郑州市",
        address="郑州市金水区花园路 18 号", credit_limit=D("200000.00"), credit_days=30,
        pay_terms="月结 30 天", first_deal=mdate(-7, 10), tax_no="91410100MA5DEMO06F",
        bank_name="中原银行郑州分行", bank_account="410100000000006",
        reg_phone="0371-66006006", remark="演示客户（可一键清理）",
        contacts=[
            dict(name="吴婷", position="采购专员", phone="13800006001", wechat="wx_demo_c006", email="wu.ting@example.com", primary=True),
        ],
    ),
]
CUSTOMER = {c["code"]: c for c in CUSTOMERS}

PRODUCTS = [
    dict(code="DEMO-P001", name="智能网关 YG-100", spec="4G/以太网双模", unit="台", category="电子设备",
         ref_price=D("2800.00"), min_price=D("2400.00"), rate=D("0.13"), remark="演示产品"),
    dict(code="DEMO-P002", name="温湿度传感器 TH-20", spec="-40~85℃ 高精度", unit="只", category="传感器",
         ref_price=D("320.00"), min_price=D("260.00"), rate=D("0.13"), remark="演示产品"),
    dict(code="DEMO-P003", name="工业路由器 IR-500", spec="5G 双频千兆", unit="台", category="网络设备",
         ref_price=D("4600.00"), min_price=D("4000.00"), rate=D("0.13"), remark="演示产品"),
    dict(code="DEMO-P004", name="数据采集模块 DAQ-8", spec="8 通道模拟量", unit="块", category="电子设备",
         ref_price=D("1200.00"), min_price=D("1000.00"), rate=D("0.13"), remark="演示产品"),
    dict(code="DEMO-P005", name="云平台年服务（标准版）", spec="100 点位/年", unit="套", category="软件服务",
         ref_price=D("12000.00"), min_price=D("10000.00"), rate=D("0.06"), remark="演示产品"),
    dict(code="DEMO-P006", name="现场安装调试服务", spec="工程师上门", unit="次", category="技术服务",
         ref_price=D("1500.00"), min_price=D("1200.00"), rate=D("0.06"), remark="演示产品"),
    dict(code="DEMO-P007", name="不锈钢控制柜 CC-600", spec="600×400×200mm", unit="台", category="机柜",
         ref_price=D("980.00"), min_price=D("850.00"), rate=D("0.13"), remark="演示产品"),
    dict(code="DEMO-P008", name="标准备件包 SP-KIT", spec="常用易损件 12 件套", unit="套", category="配件",
         ref_price=D("260.00"), min_price=D("200.00"), rate=D("0.13"), remark="演示产品"),
]
PRODUCT = {p["code"]: p for p in PRODUCTS}


def calc_lines(lines: list[tuple], mode: str = "1"):
    """按 money.rs 口径计算明细与表头（价格模式 1=不含税录入）。"""
    out = []
    subtotal = Decimal("0")
    tax_total = Decimal("0")
    total = Decimal("0")
    for line_no, item in enumerate(lines, start=1):
        pcode, qty_raw, price_raw, rate_raw = item
        p = PRODUCT[pcode]
        qty = D(qty_raw)
        price = D(price_raw)
        rate = D(rate_raw)
        if mode == "1":
            amount_excl = q2(qty * price)
            tax = q2(amount_excl * rate)
            amount_incl = amount_excl + tax
            unit_excl = q4(price)
            unit_incl = q4(amount_incl / qty)
        else:
            amount_incl = q2(qty * price)
            amount_excl = q2(amount_incl / (Decimal("1") + rate))
            tax = amount_incl - amount_excl
            unit_excl = q4(amount_excl / qty)
            unit_incl = q4(price)
        out.append(
            dict(
                line_no=line_no, product_code=pcode, product=p, qty=qty,
                unit_price=price, unit_price_excl=unit_excl, unit_price_incl=unit_incl,
                tax_rate=rate, amount_excl=amount_excl, tax_amount=tax, amount_incl=amount_incl,
            )
        )
        subtotal += amount_excl
        tax_total += tax
        total += amount_incl
    return out, q2(subtotal), q2(tax_total), q2(total)


# ---------------------------------------------------------------------------
# 报价
# ---------------------------------------------------------------------------
QUOTE_SPECS = [
    dict(
        no="DEMO-QT-0001", customer="DEMO-C001", status="60", quote_date=mdate(-4, 5),
        delivery_days=15, sent_time=mts(-4, 6, "10:00"), accept_time=mts(-4, 8, "15:20"),
        converted_order="DEMO-SO-0001",
        lines=[
            ("DEMO-P001", 10, "2700.00", "0.13"),
            ("DEMO-P004", 20, "1150.00", "0.13"),
            ("DEMO-P006", 2, "1500.00", "0.06"),
        ],
        remark="年度框架首批采购，已转订单 DEMO-SO-0001",
    ),
    dict(
        no="DEMO-QT-0002", customer="DEMO-C002", status="40", quote_date=mdate(-1, 18),
        delivery_days=20, sent_time=mts(-1, 19, "09:30"), accept_time=mts(-1, 21, "16:10"),
        converted_order=None,
        lines=[
            ("DEMO-P003", 3, "4300.00", "0.13"),
            ("DEMO-P002", 25, "300.00", "0.13"),
        ],
        remark="客户已接受，待安排签约下单",
    ),
    dict(
        no="DEMO-QT-0003", customer="DEMO-C003", status="30", quote_date=d(-10),
        delivery_days=25, sent_time=ts(d(-10), "16:00"), accept_time=None,
        converted_order=None,
        lines=[
            ("DEMO-P001", 6, "2650.00", "0.13"),
            ("DEMO-P007", 10, "950.00", "0.13"),
        ],
        remark="已发送客户，等待商务确认",
    ),
    dict(
        no="DEMO-QT-0004", customer="DEMO-C004", status="20", quote_date=d(-3),
        delivery_days=30, sent_time=None, accept_time=None,
        converted_order=None,
        lines=[
            ("DEMO-P003", 15, "4500.00", "0.13"),
            ("DEMO-P005", 4, "11500.00", "0.06"),
            ("DEMO-P006", 5, "1500.00", "0.06"),
        ],
        remark="金额超过 10 万，提交老板审批",
    ),
    dict(
        no="DEMO-QT-0005", customer="DEMO-C005", status="10", quote_date=d(-1),
        delivery_days=15, sent_time=None, accept_time=None,
        converted_order=None,
        lines=[
            ("DEMO-P004", 10, "1150.00", "0.13"),
            ("DEMO-P002", 50, "300.00", "0.13"),
        ],
        remark="草稿，待补充报价明细后提交",
    ),
    dict(
        no="DEMO-QT-0006", customer="DEMO-C001", status="50", quote_date=mdate(-2, 1),
        delivery_days=20, sent_time=mts(-2, 2, "09:10"), accept_time=None,
        converted_order=None,
        lines=[
            ("DEMO-P008", 100, "230.00", "0.13"),
        ],
        remark="客户预算未批，报价已过有效期",
    ),
    dict(
        no="DEMO-QT-0007", customer="DEMO-C006", status="90", quote_date=mdate(-1, 8),
        delivery_days=15, sent_time=mts(-1, 9, "11:00"), accept_time=None,
        converted_order=None,
        lines=[
            ("DEMO-P003", 2, "4600.00", "0.13"),
        ],
        remark="报价高于客户预算，已驳回",
    ),
]


# ---------------------------------------------------------------------------
# 订单 / 发货 / 发票 / 回款计划
# ---------------------------------------------------------------------------
ORDER_SPECS = [
    dict(
        no="DEMO-SO-0001", customer="DEMO-C001", quote="DEMO-QT-0001", status="60",
        sign_date=mdate(-4, 12), delivery_date=mdate(-4, 27),
        customer_po_no="PO-HN-20260801",
        lines=[
            ("DEMO-P001", 10, "2700.00", "0.13"),
            ("DEMO-P004", 20, "1150.00", "0.13"),
            ("DEMO-P006", 2, "1500.00", "0.06"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0001", date=mdate(-4, 25), status="30", logistics="顺丰速运",
                 tracking="SF-DEMO-0001", sign_time=mts(-4, 26, "14:20"), sign_by="张伟",
                 items=[(1, 10), (2, 20), (3, 2)]),
        ],
        invoices=[
            dict(no="DEMO-IV-0001", date=mdate(-4, 27), inv_type="01", code="044031900001",
                 status="10", remark="年度框架首批订单开票"),
        ],
        plans=[
            dict(seq=1, name="定金", ratio=D("0.30"), base_type="01", base_date=mdate(-4, 12), credit_days=7),
            dict(seq=2, name="发货款", ratio=D("0.50"), base_type="02", base_date=mdate(-4, 25), credit_days=5),
            dict(seq=3, name="尾款", ratio=D("0.20"), base_type="02", base_date=mdate(-4, 25), credit_days=30),
        ],
        finish_time=mts(-4, 26, "14:20"),
        remark="年度框架首批订单，已交付并收清款项",
    ),
    dict(
        no="DEMO-SO-0002", customer="DEMO-C002", quote=None, status="60",
        sign_date=mdate(-3, 8), delivery_date=mdate(-3, 24),
        customer_po_no="PO-JN-20260901",
        lines=[
            ("DEMO-P003", 4, "4300.00", "0.13"),
            ("DEMO-P002", 30, "300.00", "0.13"),
            ("DEMO-P005", 1, "12000.00", "0.06"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0002", date=mdate(-3, 20), status="30", logistics="德邦物流",
                 tracking="DB-DEMO-0002", sign_time=mts(-3, 21, "10:30"), sign_by="王强",
                 items=[(1, 4), (2, 30), (3, 1)]),
        ],
        invoices=[
            dict(no="DEMO-IV-0002", date=mdate(-3, 21), inv_type="04", code="032002000004",
                 status="10", remark="电子普通发票"),
        ],
        plans=[
            dict(seq=1, name="发货款", ratio=D("1.00"), base_type="02", base_date=mdate(-3, 20), credit_days=15),
        ],
        finish_time=mts(-3, 21, "10:30"),
        remark="客户部分回款，尾款仍逾期",
    ),
    dict(
        no="DEMO-SO-0003", customer="DEMO-C003", quote=None, status="50",
        sign_date=mdate(-2, 10), delivery_date=mdate(-2, 28),
        customer_po_no="PO-BF-20261001",
        lines=[
            ("DEMO-P001", 20, "2650.00", "0.13"),
            ("DEMO-P007", 30, "950.00", "0.13"),
            ("DEMO-P008", 20, "240.00", "0.13"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0003", date=mdate(-2, 25), status="20", logistics="顺丰速运",
                 tracking="SF-DEMO-0003", sign_time=None, sign_by=None,
                 items=[(1, 20), (2, 30), (3, 20)]),
        ],
        invoices=[
            dict(no="DEMO-IV-0003", date=mdate(-2, 26), inv_type="01", code="011001900003",
                 status="10", remark="全额增值税专用发票"),
        ],
        plans=[
            dict(seq=1, name="发货款", ratio=D("0.60"), base_type="02", base_date=mdate(-2, 25), credit_days=30),
            dict(seq=2, name="尾款", ratio=D("0.40"), base_type="02", base_date=mdate(-2, 25), credit_days=90),
        ],
        finish_time=None,
        remark="大额项目，货已发出待客户签收，首期货款部分回款",
    ),
    dict(
        no="DEMO-SO-0004", customer="DEMO-C004", quote=None, status="40",
        sign_date=mdate(-1, 12), delivery_date=mdate(-1, 30),
        customer_po_no="PO-DH-20261101",
        lines=[
            ("DEMO-P004", 40, "1100.00", "0.13"),
            ("DEMO-P007", 10, "950.00", "0.13"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0004", date=mdate(-1, 20), status="20", logistics="中通快运",
                 tracking="ZT-DEMO-0004", sign_time=None, sign_by=None,
                 items=[(1, 25), (2, 5)]),
        ],
        invoices=[],
        plans=[
            dict(seq=1, name="发货款", ratio=D("0.50"), base_type="02", base_date=mdate(-1, 20), credit_days=15),
            dict(seq=2, name="尾款", ratio=D("0.50"), base_type="02", base_date=mdate(-1, 20), credit_days=60),
        ],
        finish_time=None,
        remark="分两批交付，首批已发出，剩余排产中",
    ),
    dict(
        no="DEMO-SO-0005", customer="DEMO-C001", quote=None, status="30",
        sign_date=mdate(0, 1), delivery_date=d(3),
        customer_po_no=None,
        lines=[
            ("DEMO-P001", 5, "2700.00", "0.13"),
            ("DEMO-P002", 20, "300.00", "0.13"),
        ],
        deliveries=[],
        invoices=[],
        plans=[
            dict(seq=1, name="定金", ratio=D("0.30"), base_type="01", base_date=mdate(0, 1), credit_days=7),
            dict(seq=2, name="发货款", ratio=D("0.70"), base_type="02", base_date=None, credit_days=30),
        ],
        finish_time=None,
        remark="交期临近，等待仓库安排发货",
    ),
    dict(
        no="DEMO-SO-0006", customer="DEMO-C005", quote=None, status="20",
        sign_date=mdate(0, 1), delivery_date=d(6),
        customer_po_no=None,
        lines=[
            ("DEMO-P001", 3, "2700.00", "0.13"),
            ("DEMO-P004", 10, "1150.00", "0.13"),
        ],
        deliveries=[],
        invoices=[],
        plans=[
            dict(seq=1, name="发货款", ratio=D("1.00"), base_type="02", base_date=None, credit_days=30),
        ],
        finish_time=None,
        remark="已确认订单，待排产转待发货",
    ),
    dict(
        no="DEMO-SO-0007", customer="DEMO-C006", quote=None, status="10",
        sign_date=d(-2), delivery_date=d(15),
        customer_po_no=None,
        lines=[
            ("DEMO-P005", 1, "12000.00", "0.06"),
            ("DEMO-P006", 2, "1500.00", "0.06"),
        ],
        deliveries=[],
        invoices=[],
        plans=[],
        finish_time=None,
        remark="新签待确认订单，等待商务审核",
    ),
    dict(
        no="DEMO-SO-0008", customer="DEMO-C002", quote=None, status="70",
        sign_date=mdate(-5, 15), delivery_date=add_days(mdate(-5, 15), 15),
        customer_po_no="PO-JN-20260702",
        prev_status="30",
        pause_reason="客户现场土建延期，申请暂缓发货",
        pause_time=mts(-5, 20, "14:00"),
        lines=[
            ("DEMO-P007", 50, "950.00", "0.13"),
            ("DEMO-P008", 30, "240.00", "0.13"),
        ],
        deliveries=[],
        invoices=[],
        plans=[],
        finish_time=None,
        remark="客户申请暂缓发货",
    ),
    dict(
        no="DEMO-SO-0009", customer="DEMO-C003", quote=None, status="80",
        sign_date=mdate(-2, 18), delivery_date=add_days(mdate(-2, 18), 20),
        customer_po_no="PO-BF-20261002",
        prev_status="20",
        cancel_reason="客户项目预算调整，双方协商一致取消",
        cancel_time=mts(-2, 20, "16:00"),
        lines=[
            ("DEMO-P003", 10, "4600.00", "0.13"),
        ],
        deliveries=[],
        invoices=[],
        plans=[],
        finish_time=None,
        remark="已取消订单（不计入经营报表）",
    ),
    dict(
        no="DEMO-SO-0010", customer="DEMO-C004", quote=None, status="30",
        sign_date=mdate(-1, 5), delivery_date=d(20),
        customer_po_no=None,
        lines=[
            ("DEMO-P003", 6, "4500.00", "0.13"),
            ("DEMO-P005", 1, "12000.00", "0.06"),
            ("DEMO-P006", 3, "1500.00", "0.06"),
        ],
        deliveries=[],
        invoices=[],
        plans=[
            dict(seq=1, name="定金", ratio=D("0.30"), base_type="01", base_date=mdate(-1, 5), credit_days=7),
            dict(seq=2, name="发货款", ratio=D("0.70"), base_type="02", base_date=None, credit_days=30),
        ],
        finish_time=None,
        remark="已收定金，等待排产发货",
    ),
    dict(
        no="DEMO-SO-0011", customer="DEMO-C006", quote=None, status="60",
        sign_date=mdate(-7, 10), delivery_date=mdate(-7, 26),
        customer_po_no="PO-ZY-20260501",
        lines=[
            ("DEMO-P004", 15, "1100.00", "0.13"),
            ("DEMO-P007", 12, "950.00", "0.13"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0005", date=mdate(-7, 22), status="30", logistics="顺丰速运",
                 tracking="SF-DEMO-0005", sign_time=mts(-7, 23, "09:40"), sign_by="吴婷",
                 items=[(1, 15), (2, 12)]),
        ],
        invoices=[
            dict(no="DEMO-IV-0004", date=mdate(-7, 25), inv_type="04", code="041002900004",
                 status="10", remark="电子普通发票"),
        ],
        plans=[
            dict(seq=1, name="全款", ratio=D("1.00"), base_type="02", base_date=mdate(-7, 22), credit_days=30),
        ],
        finish_time=mts(-7, 23, "09:40"),
        remark="已完成并全额回款",
    ),
    dict(
        no="DEMO-SO-0012", customer="DEMO-C005", quote=None, status="60",
        sign_date=mdate(-10, 5), delivery_date=mdate(-10, 25),
        customer_po_no="PO-XB-20260201",
        lines=[
            ("DEMO-P001", 8, "2700.00", "0.13"),
            ("DEMO-P004", 20, "1150.00", "0.13"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0006", date=mdate(-10, 18), status="30", logistics="德邦物流",
                 tracking="DB-DEMO-0006", sign_time=mts(-10, 20, "16:00"), sign_by="周涛",
                 items=[(1, 8), (2, 20)]),
        ],
        invoices=[
            dict(no="DEMO-IV-0005", date=mdate(-10, 22), inv_type="01", code="041001900005",
                 status="10", remark="增值税专用发票"),
        ],
        plans=[
            dict(seq=1, name="发货款", ratio=D("0.50"), base_type="02", base_date=mdate(-10, 18), credit_days=30),
            dict(seq=2, name="尾款", ratio=D("0.50"), base_type="02", base_date=mdate(-10, 18), credit_days=90),
        ],
        finish_time=mts(-10, 20, "16:00"),
        remark="账龄较长的逾期客户，用于展示 180 天以上账龄",
    ),
    dict(
        no="DEMO-SO-0013", customer="DEMO-C003", quote=None, status="50",
        sign_date=d(-20), delivery_date=d(-2),
        customer_po_no=None,
        lines=[
            ("DEMO-P002", 50, "300.00", "0.13"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0007", date=d(-8), status="20", logistics="顺丰速运",
                 tracking="SF-DEMO-0007", sign_time=None, sign_by=None,
                 items=[(1, 50)]),
        ],
        invoices=[],
        plans=[
            dict(seq=1, name="全款", ratio=D("1.00"), base_type="02", base_date=d(-8), credit_days=30),
        ],
        finish_time=None,
        remark="近期发货订单，应收账龄在 0–30 天",
    ),
    dict(
        no="DEMO-SO-0014", customer="DEMO-C002", quote=None, status="60",
        sign_date=mdate(-8, 10), delivery_date=mdate(-8, 24),
        customer_po_no="PO-JN-20260401",
        lines=[
            ("DEMO-P002", 100, "300.00", "0.13"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0008", date=mdate(-8, 20), status="30", logistics="德邦物流",
                 tracking="DB-DEMO-0008", sign_time=mts(-8, 22, "11:00"), sign_by="王强",
                 items=[(1, 100)]),
        ],
        invoices=[
            dict(no="DEMO-IV-0006", date=mdate(-8, 21), inv_type="04", code="032002900006",
                 status="10", remark="电子普通发票"),
        ],
        plans=[
            dict(seq=1, name="全款", ratio=D("1.00"), base_type="02", base_date=mdate(-8, 20), credit_days=15),
        ],
        finish_time=mts(-8, 22, "11:00"),
        remark="已完成并全额回款",
    ),
    dict(
        no="DEMO-SO-0015", customer="DEMO-C001", quote=None, status="60",
        sign_date=mdate(-6, 8), delivery_date=mdate(-6, 22),
        customer_po_no="PO-HN-20260601",
        lines=[
            ("DEMO-P007", 20, "950.00", "0.13"),
            ("DEMO-P008", 10, "240.00", "0.13"),
        ],
        deliveries=[
            dict(no="DEMO-DL-0009", date=mdate(-6, 18), status="30", logistics="顺丰速运",
                 tracking="SF-DEMO-0009", sign_time=mts(-6, 20, "15:30"), sign_by="张伟",
                 items=[(1, 20), (2, 10)]),
        ],
        invoices=[
            dict(no="DEMO-IV-0007", date=mdate(-6, 19), inv_type="01", code="044031900007",
                 status="10", remark="增值税专用发票"),
        ],
        plans=[
            dict(seq=1, name="全款", ratio=D("1.00"), base_type="02", base_date=mdate(-6, 18), credit_days=15),
        ],
        finish_time=mts(-6, 20, "15:30"),
        remark="已完成并全额回款",
    ),
]


# ---------------------------------------------------------------------------
# 收款单与核销
# ---------------------------------------------------------------------------
PAYMENTS = [
    dict(no="DEMO-PY-0001", customer="DEMO-C001", date=mdate(-4, 18), amount=D("17904.00"), method="01",
         bank_serial="BK-DEMO-0001", remark="定金到账",
         allocs=[("DEMO-SO-0001", 1, D("17904.00"))]),
    dict(no="DEMO-PY-0002", customer="DEMO-C001", date=mdate(-4, 29), amount=D("29840.00"), method="01",
         bank_serial="BK-DEMO-0002", remark="发货款到账",
         allocs=[("DEMO-SO-0001", 2, D("29840.00"))]),
    dict(no="DEMO-PY-0003", customer="DEMO-C001", date=mdate(-3, 20), amount=D("11936.00"), method="02",
         bank_serial="BK-DEMO-0003", remark="尾款（银行承兑）",
         allocs=[("DEMO-SO-0001", 3, D("11936.00"))]),
    dict(no="DEMO-PY-0004", customer="DEMO-C002", date=mdate(-3, 28), amount=D("30000.00"), method="01",
         bank_serial="BK-DEMO-0004", remark="发货款部分回款",
         allocs=[("DEMO-SO-0002", 1, D("30000.00"))]),
    dict(no="DEMO-PY-0005", customer="DEMO-C003", date=mdate(-2, 28), amount=D("50000.00"), method="01",
         bank_serial="BK-DEMO-0005", remark="首期货款",
         allocs=[("DEMO-SO-0003", 1, D("50000.00"))]),
    dict(no="DEMO-PY-0006", customer="DEMO-C004", date=mdate(-1, 28), amount=D("10000.00"), method="01",
         bank_serial="BK-DEMO-0006", remark="首批发货部分回款",
         allocs=[("DEMO-SO-0004", 1, D("10000.00"))]),
    dict(no="DEMO-PY-0007", customer="DEMO-C001", date=add_days(mdate(0, 1), 3), amount=D("6610.50"), method="01",
         bank_serial="BK-DEMO-0007", remark="新订单定金",
         allocs=[("DEMO-SO-0005", 1, D("6610.50"))]),
    dict(no="DEMO-PY-0008", customer="DEMO-C004", date=mdate(-1, 10), amount=D("14400.00"), method="01",
         bank_serial="BK-DEMO-0008", remark="订单定金",
         allocs=[("DEMO-SO-0010", 1, D("14400.00"))]),
    dict(no="DEMO-PY-0009", customer="DEMO-C006", date=mdate(-7, 27), amount=D("31527.00"), method="01",
         bank_serial="BK-DEMO-0009", remark="全款到账",
         allocs=[("DEMO-SO-0011", 1, D("31527.00"))]),
    dict(no="DEMO-PY-0010", customer="DEMO-C005", date=mdate(-10, 24), amount=D("10000.00"), method="01",
         bank_serial="BK-DEMO-0010", remark="发货款部分回款",
         allocs=[("DEMO-SO-0012", 1, D("10000.00"))]),
    dict(no="DEMO-PY-0011", customer="DEMO-C002", date=mdate(-8, 25), amount=D("33900.00"), method="01",
         bank_serial="BK-DEMO-0011", remark="全款到账",
         allocs=[("DEMO-SO-0014", 1, D("33900.00"))]),
    dict(no="DEMO-PY-0012", customer="DEMO-C001", date=mdate(-6, 25), amount=D("24182.00"), method="01",
         bank_serial="BK-DEMO-0012", remark="全款到账",
         allocs=[("DEMO-SO-0015", 1, D("24182.00"))]),
    dict(no="DEMO-PY-0013", customer="DEMO-C001", date=d(-7), amount=D("8000.00"), method="01",
         bank_serial="BK-DEMO-0013", remark="预收货款（待核销）",
         allocs=[]),
    dict(no="DEMO-PY-0014", customer="DEMO-C001", date=d(-1), amount=D("5000.00"), method="01",
         bank_serial="BK-DEMO-0014", remark="发货款部分预付",
         allocs=[("DEMO-SO-0005", 2, D("5000.00"))]),
]


# ---------------------------------------------------------------------------
# 对账单 / 期初应收 / 跟进 / 预警
# ---------------------------------------------------------------------------
FOLLOW_UPS = [
    dict(customer="DEMO-C001", type="phone", content="电话沟通年度框架协议执行进度，确认下一批网关与传感器采购计划。",
         next_follow=d(3), time=mts(-2, 15, "10:00")),
    dict(customer="DEMO-C001", type="visit", content="上门拜访并演示云平台数据看板，客户对可视化报表认可。",
         next_follow=d(10), time=mts(-1, 10, "14:00")),
    dict(customer="DEMO-C002", type="wechat", content="微信跟进报价 DEMO-QT-0002 的审批进展与合同签署安排。",
         next_follow=d(2), time=mts(-1, 20, "09:30")),
    dict(customer="DEMO-C004", type="phone", content="电话回访部分发货到货情况，提醒剩余货物排产交期。",
         next_follow=d(1), time=mts(-1, 25, "11:00")),
    dict(customer="DEMO-C005", type="visit", content="现场查看一期设备运行情况，沟通尾款回款安排。",
         next_follow=d(7), time=mts(-2, 25, "15:00")),
]


# ---------------------------------------------------------------------------
# 构造数据
# ---------------------------------------------------------------------------
def build():
    out: list[str] = []

    # ---------------- 客户 ----------------
    rows = []
    for c in CUSTOMERS:
        now_text = mts(-10, 5, "09:00") if c["code"] == "DEMO-C005" else mts(-6, 1, "09:00")
        rows.append([
            TENANT, c["code"], c["name"], c["short"], c["tax_no"], c["industry"], c["level"], c["source"],
            c["province"], c["city"], c["address"], None, OWNER, DEPT, "0",
            c["credit_limit"], c["credit_days"], c["pay_terms"], c["first_deal"], c["remark"],
            "0", OPERATOR, now_text, OPERATOR, now_text,
        ])
    out.append(insert("crm_customer", [
        "tenant_id", "customer_code", "customer_name", "short_name", "credit_code", "industry", "level",
        "source", "province", "city", "address", "website", "owner_id", "dept_id", "status",
        "credit_limit", "credit_days", "pay_terms", "first_deal_date", "remark",
        "del_flag", "create_by", "create_time", "update_by", "update_time",
    ], rows))

    # ---------------- 联系人 ----------------
    rows = []
    for c in CUSTOMERS:
        for ct in c["contacts"]:
            t = mts(-6, 1, "09:05")
            rows.append([
                TENANT, customer_id(c["code"]), ct["name"], ct["position"], ct["phone"], ct["wechat"],
                ct["email"], "1" if ct["primary"] else "0", None,
                "0", OPERATOR, t, OPERATOR, t,
            ])
    out.append(insert("crm_contact", [
        "tenant_id", "customer_id", "contact_name", "position", "phone", "wechat", "email",
        "is_primary", "remark", "del_flag", "create_by", "create_time", "update_by", "update_time",
    ], rows))

    # ---------------- 发票抬头 ----------------
    rows = []
    for c in CUSTOMERS:
        t = mts(-6, 1, "09:10")
        rows.append([
            TENANT, customer_id(c["code"]), c["name"], c["tax_no"], c["bank_name"], c["bank_account"],
            c["address"], c["reg_phone"], "1", "0", OPERATOR, t, OPERATOR, t,
        ])
    out.append(insert("crm_invoice_title", [
        "tenant_id", "customer_id", "title_name", "tax_no", "bank_name", "bank_account",
        "reg_address", "reg_phone", "is_default", "del_flag", "create_by", "create_time",
        "update_by", "update_time",
    ], rows))

    # ---------------- 跟进记录 ----------------
    rows = []
    for f in FOLLOW_UPS:
        rows.append([
            TENANT, customer_id(f["customer"]), primary_contact(f["customer"]), f["type"], f["content"],
            f["next_follow"], OWNER, None, "0", OPERATOR, f["time"], OPERATOR, f["time"],
        ])
    out.append(insert("crm_follow_up", [
        "tenant_id", "customer_id", "contact_id", "follow_type", "content", "next_follow_date",
        "owner_id", "file_ids", "del_flag", "create_by", "create_time", "update_by", "update_time",
    ], rows))

    # ---------------- 产品 ----------------
    rows = []
    for p in PRODUCTS:
        t = mts(-10, 1, "09:15")
        rows.append([
            TENANT, p["code"], p["name"], p["spec"], p["unit"], p["category"], p["ref_price"], p["min_price"],
            p["rate"], "0", p["remark"], "0", OPERATOR, t, OPERATOR, t,
        ])
    out.append(insert("biz_product", [
        "tenant_id", "product_code", "product_name", "spec", "unit", "category", "ref_price", "min_price",
        "tax_rate", "status", "remark", "del_flag", "create_by", "create_time", "update_by", "update_time",
    ], rows))

    # ---------------- 报价 ----------------
    quotes_built = []
    q_rows = []
    qi_rows = []
    qp_rows = []  # 产品成交价快照（报价）
    for q in QUOTE_SPECS:
        lines, subtotal, tax_total, total = calc_lines(q["lines"])
        c = CUSTOMER[q["customer"]]
        qdate = q["quote_date"]
        vdate = add_days(qdate, 30)
        ddate = add_days(qdate, q["delivery_days"])
        create_time = ts(qdate, "09:00")
        q_rows.append([
            TENANT, q["no"], customer_id(q["customer"]), primary_contact(q["customer"]), qdate, vdate,
            "CNY", D("1"), c["pay_terms"], "1", q["delivery_days"], ddate,
            subtotal, tax_total, D("0"), D("0"), D("0"), total,
            q["status"], OWNER, DEPT, q["sent_time"], q["accept_time"], None,
            q["remark"], "0", OPERATOR, create_time, OPERATOR, create_time, 0,
        ])
        for ln in lines:
            qi_rows.append([
                TENANT, quote_id(q["no"]), ln["line_no"], product_id(ln["product_code"]),
                ln["product"]["name"], ln["product"]["spec"], ln["product"]["unit"], ln["qty"],
                ln["unit_price"], ln["unit_price_excl"], ln["unit_price_incl"], ln["tax_rate"],
                ln["amount_excl"], ln["tax_amount"], ln["amount_incl"], ddate, None,
            ])
            qp_rows.append([
                TENANT, product_id(ln["product_code"]), customer_id(q["customer"]), "10", quote_id(q["no"]),
                ln["unit_price_excl"], ln["tax_rate"], ln["qty"], qdate, create_time,
            ])
        quotes_built.append(dict(spec=q, lines=lines, subtotal=subtotal, tax_total=tax_total, total=total))
    out.append(insert("biz_quote", [
        "tenant_id", "quote_no", "customer_id", "contact_id", "quote_date", "valid_until",
        "currency", "exchange_rate", "pay_terms", "price_mode", "delivery_days", "delivery_date",
        "subtotal", "tax_amount", "freight", "discount", "adjustment_amount", "total_amount",
        "status", "owner_id", "dept_id", "sent_time", "accept_time", "converted_order_id",
        "remark", "del_flag", "create_by", "create_time", "update_by", "update_time", "version",
    ], q_rows))
    out.append(insert("biz_quote_item", [
        "tenant_id", "quote_id", "line_no", "product_id", "product_name", "spec", "unit", "qty",
        "unit_price", "unit_price_excl", "unit_price_incl", "tax_rate", "amount_excl", "tax_amount",
        "amount_incl", "delivery_date", "remark",
    ], qi_rows))

    # ---------------- 订单基础计算 ----------------
    orders_built = []
    for o in ORDER_SPECS:
        lines, subtotal, tax_total, total = calc_lines(o["lines"])
        first_delivery = o["deliveries"][0]["date"] if o["deliveries"] else None
        if o["deliveries"] and len(o["deliveries"]) > 1:
            # 本数据集每个订单只建一张发货单；如后续扩展多张，取最早一张
            first_delivery = o["deliveries"][0]["date"]
        orders_built.append(dict(spec=o, lines=lines, subtotal=subtotal, tax_total=tax_total, total=total,
                                 first_delivery=first_delivery))
    ORDER_BY_NO = {b["spec"]["no"]: b for b in orders_built}

    # 收款核销汇总（计划已收 / 订单已收 / 收款单已核销）
    plan_received = {}
    order_received = {}
    for p in PAYMENTS:
        for order_no, seq, amount in p["allocs"]:
            plan_received[(order_no, seq)] = plan_received.get((order_no, seq), Decimal("0")) + amount
            order_received[order_no] = order_received.get(order_no, Decimal("0")) + amount
    for p in PAYMENTS:
        allocated = sum((a[2] for a in p["allocs"]), Decimal("0"))
        assert allocated <= p["amount"], f"{p['no']} 核销金额超过收款金额"
        p["allocated"] = q2(allocated)
        p["status"] = "20" if q2(allocated) == q2(p["amount"]) else "10"

    # 订单计划金额：按比例拆分，最后一期兜底尾差
    for ob in orders_built:
        specs = ob["spec"]["plans"]
        if not specs:
            ob["plans"] = []
            continue
        total = ob["total"]
        used = Decimal("0")
        plans = []
        for idx, ps in enumerate(specs):
            if idx == len(specs) - 1:
                amount = q2(total - used)
            else:
                amount = q2(total * ps["ratio"])
                used += amount
            if ps["base_date"] is not None:
                plan_date = add_days(ps["base_date"], ps["credit_days"])
            else:
                plan_date = add_days(ob["spec"]["sign_date"], ps["credit_days"])
            plans.append(dict(ps=ps, amount=q2(amount), plan_date=plan_date,
                              received=q2(plan_received.get((ob["spec"]["no"], ps["seq"]), Decimal("0")))))
        assert sum((p["amount"] for p in plans), Decimal("0")) == total, f"{ob['spec']['no']} 回款计划合计不等于订单总额"
        ob["plans"] = plans

    # 发货明细 & 已发金额
    for ob in orders_built:
        spec = ob["spec"]
        delivered = {ln["line_no"]: Decimal("0") for ln in ob["lines"]}
        for dl in spec["deliveries"]:
            for line_no, qty in dl["items"]:
                delivered[line_no] += D(qty)
        for ln in ob["lines"]:
            dq = delivered[ln["line_no"]]
            assert dq <= ln["qty"], f"{spec['no']} 行 {ln['line_no']} 超发"
            ln["delivered_qty"] = dq
        delivered_amount = Decimal("0")
        for ln in ob["lines"]:
            if ln["delivered_qty"] >= ln["qty"] and ln["qty"] != 0:
                delivered_amount += ln["amount_incl"]
            else:
                delivered_amount += q2(ln["delivered_qty"] * ln["unit_price_incl"])
        ob["delivered_amount"] = q2(delivered_amount)
        # 发票
        ob["invoice_built"] = []
        invoiced_amount = Decimal("0")
        for inv in spec["invoices"]:
            net = q2(sum((ln["amount_excl"] for ln in ob["lines"]), Decimal("0")))
            tax = q2(sum((ln["tax_amount"] for ln in ob["lines"]), Decimal("0")))
            gross = q2(sum((ln["amount_incl"] for ln in ob["lines"]), Decimal("0")))
            ob["invoice_built"].append(dict(spec=inv, net=net, tax=tax, gross=gross))
            if inv["status"] != "20":
                invoiced_amount += gross
        ob["invoiced_amount"] = q2(invoiced_amount)
        ob["received_amount"] = q2(order_received.get(spec["no"], Decimal("0")))
        # 开票数量：整单开票时等于订单数量
        for ln in ob["lines"]:
            ln["invoiced_qty"] = ln["qty"] if ob["invoice_built"] else Decimal("0")
        ob["delivered"] = delivered

    # ---------------- 订单 ----------------
    o_rows = []
    oi_rows = []
    log_rows = []
    op_rows = []
    for ob in orders_built:
        spec = ob["spec"]
        c = CUSTOMER[spec["customer"]]
        ct = c["contacts"][0]
        create_time = ts(spec["sign_date"], "09:30")
        status = spec["status"]
        logs = []
        logs.append((None, "10", "create", None, create_time))
        if status != "10":
            logs.append(("10", "20", "confirm", None, ts(spec["sign_date"], "10:15")))
        if status in ("30", "40", "50", "60", "70"):
            logs.append(("20", "30", "toShip", None, ts(spec["sign_date"], "11:00")))
        if status == "70":
            logs.append(("30", "70", "suspend", spec.get("pause_reason"), spec["pause_time"]))
        if status == "80":
            # 取消：先确认再取消（OO9 未到 toShip）
            logs = [logs[0], logs[1], ("20", "80", "cancel", spec.get("cancel_reason"), spec["cancel_time"])]
        if status in ("40", "50", "60"):
            if status == "40":
                dl = spec["deliveries"][0]
                logs.append(("30", "40", "partialDeliver", f"发货单 {dl['no']} 确认发货", ts(dl["date"], "15:00")))
            else:
                dl = spec["deliveries"][0]
                logs.append(("30", "50", "allDeliver", f"发货单 {dl['no']} 确认发货", ts(dl["date"], "15:00")))
                if status == "60":
                    sign_t = dl["sign_time"] or ts(dl["date"], "16:00")
                    logs.append(("50", "60", "signAll", f"发货单 {dl['no']} 签收", sign_t))
        for frm, to, action, reason, t in logs:
            log_rows.append([TENANT, order_id(spec["no"]), frm, to, action, reason, OWNER, OPERATOR_NAME, t])
        update_time = logs[-1][4]

        o_rows.append([
            TENANT, spec["no"], customer_id(spec["customer"]), primary_contact(spec["customer"]),
            spec.get("customer_po_no"), "2" if spec.get("quote") else "1",
            quote_id(spec["quote"]) if spec.get("quote") else None,
            spec["sign_date"], spec["delivery_date"], "CNY", D("1"), "01", c["credit_days"], c["pay_terms"],
            "1", ob["subtotal"], ob["tax_total"], D("0"), D("0"), D("0"), ob["total"],
            ob["first_delivery"], ob["delivered_amount"], ob["invoiced_amount"], ob["received_amount"],
            status, spec.get("prev_status"), OWNER, DEPT, ct["name"], ct["phone"], c["address"],
            spec.get("pause_reason"), spec.get("cancel_reason"), spec.get("finish_time"),
            spec["remark"], "0", OPERATOR, create_time, OPERATOR, update_time, len(logs),
        ])
        for ln in ob["lines"]:
            oi_rows.append([
                TENANT, order_id(spec["no"]), ln["line_no"], product_id(ln["product_code"]),
                ln["product"]["name"], ln["product"]["spec"], ln["product"]["unit"], ln["qty"],
                ln["unit_price"], ln["unit_price_excl"], ln["unit_price_incl"], ln["tax_rate"],
                ln["amount_excl"], ln["tax_amount"], ln["amount_incl"], ln["delivered_qty"], ln["invoiced_qty"],
                spec["delivery_date"], None,
            ])
        # 订单成交价快照
        for ln in ob["lines"]:
            op_rows.append([
                TENANT, product_id(ln["product_code"]), customer_id(spec["customer"]), "20", order_id(spec["no"]),
                ln["unit_price_excl"], ln["tax_rate"], ln["qty"], spec["sign_date"], create_time,
            ])

    out.append(insert("biz_order", [
        "tenant_id", "order_no", "customer_id", "contact_id", "customer_po_no", "source", "quote_id",
        "sign_date", "delivery_date", "currency", "exchange_rate", "pay_method", "credit_days", "pay_terms",
        "price_mode", "subtotal", "tax_amount", "freight", "discount", "adjustment_amount", "total_amount",
        "first_delivery_date", "delivered_amount", "invoiced_amount", "received_amount",
        "status", "prev_status", "owner_id", "dept_id", "receiver_name", "receiver_phone", "receiver_addr",
        "pause_reason", "cancel_reason", "finish_time", "remark", "del_flag",
        "create_by", "create_time", "update_by", "update_time", "version",
    ], o_rows))
    out.append(insert("biz_order_item", [
        "tenant_id", "order_id", "line_no", "product_id", "product_name", "spec", "unit", "qty",
        "unit_price", "unit_price_excl", "unit_price_incl", "tax_rate", "amount_excl", "tax_amount",
        "amount_incl", "delivered_qty", "invoiced_qty", "delivery_date", "remark",
    ], oi_rows))
    out.append(insert("biz_order_status_log", [
        "tenant_id", "order_id", "from_status", "to_status", "action", "reason",
        "operator_id", "operator_name", "create_time",
    ], log_rows))

    # 报价转订单回填
    out.append(
        "UPDATE biz_quote SET converted_order_id = "
        f"{order_id('DEMO-SO-0001')} "
        f"WHERE tenant_id = {TENANT} AND quote_no = 'DEMO-QT-0001';"
    )

    # ---------------- 发货单 ----------------
    dl_rows = []
    dli_rows = []
    for ob in orders_built:
        spec = ob["spec"]
        c = CUSTOMER[spec["customer"]]
        ct = c["contacts"][0]
        for dl in spec["deliveries"]:
            dl_rows.append([
                TENANT, dl["no"], order_id(spec["no"]), dl["date"], dl["logistics"], dl["tracking"],
                ct["name"], ct["phone"], c["address"], dl["status"], dl["sign_time"], dl["sign_by"],
                None, f"演示发货单（订单 {spec['no']}）", "0", OPERATOR, ts(dl["date"], "09:00"),
                OPERATOR, ts(dl["date"], "15:00"), 1,
            ])
            for line_no, qty in dl["items"]:
                ln = next(x for x in ob["lines"] if x["line_no"] == line_no)
                dli_rows.append([
                    TENANT, delivery_id(dl["no"]), order_item_id(spec["no"], line_no),
                    product_id(ln["product_code"]), D(qty), None,
                ])
    out.append(insert("biz_delivery", [
        "tenant_id", "delivery_no", "order_id", "delivery_date", "logistics_company", "tracking_no",
        "receiver_name", "receiver_phone", "receiver_addr", "status", "sign_time", "sign_by",
        "file_ids", "remark", "del_flag", "create_by", "create_time", "update_by", "update_time", "version",
    ], dl_rows))
    out.append(insert("biz_delivery_item", [
        "tenant_id", "delivery_id", "order_item_id", "product_id", "qty", "remark",
    ], dli_rows))

    # ---------------- 发票 ----------------
    inv_rows = []
    invi_rows = []
    for ob in orders_built:
        spec = ob["spec"]
        for inv in ob["invoice_built"]:
            ispec = inv["spec"]
            first_rate = ob["lines"][0]["tax_rate"]
            inv_rows.append([
                TENANT, ispec["code"], ispec["no"], ispec["inv_type"], customer_id(spec["customer"]),
                title_id(spec["customer"]), order_id(spec["no"]), None, inv["net"], first_rate,
                inv["tax"], inv["gross"], ispec["date"], ispec["status"], None, None,
                ispec["remark"], "0", OPERATOR, ts(ispec["date"], "10:00"), OPERATOR,
                ts(ispec["date"], "10:00"),
            ])
            for ln in ob["lines"]:
                invi_rows.append([
                    TENANT, invoice_id(ispec["no"]), order_item_id(spec["no"], ln["line_no"]),
                    ln["product"]["name"], ln["product"]["spec"], ln["product"]["unit"], ln["qty"],
                    ln["unit_price_excl"], ln["amount_excl"], ln["tax_rate"], ln["tax_amount"],
                ])
    out.append(insert("biz_invoice", [
        "tenant_id", "invoice_code", "invoice_no", "invoice_type", "customer_id", "title_id",
        "order_id", "apply_id", "amount", "tax_rate", "tax_amount", "total_amount", "invoice_date",
        "status", "red_for_id", "file_ids", "remark", "del_flag", "create_by", "create_time",
        "update_by", "update_time",
    ], inv_rows))
    out.append(insert("biz_invoice_item", [
        "tenant_id", "invoice_id", "order_item_id", "item_name", "spec", "unit", "qty", "price",
        "amount", "tax_rate", "tax_amount",
    ], invi_rows))

    # ---------------- 回款计划 ----------------
    plan_rows = []
    for ob in orders_built:
        spec = ob["spec"]
        for pl in ob["plans"]:
            ps = pl["ps"]
            plan_rows.append([
                TENANT, order_id(spec["no"]), ps["seq"], ps["name"], ps["ratio"], pl["amount"],
                ps["base_type"], ps["base_date"], ps["credit_days"], pl["plan_date"], pl["received"],
                "10", f"演示回款计划（订单 {spec['no']}）", OPERATOR, ts(spec["sign_date"], "09:40"),
                OPERATOR, ts(spec["sign_date"], "09:40"), 0,
            ])
    out.append(insert("biz_pay_plan", [
        "tenant_id", "order_id", "seq_no", "plan_name", "plan_ratio", "plan_amount", "base_type",
        "base_date", "credit_days", "plan_date", "received_amount", "status", "remark",
        "create_by", "create_time", "update_by", "update_time", "version",
    ], plan_rows))

    # ---------------- 收款单与核销 ----------------
    pay_rows = []
    alloc_rows = []
    for p in PAYMENTS:
        pay_rows.append([
            TENANT, p["no"], customer_id(p["customer"]), p["date"], p["amount"], "CNY", p["method"],
            "招商银行深圳科技园支行 7559****8888", p["bank_serial"], None, D("0"), p["allocated"],
            p["status"], None, p["remark"], "0", OPERATOR, ts(p["date"], "10:30"), OPERATOR,
            ts(p["date"], "10:30"), 0,
        ])
        for order_no, seq, amount in p["allocs"]:
            ob = ORDER_BY_NO[order_no]
            pl = next(x for x in ob["plans"] if x["ps"]["seq"] == seq)
            alloc_rows.append([
                TENANT, payment_id(p["no"]), order_id(order_no), plan_id(order_no, seq), amount,
                None, OPERATOR, ts(p["date"], "10:40"), f"核销 {order_no} 第 {seq} 期 {pl['ps']['name']}",
            ])
    out.append(insert("biz_payment", [
        "tenant_id", "payment_no", "customer_id", "payment_date", "amount", "currency", "method",
        "bank_account", "bank_serial", "draft_due_date", "discount_fee", "allocated_amount", "status",
        "file_ids", "remark", "del_flag", "create_by", "create_time", "update_by", "update_time", "version",
    ], pay_rows))
    out.append(insert("biz_payment_alloc", [
        "tenant_id", "payment_id", "order_id", "plan_id", "amount", "reversed_alloc_id",
        "create_by", "create_time", "remark",
    ], alloc_rows))

    # 回款计划状态按当前日期重算（与 payment_state 口径一致）
    out.append(f"""
UPDATE biz_pay_plan
SET status = CASE
        WHEN received_amount >= plan_amount THEN '30'
        WHEN base_date IS NOT NULL AND plan_date < CURRENT_DATE THEN '40'
        WHEN received_amount > 0 THEN '20'
        ELSE '10'
    END,
    update_time = CURRENT_TIMESTAMP
WHERE tenant_id = {TENANT}
  AND order_id IN (SELECT order_id FROM biz_order WHERE tenant_id = {TENANT} AND order_no LIKE 'DEMO-%');""".strip())

    # ---------------- 对账单 ----------------
    st_rows = []
    stl_rows = []
    # ST-0001：C002 第 -8 月（O14 发货 33900 / 回款 33900 / 期末 0）
    def add_statement(no, customer_code, start, end, basis, begin, delivery, invoice, payment, end_bal,
                      overdue, status, send_time, confirm_time, period_events, remark):
        st_rows.append([
            TENANT, no, customer_id(customer_code), start, end, basis, begin, delivery, invoice,
            payment, end_bal, overdue, status, send_time, confirm_time, None, remark, "0",
            OPERATOR, ts(end, "18:00"), OPERATOR, ts(end, "18:00"), 0,
        ])
        line_no = 1
        bal = begin
        stl_rows.append([
            TENANT, statement_id(no), line_no, start, "00", None, None, None, f"{start} 期初应收", begin, D("0"), begin,
        ])
        for ev in period_events:
            line_no += 1
            if ev["type"] == "10":
                bal += ev["amount"]
                debit, credit = ev["amount"], D("0")
            else:
                bal -= ev["amount"]
                debit, credit = D("0"), ev["amount"]
            stl_rows.append([
                TENANT, statement_id(no), line_no, ev["date"], ev["type"], ev["biz_id"], ev["biz_no"],
                ev.get("order_no"), ev["summary"], debit, credit, q2(bal),
            ])

    def order_ev_type(biz_id_expr, biz_no, order_no, summary):
        return dict(type="10", biz_id=biz_id_expr, biz_no=biz_no, order_no=order_no, summary=summary)

    # C002 period -8: delivery DL-0008 33900, payment PY-0011 33900
    add_statement(
        "DEMO-ST-0001", "DEMO-C002", mdate(-8, 1), month_end(-8), "01",
        D("0.00"), D("33900.00"), D("0.00"), D("33900.00"), D("0.00"), D("0.00"), "30",
        mts(-8, 28, "10:00"), mts(-8, 29, "09:30"),
        [
            dict(type="10", date=mdate(-8, 20), biz_id=delivery_id("DEMO-DL-0008"), biz_no="DEMO-DL-0008",
                 order_no="DEMO-SO-0014", summary="发货 DEMO-DL-0008", amount=D("33900.00")),
            dict(type="30", date=mdate(-8, 25), biz_id=payment_id("DEMO-PY-0011"), biz_no="DEMO-PY-0011",
                 order_no=None, summary="回款 DEMO-PY-0011", amount=D("33900.00")),
        ],
        "演示对账单：已完成订单全额回款",
    )
    # C002 period -3: delivery DL-0002 42326, payment PY-0004 30000 -> end 12326
    add_statement(
        "DEMO-ST-0002", "DEMO-C002", mdate(-3, 1), month_end(-3), "01",
        D("0.00"), D("42326.00"), D("0.00"), D("30000.00"), D("12326.00"), D("0.00"), "30",
        mts(-2, 2, "10:00"), mts(-2, 3, "09:30"),
        [
            dict(type="10", date=mdate(-3, 20), biz_id=delivery_id("DEMO-DL-0002"), biz_no="DEMO-DL-0002",
                 order_no="DEMO-SO-0002", summary="发货 DEMO-DL-0002", amount=D("42326.00")),
            dict(type="30", date=mdate(-3, 28), biz_id=payment_id("DEMO-PY-0004"), biz_no="DEMO-PY-0004",
                 order_no=None, summary="回款 DEMO-PY-0004", amount=D("30000.00")),
        ],
        "演示对账单：部分回款，期末应收 12326.00",
    )
    out.append(insert("biz_statement", [
        "tenant_id", "statement_no", "customer_id", "period_start", "period_end", "basis",
        "begin_receivable", "delivery_amount", "invoice_amount", "payment_amount", "end_receivable",
        "overdue_amount", "status", "send_time", "confirm_time", "file_ids", "remark", "del_flag",
        "create_by", "create_time", "update_by", "update_time", "version",
    ], st_rows))
    out.append(insert("biz_statement_line", [
        "tenant_id", "statement_id", "line_no", "line_date", "biz_type", "biz_id", "biz_no",
        "order_no", "summary", "debit_amount", "credit_amount", "balance",
    ], stl_rows))

    # ---------------- 期初应收 ----------------
    ar_file = "DEMO-期初应收-导入.xlsx"
    ar_rows = [
        [TENANT, ar_file, "3", 2, 2, D("28400.00"), "20", OPERATOR, mts(-2, 2, "10:00"), OPERATOR,
         mts(-2, 2, "11:00"), None, None, "演示数据：期初应收（可一键清理）", mts(-2, 2, "10:00")],
    ]
    out.append(insert("biz_ar_opening_batch", [
        "tenant_id", "file_name", "source", "total_rows", "success_rows", "total_amount", "status",
        "import_by", "import_time", "confirm_by", "confirm_time", "void_by", "void_time", "remark", "create_time",
    ], ar_rows))
    opening_rows = [
        [TENANT, customer_id("DEMO-C005"), "西部物流装备有限公司", "DEMO-AR-0001", None, mdate(-2, 1),
         mdate(-1, 1), "CNY", D("18600.00"), D("5000.00"), D("13600.00"), OWNER, DEPT, "3",
         opening_batch_id(ar_file), "1", "演示期初应收", "0", OPERATOR, mts(-2, 2, "10:05"), OPERATOR,
         mts(-2, 2, "10:05")],
        [TENANT, customer_id("DEMO-C006"), "中原水务科技有限公司", "DEMO-AR-0002", None, mdate(-4, 1),
         mdate(-3, 1), "CNY", D("9800.00"), D("0.00"), D("9800.00"), OWNER, DEPT, "3",
         opening_batch_id(ar_file), "1", "演示期初应收", "0", OPERATOR, mts(-2, 2, "10:05"), OPERATOR,
         mts(-2, 2, "10:05")],
    ]
    out.append(insert("biz_ar_opening", [
        "tenant_id", "customer_id", "customer_name", "order_no", "invoice_no", "opening_date",
        "due_date", "currency", "amount", "received_amount", "balance_amount", "owner_id", "dept_id",
        "source", "batch_id", "confirmed", "remark", "del_flag", "create_by", "create_time",
        "update_by", "update_time",
    ], opening_rows))

    # ---------------- 审批实例（QT-0004 待审批） ----------------
    inst_rows = [[
        TENANT, "quote", quote_id("DEMO-QT-0004"), "DEMO-QT-0004",
        sub(f"SELECT flow_id FROM sys_approval_flow WHERE tenant_id = {TENANT} AND biz_type = 'quote' AND flow_code = 'default'"),
        D("142985.00"), "10", OWNER, ts(d(-3), "10:30"), None, "金额超过 10 万，自动进入审批",
    ]]
    out.append(insert("sys_approval_instance", [
        "tenant_id", "biz_type", "biz_id", "biz_no", "flow_id", "amount", "status",
        "submit_by", "submit_time", "finish_time", "remark",
    ], inst_rows))
    task_rows = [[
        TENANT, approval_instance_id("DEMO-QT-0004"), 1, None, "orderly_boss", "10", None, None, None,
        ts(d(-3), "10:30"),
    ]]
    out.append(insert("sys_approval_task", [
        "tenant_id", "instance_id", "level_no", "approver_id", "approver_role", "status",
        "action_comment", "handle_by", "handle_time", "create_time",
    ], task_rows))

    # ---------------- 预警消息 ----------------
    alert_rows = [
        [TENANT, "10", "1", "plan", plan_id("DEMO-SO-0004", 1), "DEMO-SO-0004", d(0),
         "回款计划逾期提醒：发货款", "订单 DEMO-SO-0004 发货款计划回款日已过，尚有未收金额，请及时催收。",
         OWNER, "0", None, None, ts(d(0), "08:00")],
        [TENANT, "20", "2", "plan", plan_id("DEMO-SO-0012", 1), "DEMO-SO-0012", d(0),
         "逾期升级：尾款长期未回", "订单 DEMO-SO-0012 回款计划已逾期超过 90 天，建议升级催收并暂停新单。",
         OWNER, "0", None, None, ts(d(0), "08:05")],
        [TENANT, "30", "1", "order", order_id("DEMO-SO-0005"), "DEMO-SO-0005", d(0),
         "订单交期临近：DEMO-SO-0005", "订单 DEMO-SO-0005 距离约定交期不足 7 天，请尽快安排发货。",
         OWNER, "0", None, None, ts(d(0), "08:10")],
        [TENANT, "40", "1", "approval", approval_instance_id("DEMO-QT-0004"), "DEMO-QT-0004", d(0),
         "报价待审批：DEMO-QT-0004", "报价 DEMO-QT-0004 金额超过 10 万元审批阈值，请尽快处理。",
         OWNER, "0", None, None, ts(d(0), "08:15")],
        [TENANT, "50", "1", "customer", customer_id("DEMO-C001"), "DEMO-C001", d(0),
         "客户跟进提醒：华南智造科技有限公司", "计划回访客户，跟进年度框架协议下一批采购需求。",
         OWNER, "0", None, None, ts(d(0), "08:20")],
    ]
    out.append(insert("biz_alert", [
        "tenant_id", "alert_type", "alert_level", "biz_type", "biz_id", "biz_no", "alert_date",
        "title", "content", "receiver_id", "status", "read_time", "handle_time", "create_time",
    ], alert_rows))

    # ---------------- 产品成交价快照 ----------------
    out.append(insert("biz_product_price", [
        "tenant_id", "product_id", "customer_id", "source_type", "source_id", "price", "tax_rate",
        "qty", "price_date", "create_time",
    ], qp_rows + op_rows))

    return out


# ---------------------------------------------------------------------------
# 清理 SQL（seed 前置 + clear 独立脚本共用）
# ---------------------------------------------------------------------------
CLEAR_CORE = f"""
CREATE TEMP TABLE _demo_customers ON COMMIT DROP AS
SELECT customer_id FROM crm_customer WHERE tenant_id = {TENANT} AND customer_code LIKE 'DEMO-%';
CREATE TEMP TABLE _demo_products ON COMMIT DROP AS
SELECT product_id FROM biz_product WHERE tenant_id = {TENANT} AND product_code LIKE 'DEMO-%';
CREATE TEMP TABLE _demo_quotes ON COMMIT DROP AS
SELECT quote_id FROM biz_quote WHERE tenant_id = {TENANT}
  AND (quote_no LIKE 'DEMO-%' OR customer_id IN (SELECT customer_id FROM _demo_customers));
CREATE TEMP TABLE _demo_orders ON COMMIT DROP AS
SELECT order_id FROM biz_order WHERE tenant_id = {TENANT}
  AND (order_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers)
       OR quote_id IN (SELECT quote_id FROM _demo_quotes));
CREATE TEMP TABLE _demo_order_items ON COMMIT DROP AS
SELECT item_id FROM biz_order_item WHERE tenant_id = {TENANT}
  AND order_id IN (SELECT order_id FROM _demo_orders);
CREATE TEMP TABLE _demo_plans ON COMMIT DROP AS
SELECT plan_id FROM biz_pay_plan WHERE tenant_id = {TENANT}
  AND order_id IN (SELECT order_id FROM _demo_orders);
CREATE TEMP TABLE _demo_payments ON COMMIT DROP AS
SELECT payment_id FROM biz_payment WHERE tenant_id = {TENANT}
  AND (payment_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers)
       OR payment_id IN (
            SELECT payment_id FROM biz_payment_alloc WHERE tenant_id = {TENANT}
              AND (order_id IN (SELECT order_id FROM _demo_orders)
                   OR plan_id IN (SELECT plan_id FROM _demo_plans))));
CREATE TEMP TABLE _demo_deliveries ON COMMIT DROP AS
SELECT delivery_id FROM biz_delivery WHERE tenant_id = {TENANT}
  AND (delivery_no LIKE 'DEMO-%' OR order_id IN (SELECT order_id FROM _demo_orders));
CREATE TEMP TABLE _demo_applies ON COMMIT DROP AS
SELECT apply_id FROM biz_invoice_apply WHERE tenant_id = {TENANT}
  AND (apply_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers)
       OR order_id IN (SELECT order_id FROM _demo_orders));
CREATE TEMP TABLE _demo_invoices ON COMMIT DROP AS
SELECT invoice_id FROM biz_invoice WHERE tenant_id = {TENANT}
  AND (invoice_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers)
       OR order_id IN (SELECT order_id FROM _demo_orders)
       OR apply_id IN (SELECT apply_id FROM _demo_applies));
CREATE TEMP TABLE _demo_statements ON COMMIT DROP AS
SELECT statement_id FROM biz_statement WHERE tenant_id = {TENANT}
  AND (statement_no LIKE 'DEMO-%' OR customer_id IN (SELECT customer_id FROM _demo_customers));
CREATE TEMP TABLE _demo_ar_batches ON COMMIT DROP AS
SELECT batch_id FROM biz_ar_opening_batch WHERE tenant_id = {TENANT}
  AND (file_name LIKE 'DEMO-%' OR remark LIKE 'DEMO-%'
       OR batch_id IN (SELECT batch_id FROM biz_ar_opening WHERE tenant_id = {TENANT}
                         AND (order_no LIKE 'DEMO-%' OR customer_id IN (SELECT customer_id FROM _demo_customers))));
CREATE TEMP TABLE _demo_instances ON COMMIT DROP AS
SELECT instance_id FROM sys_approval_instance WHERE tenant_id = {TENANT}
  AND (biz_no LIKE 'DEMO-%'
       OR (biz_type = 'quote' AND biz_id IN (SELECT quote_id FROM _demo_quotes))
       OR (biz_type = 'order' AND biz_id IN (SELECT order_id FROM _demo_orders)));
CREATE TEMP TABLE _demo_alerts ON COMMIT DROP AS
SELECT alert_id FROM biz_alert WHERE tenant_id = {TENANT}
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
DELETE FROM biz_payment_alloc WHERE tenant_id = {TENANT}
  AND (payment_id IN (SELECT payment_id FROM _demo_payments)
       OR order_id IN (SELECT order_id FROM _demo_orders)
       OR plan_id IN (SELECT plan_id FROM _demo_plans));
DELETE FROM biz_payment WHERE payment_id IN (SELECT payment_id FROM _demo_payments);
DELETE FROM biz_ar_opening WHERE tenant_id = {TENANT}
  AND (batch_id IN (SELECT batch_id FROM _demo_ar_batches)
       OR order_no LIKE 'DEMO-%'
       OR customer_id IN (SELECT customer_id FROM _demo_customers));
DELETE FROM biz_ar_opening_batch WHERE batch_id IN (SELECT batch_id FROM _demo_ar_batches);
DELETE FROM biz_invoice_item WHERE invoice_id IN (SELECT invoice_id FROM _demo_invoices);
DELETE FROM biz_invoice WHERE invoice_id IN (SELECT invoice_id FROM _demo_invoices);
DELETE FROM biz_invoice_apply WHERE apply_id IN (SELECT apply_id FROM _demo_applies);
DELETE FROM biz_delivery_item WHERE tenant_id = {TENANT}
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
DELETE FROM biz_attachment WHERE tenant_id = {TENANT}
  AND ((biz_type = 'customer' AND biz_id IN (SELECT customer_id FROM _demo_customers))
       OR (biz_type = 'quote' AND biz_id IN (SELECT quote_id FROM _demo_quotes))
       OR (biz_type = 'order' AND biz_id IN (SELECT order_id FROM _demo_orders))
       OR (biz_type = 'delivery' AND biz_id IN (SELECT delivery_id FROM _demo_deliveries))
       OR (biz_type = 'invoice' AND biz_id IN (SELECT invoice_id FROM _demo_invoices))
       OR (biz_type = 'payment' AND biz_id IN (SELECT payment_id FROM _demo_payments))
       OR (biz_type = 'statement' AND biz_id IN (SELECT statement_id FROM _demo_statements)));
DELETE FROM biz_product_price WHERE tenant_id = {TENANT}
  AND (product_id IN (SELECT product_id FROM _demo_products)
       OR (source_type = '10' AND source_id IN (SELECT quote_id FROM _demo_quotes))
       OR (source_type = '20' AND source_id IN (SELECT order_id FROM _demo_orders)));
DELETE FROM crm_follow_up WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
DELETE FROM crm_contact WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
DELETE FROM crm_invoice_title WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
DELETE FROM crm_owner_change WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
DELETE FROM biz_product WHERE product_id IN (SELECT product_id FROM _demo_products);
DELETE FROM crm_customer WHERE customer_id IN (SELECT customer_id FROM _demo_customers);
""".strip()


def summary_sql() -> str:
    parts = [
        ("客户", "crm_customer", "customer_code LIKE 'DEMO-%'"),
        ("联系人", "crm_contact", "customer_id IN (SELECT customer_id FROM crm_customer WHERE customer_code LIKE 'DEMO-%')"),
        ("产品", "biz_product", "product_code LIKE 'DEMO-%'"),
        ("报价", "biz_quote", "quote_no LIKE 'DEMO-%'"),
        ("订单", "biz_order", "order_no LIKE 'DEMO-%'"),
        ("订单明细", "biz_order_item", "order_id IN (SELECT order_id FROM biz_order WHERE order_no LIKE 'DEMO-%')"),
        ("发货单", "biz_delivery", "delivery_no LIKE 'DEMO-%'"),
        ("发票", "biz_invoice", "invoice_no LIKE 'DEMO-%'"),
        ("收款单", "biz_payment", "payment_no LIKE 'DEMO-%'"),
        ("回款计划", "biz_pay_plan", "order_id IN (SELECT order_id FROM biz_order WHERE order_no LIKE 'DEMO-%')"),
        ("对账单", "biz_statement", "statement_no LIKE 'DEMO-%'"),
        ("期初应收", "biz_ar_opening", "order_no LIKE 'DEMO-%'"),
        ("预警消息", "biz_alert", "biz_no LIKE 'DEMO-%'"),
        ("审批实例", "sys_approval_instance", "biz_no LIKE 'DEMO-%'"),
    ]
    lines = []
    for label, table, cond in parts:
        lines.append(f"SELECT '{label}' AS 项目, count(*)::text AS 数量 FROM {table} WHERE tenant_id = {TENANT} AND {cond}")
    return "\nUNION ALL\n".join(lines) + ";"


def write(path: Path, text: str):
    path.write_text(text if text.endswith("\n") else text + "\n", encoding="utf-8", newline="\n")


def main():
    root = Path(__file__).resolve().parents[2]
    sql_dir = root / "scripts" / "sql"
    sql_dir.mkdir(parents=True, exist_ok=True)

    header = (
        "-- =============================================================================\n"
        "-- 订单管家（yunhan-orderly）演示数据\n"
        "-- 由 scripts/tools/gen_orderly_demo_sql.py 生成，请勿手工修改。\n"
        "-- 主数据统一带 DEMO- 前缀，不占用 biz_sequence；日期相对 CURRENT_DATE 生成。\n"
        "-- 仅支持 PostgreSQL（部署栈只使用 PostgreSQL 17）。\n"
        "-- =============================================================================\n"
    )

    body = "\n\n".join(build())

    seed_sql = (
        header
        + "-- 用途：写入演示数据（执行前先清除旧演示数据，可重复执行）\n"
        + "-- 用法：bash scripts/orderly-demo-data.sh seed（经 GitHub Actions「Orderly 演示数据」触发）\n\n"
        + "BEGIN;\n\n"
        + CLEAR_CORE
        + "\n\n"
        + body
        + "\n\n"
        + summary_sql()
        + "\n\nCOMMIT;\n"
    )
    clear_sql = (
        header
        + "-- 用途：一键清空全部演示数据（含挂在 DEMO- 客户/产品/单据下的业务记录）\n"
        + "-- 用法：bash scripts/orderly-demo-data.sh clear（经 GitHub Actions「Orderly 演示数据」触发）\n\n"
        + "BEGIN;\n\n"
        + CLEAR_CORE
        + "\n\n"
        + summary_sql()
        + "\n\nCOMMIT;\n"
    )
    status_sql = (
        header
        + "-- 用途：查看当前演示数据量\n\n"
        + summary_sql()
        + "\n\nSELECT status AS 订单状态, count(*) AS 数量\nFROM biz_order\nWHERE tenant_id = 1 AND order_no LIKE 'DEMO-%'\nGROUP BY status\nORDER BY status;\n"
    )
    write(sql_dir / "orderly-demo-seed.sql", seed_sql)
    write(sql_dir / "orderly-demo-clear.sql", clear_sql)
    write(sql_dir / "orderly-demo-status.sql", status_sql)
    print(f"generated: {sql_dir / 'orderly-demo-seed.sql'}")
    print(f"generated: {sql_dir / 'orderly-demo-clear.sql'}")
    print(f"generated: {sql_dir / 'orderly-demo-status.sql'}")


if __name__ == "__main__":
    main()
