import sys
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

from sqlalchemy import create_engine, text

ROOT_DIR = Path(__file__).resolve().parents[2]
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from scripts.commission_report import (  # noqa: E402
    OrderRecord,
    calculate_commission_lkr,
    fetch_order_records,
    format_whatsapp_invoice,
    summarize_settlements,
)


class CommissionReportTests(unittest.TestCase):
    def test_4_percent_rounding_and_zero_guards(self) -> None:
        self.assertEqual(calculate_commission_lkr(1000, 0.04), 40)
        self.assertEqual(calculate_commission_lkr(730, 0.04), 29)   # 29.2 -> 29
        self.assertEqual(calculate_commission_lkr(740, 0.04), 30)   # 29.6 -> 30
        self.assertEqual(calculate_commission_lkr(0, 0.04), 0)
        self.assertEqual(calculate_commission_lkr(-500, 0.04), 0)

    def test_excludes_cancelled_from_fee_and_flags_high_cancel_rate(self) -> None:
        records = [
            OrderRecord(1, 10, "Husny", "0771234567", "delivered", 1000),
            OrderRecord(2, 10, "Husny", "0771234567", "delivered", 1500),
            OrderRecord(3, 10, "Husny", "0771234567", "pending", 900),
            # Suspicious rider: 2 delivered, 2 cancelled (50% cancel rate)
            OrderRecord(4, 20, "Kamal", "0779999999", "delivered", 1000),
            OrderRecord(5, 20, "Kamal", "0779999999", "delivered", 1000),
            OrderRecord(6, 20, "Kamal", "0779999999", "cancelled", 1000),
            OrderRecord(7, 20, "Kamal", "0779999999", "cancelled", 1000),
        ]
        rows = summarize_settlements(records, rate=0.04)
        by_id = {r.party_id: r for r in rows}

        self.assertEqual(by_id[10].delivered_orders, 2)
        self.assertEqual(by_id[10].gross_sales_lkr, 2500)
        self.assertEqual(by_id[10].commission_lkr, 100)
        self.assertFalse(by_id[10].high_cancel_warning)

        self.assertEqual(by_id[20].delivered_orders, 2)
        self.assertEqual(by_id[20].cancelled_orders, 2)
        self.assertEqual(by_id[20].gross_sales_lkr, 2000)
        self.assertEqual(by_id[20].commission_lkr, 80)
        self.assertTrue(by_id[20].high_cancel_warning)

        invoice = format_whatsapp_invoice(
            by_id[10],
            period_label="Dec 01 - Dec 07, 2026",
            rate=0.04,
            payment_info="Bank: HNB | Acc: 000111222",
        )
        self.assertIn("Rs. 100", invoice)
        self.assertIn("4%", invoice)
        self.assertIn("Bank: HNB", invoice)

    def test_fetch_order_records_counts_delivered_orders_from_sql(self) -> None:
        engine = create_engine("sqlite:///:memory:")
        now = datetime.now(timezone.utc)
        with engine.begin() as conn:
            conn.execute(text("CREATE TABLE users (id INTEGER PRIMARY KEY, full_name TEXT, phone TEXT)"))
            conn.execute(
                text(
                    "CREATE TABLE food_orders ("
                    "id INTEGER PRIMARY KEY, seller_id INTEGER, driver_id INTEGER, "
                    "status TEXT, created_at TIMESTAMP)"
                )
            )
            conn.execute(
                text(
                    "CREATE TABLE food_order_lines ("
                    "id INTEGER PRIMARY KEY, order_id INTEGER, price INTEGER, quantity INTEGER)"
                )
            )
            conn.execute(text("INSERT INTO users VALUES (1, 'Husny', '0771112222')"))
            conn.execute(
                text("INSERT INTO food_orders VALUES (101, 1, 1, 'delivered', :ts)"),
                {"ts": now - timedelta(days=1)},
            )
            conn.execute(
                text("INSERT INTO food_order_lines VALUES (1, 101, 700, 2), (2, 101, 100, 1)")
            )

        recs = fetch_order_records(
            engine,
            since_utc=now - timedelta(days=7),
            until_utc=now + timedelta(minutes=1),
        )
        self.assertEqual(len(recs), 1)
        self.assertEqual(recs[0].gross_lkr, 1500)
        rows = summarize_settlements(recs, rate=0.04)
        self.assertEqual(rows[0].commission_lkr, 60)


if __name__ == "__main__":
    unittest.main()
