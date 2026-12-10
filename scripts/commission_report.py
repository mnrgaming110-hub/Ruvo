"""RUVO Phase 1 Weekly 4% Commission Settlement Report (Read-Only).

Queries `food_orders`, `food_order_lines`, and `users` without modifying
any production data, calculates each rider/seller's delivered GMV and exact
platform fee (default 4%), flags suspicious high-cancellation rates, exports
an optional CSV, and prints ready-to-paste WhatsApp settlement statements.

Usage:
    # Against configured RUVO database (uses backend/.env or environment vars):
    python scripts/commission_report.py --days 7 --rate 0.04

    # With your Bank / LankaQR payment details included in WhatsApp invoices:
    python scripts/commission_report.py --days 7 --payment-info "Bank: Commercial Bank | Acc: 1234567890 | Name: Aslam"

    # Export CSV for your accounting records:
    python scripts/commission_report.py --days 7 --csv weekly_settlement.csv
"""

from __future__ import annotations

import argparse
import csv
import os
import sys
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path
from typing import Iterable

from sqlalchemy import create_engine, text


ROOT_DIR = Path(__file__).resolve().parent.parent
BACKEND_DIR = ROOT_DIR / "backend"


@dataclass(frozen=True)
class OrderRecord:
    order_id: int
    party_id: int
    party_name: str
    party_phone: str
    status: str
    gross_lkr: int


@dataclass(frozen=True)
class SettlementRow:
    party_id: int
    party_name: str
    party_phone: str
    delivered_orders: int
    cancelled_orders: int
    gross_sales_lkr: int
    commission_lkr: int
    cancel_rate_pct: float
    high_cancel_warning: bool


def calculate_commission_lkr(gross_lkr: int, rate: float) -> int:
    """Round platform commission to the nearest LKR rupee using standard half-up."""
    if gross_lkr <= 0 or rate <= 0:
        return 0
    raw = Decimal(str(gross_lkr)) * Decimal(str(rate))
    return int(raw.quantize(Decimal("1"), rounding=ROUND_HALF_UP))


def summarize_settlements(
    orders: Iterable[OrderRecord],
    *,
    rate: float = 0.04,
    cancel_warn_threshold: float = 0.15,
    min_orders_for_cancel_warn: int = 4,
) -> list[SettlementRow]:
    """Aggregate delivered GMV, 4% commission, and cancellation-rate warnings per rider/seller."""
    buckets: dict[int, dict[str, object]] = {}
    for rec in orders:
        entry = buckets.setdefault(
            rec.party_id,
            {
                "name": rec.party_name or f"Partner #{rec.party_id}",
                "phone": rec.party_phone or "",
                "delivered": 0,
                "cancelled": 0,
                "gross": 0,
            },
        )
        status = (rec.status or "").strip().lower()
        if status == "delivered":
            entry["delivered"] = int(entry["delivered"]) + 1
            entry["gross"] = int(entry["gross"]) + max(0, int(rec.gross_lkr))
        elif status == "cancelled":
            entry["cancelled"] = int(entry["cancelled"]) + 1

    rows: list[SettlementRow] = []
    for party_id, data in buckets.items():
        delivered = int(data["delivered"])
        cancelled = int(data["cancelled"])
        gross = int(data["gross"])
        total_closed = delivered + cancelled
        cancel_rate = (cancelled / total_closed) if total_closed > 0 else 0.0
        high_cancel = (
            total_closed >= min_orders_for_cancel_warn
            and cancel_rate > cancel_warn_threshold
        )
        commission = calculate_commission_lkr(gross, rate)
        rows.append(
            SettlementRow(
                party_id=party_id,
                party_name=str(data["name"]),
                party_phone=str(data["phone"]),
                delivered_orders=delivered,
                cancelled_orders=cancelled,
                gross_sales_lkr=gross,
                commission_lkr=commission,
                cancel_rate_pct=round(cancel_rate * 100.0, 1),
                high_cancel_warning=high_cancel,
            )
        )

    rows.sort(key=lambda r: (-r.commission_lkr, -r.gross_sales_lkr, r.party_name.lower()))
    return rows


def format_whatsapp_invoice(
    row: SettlementRow,
    *,
    period_label: str,
    rate: float,
    payment_info: str,
    due_label: str = "Tuesday 8:00 PM",
) -> str:
    pct = round(rate * 100, 2)
    pct_str = f"{pct:g}%"
    lines = [
        f"*RUVO Weekly Settlement ({period_label})*",
        f"Partner: {row.party_name}",
        f"Delivered Orders: {row.delivered_orders}",
        f"Total Delivered Sales: Rs. {row.gross_sales_lkr:,}",
        f"*RUVO Platform Fee ({pct_str}): Rs. {row.commission_lkr:,}*",
        "",
        f"Please settle before *{due_label}* and reply with the transfer slip:",
        payment_info,
        "Thank you for riding with RUVO!",
    ]
    return "\n".join(lines)


def _resolve_engine(database_url: str | None):
    if database_url:
        return create_engine(database_url, pool_pre_ping=True)
    if str(BACKEND_DIR) not in sys.path:
        sys.path.insert(0, str(BACKEND_DIR))
    from app.database import engine  # noqa: PLC0415

    return engine


def fetch_order_records(
    engine,
    *,
    since_utc: datetime,
    until_utc: datetime,
    group_by: str = "driver",
) -> list[OrderRecord]:
    """Read orders and line totals without modifying any rows.

    Soft-deleted history rows in `food_order_deletes` are intentionally ignored
    so deleting app history can never erase platform commission.
    """
    party_col = "COALESCE(o.driver_id, o.seller_id)" if group_by == "driver" else "o.seller_id"
    sql = text(
        f"""
        SELECT
            o.id AS order_id,
            {party_col} AS party_id,
            COALESCE(u.full_name, 'Unknown') AS party_name,
            COALESCE(u.phone, '') AS party_phone,
            o.status AS status,
            COALESCE(SUM(l.price * l.quantity), 0) AS gross_lkr
        FROM food_orders o
        LEFT JOIN food_order_lines l ON l.order_id = o.id
        LEFT JOIN users u ON u.id = {party_col}
        WHERE o.created_at >= :since_utc
          AND o.created_at < :until_utc
          AND {party_col} IS NOT NULL
        GROUP BY o.id, {party_col}, u.full_name, u.phone, o.status
        ORDER BY o.id ASC
        """
    )
    with engine.connect() as conn:
        result = conn.execute(sql, {"since_utc": since_utc, "until_utc": until_utc})
        return [
            OrderRecord(
                order_id=int(r.order_id),
                party_id=int(r.party_id),
                party_name=str(r.party_name),
                party_phone=str(r.party_phone),
                status=str(r.status),
                gross_lkr=int(r.gross_lkr or 0),
            )
            for r in result
        ]


def write_csv(path: Path, rows: list[SettlementRow], *, rate: float) -> None:
    with path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "party_id",
                "party_name",
                "party_phone",
                "delivered_orders",
                "cancelled_orders",
                "cancel_rate_pct",
                "gross_sales_lkr",
                f"commission_lkr_{round(rate * 100, 2):g}pct",
                "high_cancel_warning",
            ]
        )
        for row in rows:
            writer.writerow(
                [
                    row.party_id,
                    row.party_name,
                    row.party_phone,
                    row.delivered_orders,
                    row.cancelled_orders,
                    row.cancel_rate_pct,
                    row.gross_sales_lkr,
                    row.commission_lkr,
                    "YES" if row.high_cancel_warning else "NO",
                ]
            )


def main() -> int:
    parser = argparse.ArgumentParser(description="RUVO Weekly 4% Commission Settlement Report")
    parser.add_argument("--days", type=int, default=7, help="Lookback window in days (default: 7)")
    parser.add_argument("--rate", type=float, default=0.04, help="Commission rate as decimal (default: 0.04 = 4%%)")
    parser.add_argument("--group-by", choices=["driver", "seller"], default="driver", help="Bill by driver or seller")
    parser.add_argument("--database-url", default=os.getenv("RUVO_REPORT_DATABASE_URL"), help="Optional SQLAlchemy DB URL")
    parser.add_argument("--csv", dest="csv_path", default="", help="Optional CSV output path")
    parser.add_argument(
        "--payment-info",
        default="Bank Transfer / LankaQR / FriMi: <Add Your Account Details>",
        help="Payment instructions included in WhatsApp statements",
    )
    args = parser.parse_args()

    until_utc = datetime.now(timezone.utc)
    since_utc = until_utc - timedelta(days=max(1, args.days))
    period_label = f"{since_utc.strftime('%b %d')} - {until_utc.strftime('%b %d, %Y')}"

    engine = _resolve_engine(args.database_url)
    records = fetch_order_records(engine, since_utc=since_utc, until_utc=until_utc, group_by=args.group_by)
    rows = summarize_settlements(records, rate=args.rate)

    print(f"\n=== RUVO COMMISSION REPORT ({period_label}) | Rate: {args.rate * 100:g}% ===")
    if not rows:
        print("No delivered or cancelled orders found in this period.")
        return 0

    total_delivered = sum(r.delivered_orders for r in rows)
    total_gross = sum(r.gross_sales_lkr for r in rows)
    total_fee = sum(r.commission_lkr for r in rows)

    print(f"{'Partner':<22} {'Phone':<14} {'Deliv':>5} {'Canc':>5} {'Sales (Rs.)':>12} {'Fee (Rs.)':>10}  Notes")
    print("-" * 82)
    for row in rows:
        note = f"WARN: {row.cancel_rate_pct}% cancel rate" if row.high_cancel_warning else "OK"
        print(
            f"{row.party_name[:22]:<22} {row.party_phone[:14]:<14} "
            f"{row.delivered_orders:>5} {row.cancelled_orders:>5} "
            f"{row.gross_sales_lkr:>12,} {row.commission_lkr:>10,}  {note}"
        )
    print("-" * 82)
    print(f"{'TOTAL':<37} {total_delivered:>5} {'':>5} {total_gross:>12,} {total_fee:>10,}")

    if args.csv_path:
        out = Path(args.csv_path)
        write_csv(out, rows, rate=args.rate)
        print(f"\nCSV exported to: {out.resolve()}")

    print("\n=== READY-TO-SEND WHATSAPP INVOICES ===")
    for row in rows:
        if row.commission_lkr <= 0:
            continue
        print(f"\n--- Send to {row.party_name} ({row.party_phone}) ---")
        print(
            format_whatsapp_invoice(
                row,
                period_label=period_label,
                rate=args.rate,
                payment_info=args.payment_info,
            )
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
