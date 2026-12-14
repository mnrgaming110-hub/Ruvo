from collections import defaultdict
from datetime import datetime, timedelta, timezone
import hmac
from typing import Literal

from fastapi import APIRouter, Depends, Header, HTTPException
from fastapi.responses import HTMLResponse, JSONResponse
from pydantic import BaseModel, Field
from sqlalchemy import func, select
from sqlalchemy.orm import Session, selectinload

from app.api.delivery import get_db
from app.api.food import invalidate_menu_cache
from app.config import settings
from app.models.analytics import AnalyticsEvent, ServerErrorEvent
from app.models.driver_availability import DriverAvailability
from app.models.email_auth import UserEmail
from app.models.food import FoodOrder, FoodOrderLine
from app.models.user import User

router = APIRouter(tags=["Admin"])

_NO_INDEX_HEADERS = {
    "Cache-Control": "no-store, no-cache, must-revalidate, max-age=0",
    "Pragma": "no-cache",
    "X-Robots-Tag": "noindex, nofollow, noarchive",
}


class AdminUserActiveInput(BaseModel):
    is_active: bool


class AdminOrderActionInput(BaseModel):
    action: Literal["cancel", "reassign"]
    driver_id: int | None = Field(default=None, gt=0)


def _require_admin_key(x_admin_key: str | None = Header(default=None, alias="X-Admin-Key")) -> None:
    expected = settings.admin_dashboard_key.get_secret_value().strip()
    if not expected:
        raise HTTPException(
            status_code=503,
            detail="Owner dashboard is locked. Set ADMIN_DASHBOARD_KEY in environment variables.",
        )
    provided = (x_admin_key or "").strip()
    if not provided or not hmac.compare_digest(provided, expected):
        raise HTTPException(status_code=401, detail="Invalid admin key.")


@router.post("/api/admin/users/{user_id}/active", include_in_schema=False)
def admin_toggle_user_active(
    user_id: int,
    payload: AdminUserActiveInput,
    _: None = Depends(_require_admin_key),
    db: Session = Depends(get_db),
):
    user = db.get(User, user_id)
    if user is None:
        raise HTTPException(status_code=404, detail="User not found.")
    user.is_active = bool(payload.is_active)
    db.commit()
    invalidate_menu_cache()
    return JSONResponse(
        {"success": True, "user_id": int(user.id), "is_active": bool(user.is_active)},
        headers=_NO_INDEX_HEADERS,
    )


@router.post("/api/admin/orders/{order_id}/action", include_in_schema=False)
def admin_order_action(
    order_id: int,
    payload: AdminOrderActionInput,
    _: None = Depends(_require_admin_key),
    db: Session = Depends(get_db),
):
    order = db.get(FoodOrder, order_id)
    if order is None:
        raise HTTPException(status_code=404, detail="Order not found.")
    if payload.action == "cancel":
        order.status = "cancelled"
    elif payload.action == "reassign":
        if payload.driver_id is None:
            raise HTTPException(status_code=400, detail="driver_id is required to reassign.")
        driver = db.scalar(
            select(User).where(
                User.id == payload.driver_id,
                User.role == "driver",
                User.is_active.is_(True),
            )
        )
        if driver is None:
            raise HTTPException(status_code=404, detail="Active rider not found.")
        order.driver_id = int(driver.id)
        if order.status == "cancelled":
            order.status = "pending"
    db.commit()
    return JSONResponse(
        {
            "success": True,
            "order_id": int(order.id),
            "status": order.status,
            "driver_id": order.driver_id,
        },
        headers=_NO_INDEX_HEADERS,
    )


@router.get("/api/admin/overview", include_in_schema=False)
def admin_overview(
    _: None = Depends(_require_admin_key),
    db: Session = Depends(get_db),
):
    now = datetime.now(timezone.utc)
    cutoff_24h = now - timedelta(hours=24)
    cutoff_7d = now - timedelta(days=7)

    # 1. Users + Emails + Order counts
    users_rows = db.execute(
        select(User, UserEmail.email)
        .outerjoin(UserEmail, UserEmail.user_id == User.id)
        .order_by(User.id.desc())
        .limit(200)
    ).all()

    customer_order_counts = {
        int(uid): int(cnt)
        for uid, cnt in db.execute(
            select(FoodOrder.customer_id, func.count(FoodOrder.id)).group_by(FoodOrder.customer_id)
        ).all()
        if uid is not None
    }
    driver_order_counts = {
        int(uid): int(cnt)
        for uid, cnt in db.execute(
            select(FoodOrder.driver_id, func.count(FoodOrder.id))
            .where(FoodOrder.driver_id.is_not(None))
            .group_by(FoodOrder.driver_id)
        ).all()
        if uid is not None
    }
    driver_statuses = {
        int(did): status
        for did, status in db.execute(
            select(DriverAvailability.driver_id, DriverAvailability.status)
        ).all()
    }

    total_customers = int(
        db.scalar(select(func.count(User.id)).where(User.role == "customer")) or 0
    )
    total_riders = int(
        db.scalar(select(func.count(User.id)).where(User.role == "driver")) or 0
    )
    active_riders = int(
        db.scalar(
            select(func.count(User.id)).where(User.role == "driver", User.is_active.is_(True))
        )
        or 0
    )

    users_list = []
    user_lookup: dict[int, tuple[str, str]] = {}
    for u, email in users_rows:
        user_lookup[int(u.id)] = (u.full_name or "", u.phone or "")
        orders_cnt = (
            driver_order_counts.get(int(u.id), 0)
            if u.role == "driver"
            else customer_order_counts.get(int(u.id), 0)
        )
        users_list.append(
            {
                "id": int(u.id),
                "role": u.role,
                "full_name": u.full_name,
                "phone": u.phone,
                "email": email or "",
                "is_active": bool(u.is_active),
                "availability": driver_statuses.get(int(u.id), "") if u.role == "driver" else "",
                "orders_count": orders_cnt,
                "created_at": u.created_at.isoformat() if getattr(u, "created_at", None) else None,
            }
        )

    # 2. Orders, 14-day Trend, & Per-Rider 4% COD Settlements
    all_orders = db.scalars(
        select(FoodOrder)
        .options(selectinload(FoodOrder.lines))
        .order_by(FoodOrder.id.desc())
        .limit(500)
    ).all()

    orders_today = 0
    orders_7d = 0
    delivered_total = 0
    gmv_7d = 0
    gmv_total = 0
    delivered_gmv_7d = 0
    delivered_gmv_total = 0
    recent_orders = []

    day_buckets: dict[str, dict[str, int]] = {}
    for offset in range(13, -1, -1):
        day_str = (now - timedelta(days=offset)).date().isoformat()
        day_buckets[day_str] = {"orders": 0, "gmv_rs": 0}

    rider_stats: dict[int, dict[str, int]] = defaultdict(
        lambda: {
            "delivered_24h": 0,
            "gmv_24h": 0,
            "delivered_7d": 0,
            "cancelled_7d": 0,
            "gmv_7d": 0,
            "delivered_total": 0,
            "gmv_total": 0,
        }
    )

    for o in all_orders:
        order_total = sum(int(l.price) * int(l.quantity) for l in o.lines)
        created = o.created_at
        if created is not None and created.tzinfo is None:
            created = created.replace(tzinfo=timezone.utc)
        is_24h = created is not None and created >= cutoff_24h
        is_7d = created is not None and created >= cutoff_7d
        is_delivered = o.status == "delivered"
        is_cancelled = o.status == "cancelled"

        if created is not None:
            day_key = created.date().isoformat()
            if day_key in day_buckets:
                day_buckets[day_key]["orders"] += 1
                day_buckets[day_key]["gmv_rs"] += order_total

        if is_24h:
            orders_today += 1
        if is_7d:
            orders_7d += 1
            gmv_7d += order_total
            if is_delivered:
                delivered_gmv_7d += order_total
        gmv_total += order_total
        if is_delivered:
            delivered_total += 1
            delivered_gmv_total += order_total

        if o.driver_id is not None:
            st = rider_stats[int(o.driver_id)]
            if is_delivered:
                st["delivered_total"] += 1
                st["gmv_total"] += order_total
                if is_24h:
                    st["delivered_24h"] += 1
                    st["gmv_24h"] += order_total
                if is_7d:
                    st["delivered_7d"] += 1
                    st["gmv_7d"] += order_total
            elif is_cancelled and is_7d:
                st["cancelled_7d"] += 1

        if len(recent_orders) < 60:
            c_name, c_phone = user_lookup.get(int(o.customer_id), ("Customer", ""))
            d_name = user_lookup.get(int(o.driver_id), ("Unassigned", ""))[0] if o.driver_id else "Unassigned"
            summary = ", ".join(f"{l.quantity}x {l.name}" for l in o.lines)
            recent_orders.append(
                {
                    "id": int(o.id),
                    "status": o.status,
                    "created_at": created.isoformat() if created else None,
                    "customer_name": c_name,
                    "customer_phone": c_phone,
                    "driver_id": int(o.driver_id) if o.driver_id is not None else None,
                    "rider_name": d_name,
                    "address": o.address,
                    "total_rs": order_total,
                    "items_summary": summary,
                }
            )

    rider_settlements = []
    for u in users_list:
        if u["role"] != "driver":
            continue
        did = u["id"]
        st = rider_stats.get(did)
        d24 = st["delivered_24h"] if st else 0
        g24 = st["gmv_24h"] if st else 0
        d7 = st["delivered_7d"] if st else 0
        c7 = st["cancelled_7d"] if st else 0
        g7 = st["gmv_7d"] if st else 0
        gt = st["gmv_total"] if st else 0
        dt = st["delivered_total"] if st else 0
        denom = d7 + c7
        cancel_rate = round((c7 / denom) * 100, 1) if denom > 0 else 0.0
        rider_settlements.append(
            {
                "driver_id": did,
                "name": u["full_name"],
                "phone": u["phone"],
                "is_active": u["is_active"],
                "delivered_24h": d24,
                "delivered_gmv_24h_rs": g24,
                "commission_4pct_24h_rs": round(g24 * 0.04),
                "delivered_7d": d7,
                "cancelled_7d": c7,
                "cancel_rate_7d_pct": cancel_rate,
                "suspicious_cancel": c7 >= 3 and cancel_rate >= 25.0,
                "delivered_gmv_7d_rs": g7,
                "commission_4pct_7d_rs": round(g7 * 0.04),
                "delivered_total": dt,
                "delivered_gmv_total_rs": gt,
                "commission_4pct_total_rs": round(gt * 0.04),
            }
        )
    rider_settlements.sort(key=lambda r: (r["commission_4pct_7d_rs"], r["delivered_gmv_total_rs"]), reverse=True)

    daily_trend_14d = [
        {"date": k, "orders": v["orders"], "gmv_rs": v["gmv_rs"]}
        for k, v in day_buckets.items()
    ]

    # 3. Top dishes sold
    top_dishes_rows = db.execute(
        select(
            FoodOrderLine.name,
            func.sum(FoodOrderLine.quantity).label("units"),
            func.sum(FoodOrderLine.price * FoodOrderLine.quantity).label("rev"),
        )
        .group_by(FoodOrderLine.name)
        .order_by(func.sum(FoodOrderLine.quantity).desc())
        .limit(15)
    ).all()
    top_dishes = [
        {"name": name, "units_sold": int(units or 0), "revenue_rs": int(rev or 0)}
        for name, units, rev in top_dishes_rows
    ]

    # 4. Product Analytics Funnel & Top Searches (7d)
    funnel_rows = db.execute(
        select(AnalyticsEvent.event_name, func.count(AnalyticsEvent.id))
        .where(AnalyticsEvent.created_at >= cutoff_7d)
        .group_by(AnalyticsEvent.event_name)
    ).all()
    funnel_7d = {name: int(cnt) for name, cnt in funnel_rows}

    search_rows = db.execute(
        select(AnalyticsEvent.meta, func.count(AnalyticsEvent.id))
        .where(
            AnalyticsEvent.event_name == "menu_search",
            AnalyticsEvent.created_at >= cutoff_7d,
            AnalyticsEvent.meta != "",
        )
        .group_by(AnalyticsEvent.meta)
        .order_by(func.count(AnalyticsEvent.id).desc())
        .limit(15)
    ).all()
    top_searches_7d = [{"query": q, "count": int(cnt)} for q, cnt in search_rows]

    # 5. Server 500 errors (24h)
    errors_24h = db.scalars(
        select(ServerErrorEvent)
        .where(ServerErrorEvent.created_at >= cutoff_24h)
        .order_by(ServerErrorEvent.created_at.desc())
        .limit(15)
    ).all()

    return JSONResponse(
        {
            "success": True,
            "generated_at": now.isoformat(),
            "kpis": {
                "total_customers": total_customers,
                "total_riders": total_riders,
                "active_riders": active_riders,
                "orders_today": orders_today,
                "orders_7d": orders_7d,
                "orders_total": len(all_orders),
                "delivered_total": delivered_total,
                "gmv_7d_rs": gmv_7d,
                "gmv_total_rs": gmv_total,
                "commission_4pct_7d_rs": round(delivered_gmv_7d * 0.04),
                "commission_4pct_total_rs": round(delivered_gmv_total * 0.04),
            },
            "daily_trend_14d": daily_trend_14d,
            "rider_settlements": rider_settlements,
            "funnel_7d": funnel_7d,
            "top_searches_7d": top_searches_7d,
            "top_dishes": top_dishes,
            "recent_orders": recent_orders,
            "users": users_list,
            "server_errors_24h": [
                {
                    "method": e.method,
                    "path": e.path,
                    "error_type": e.error_type,
                    "status_code": e.status_code,
                    "created_at": e.created_at.isoformat() if e.created_at else None,
                }
                for e in errors_24h
            ],
        },
        headers=_NO_INDEX_HEADERS,
    )


@router.get("/admin", include_in_schema=False)
def admin_dashboard_page():
    html = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <meta name="robots" content="noindex,nofollow,noarchive">
  <title>RUVO Owner Ops Console</title>
  <style>
    :root{--orange:#ff6900;--bg:#0f1115;--card:#171a21;--border:#262b36;--ink:#f4f6fa;--muted:#9aa3b2;--green:#159b60;--red:#e5484d}
    *{box-sizing:border-box}
    body{margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;background:var(--bg);color:var(--ink);line-height:1.45}
    .wrap{max-width:1200px;margin:0 auto;padding:18px 16px 64px}
    header{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:10px;margin-bottom:16px}
    .brand{display:flex;align-items:center;gap:10px;font-weight:800;font-size:20px}
    .badge{width:34px;height:34px;border-radius:10px;background:var(--orange);display:grid;place-items:center;color:#fff}
    .btn{background:var(--orange);color:#fff;border:0;padding:8px 13px;border-radius:10px;font-weight:700;cursor:pointer;font-size:12px}
    .btn-ghost{background:var(--card);color:var(--ink);border:1px solid var(--border)}
    .btn-sm{padding:5px 9px;font-size:11px;border-radius:8px}
    .btn-green{background:#159b60;color:#fff}
    .btn-red{background:#3b181b;color:#ff8a8f;border:1px solid #5c2227}
    .lock{max-width:400px;margin:64px auto;background:var(--card);border:1px solid var(--border);border-radius:18px;padding:24px}
    .lock h2{margin:0 0 8px}
    .lock p{margin:0 0 16px;color:var(--muted);font-size:13px}
    .lock input,.search-box,select{padding:9px 12px;border-radius:10px;border:1px solid var(--border);background:var(--bg);color:var(--ink);font-size:13px}
    .lock input{width:100%;margin-bottom:12px}
    .err{color:var(--red);font-size:13px;margin-top:8px}
    .kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:10px;margin-bottom:14px}
    .kpi{background:var(--card);border:1px solid var(--border);border-radius:14px;padding:13px}
    .kpi .lbl{font-size:12px;color:var(--muted)}
    .kpi .val{font-size:23px;font-weight:800;margin-top:4px}
    .kpi .sub{font-size:11px;color:var(--muted);margin-top:2px}
    .chart-card{background:var(--card);border:1px solid var(--border);border-radius:16px;padding:14px;margin-bottom:14px}
    .bars{display:grid;grid-template-columns:repeat(14,1fr);gap:6px;align-items:end;height:92px;margin-top:10px}
    .bar-col{display:flex;flex-direction:column;align-items:center;gap:4px;height:100%;justify-content:flex-end}
    .bar{width:100%;background:linear-gradient(180deg,#ff8533,#ff6900);border-radius:6px 6px 2px 2px;min-height:3px}
    .bar-lbl{font-size:10px;color:var(--muted)}
    .toolbar{display:flex;flex-wrap:wrap;gap:8px;align-items:center;justify-content:space-between;margin-bottom:12px}
    .tabs{display:flex;flex-wrap:wrap;gap:7px}
    .tab{padding:7px 13px;border-radius:999px;background:var(--card);border:1px solid var(--border);color:var(--muted);cursor:pointer;font-weight:700;font-size:12px}
    .tab.active{background:var(--orange);border-color:var(--orange);color:#fff}
    .panel{background:var(--card);border:1px solid var(--border);border-radius:16px;padding:14px;overflow-x:auto}
    table{width:100%;border-collapse:collapse;font-size:13px}
    th,td{text-align:left;padding:9px 8px;border-bottom:1px solid var(--border);vertical-align:top}
    th{color:var(--muted);font-size:11px;text-transform:uppercase;letter-spacing:.04em}
    .pill{display:inline-block;padding:2px 8px;border-radius:999px;font-size:11px;font-weight:700;background:#232836}
    .pill.green{background:#123524;color:#4ce09b}
    .pill.orange{background:#3a2110;color:#ff944d}
    .pill.red{background:#3b181b;color:#ff7a80}
    a.link{color:#ff944d;text-decoration:none;font-weight:600}
    .grid2{display:grid;grid-template-columns:1fr 1fr;gap:14px}
    @media(max-width:760px){.grid2{grid-template-columns:1fr}.bar-lbl{font-size:8px}}
    .hidden{display:none}
  </style>
</head>
<body>
  <div class="wrap">
    <div id="lockScreen" class="lock">
      <div class="brand" style="margin-bottom:14px"><span class="badge">&#9889;</span>RUVO Owner</div>
      <h2>Private Ops Console</h2>
      <p>Enter your <code>ADMIN_DASHBOARD_KEY</code> to manage live orders, riders, customers, 4% COD settlements, and analytics.</p>
      <form id="loginForm">
        <input id="keyInput" type="password" placeholder="Admin key" autocomplete="current-password" required>
        <button class="btn" type="submit" style="width:100%">Unlock Console</button>
      </form>
      <div id="lockErr" class="err"></div>
    </div>

    <div id="dash" class="hidden">
      <header>
        <div class="brand"><span class="badge">&#9889;</span>RUVO Owner Ops Console</div>
        <div style="display:flex;flex-wrap:wrap;gap:8px;align-items:center">
          <span id="updatedAt" style="font-size:12px;color:var(--muted)"></span>
          <button class="btn btn-ghost" id="autoBtn">Auto 30s: ON</button>
          <button class="btn btn-ghost" id="csvBtn">Export CSV</button>
          <button class="btn" id="refreshBtn">Refresh</button>
          <button class="btn btn-ghost" id="lockBtn">Lock</button>
        </div>
      </header>

      <div class="kpis" id="kpiGrid"></div>
      <div class="chart-card" id="trendCard"></div>

      <div class="toolbar">
        <div class="tabs">
          <button class="tab active" data-tab="orders">Live Orders</button>
          <button class="tab" data-tab="settlements">4% Settlements</button>
          <button class="tab" data-tab="riders">Riders</button>
          <button class="tab" data-tab="customers">Customers</button>
          <button class="tab" data-tab="analytics">What Customers Want</button>
          <button class="tab" data-tab="errors">Errors (24h)</button>
        </div>
        <input id="searchBox" class="search-box" type="search" placeholder="Search name, phone, order, dish...">
      </div>

      <div id="tab-orders" class="panel"></div>
      <div id="tab-settlements" class="panel hidden"></div>
      <div id="tab-riders" class="panel hidden"></div>
      <div id="tab-customers" class="panel hidden"></div>
      <div id="tab-analytics" class="panel hidden"></div>
      <div id="tab-errors" class="panel hidden"></div>
    </div>
  </div>
<script>
const KEY_STORAGE = 'ruvo_admin_key_v1';
let currentData = null;
let autoRefresh = true;
let autoTimer = null;

function esc(s){return String(s==null?'':s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
function digits(p){return String(p||'').replace(/\\D/g,'');}
function waLink(phone){
  const d = digits(phone);
  if(!d) return '';
  return `<a class="link" href="https://wa.me/${d}" target="_blank" rel="noopener">WhatsApp</a> &middot; <a class="link" href="tel:+${d}">Call</a>`;
}
function fmtDate(iso){if(!iso)return '-';try{return new Date(iso).toLocaleString();}catch(_){return iso;}}
function getKey(){return sessionStorage.getItem(KEY_STORAGE)||'';}

async function toggleUserActive(userId, nextActive){
  if(!confirm((nextActive?'Activate':'Deactivate/Hide')+' user #'+userId+'?')) return;
  const r = await fetch('/api/admin/users/'+userId+'/active', {
    method:'POST',
    headers:{'Content-Type':'application/json','X-Admin-Key':getKey()},
    body: JSON.stringify({is_active: nextActive})
  });
  if(r.ok) loadOverview(getKey());
  else alert('Failed ('+r.status+')');
}

async function orderAction(orderId, action, driverId){
  const label = action==='cancel' ? ('Cancel order #'+orderId+'?') : ('Assign order #'+orderId+' to rider #'+driverId+'?');
  if(!confirm(label)) return;
  const r = await fetch('/api/admin/orders/'+orderId+'/action', {
    method:'POST',
    headers:{'Content-Type':'application/json','X-Admin-Key':getKey()},
    body: JSON.stringify(driverId ? {action, driver_id: Number(driverId)} : {action})
  });
  if(r.ok) loadOverview(getKey());
  else alert('Failed ('+r.status+')');
}

function exportOrdersCsv(){
  if(!currentData) return;
  const rows = [['OrderID','Status','Customer','Phone','Rider','TotalRs','Address','Dishes','CreatedAt']];
  for(const o of currentData.recent_orders){
    rows.push([o.id,o.status,o.customer_name,o.customer_phone,o.rider_name,o.total_rs,o.address,o.items_summary,o.created_at||'']);
  }
  const csv = rows.map(r=>r.map(v=>'"'+String(v==null?'':v).replace(/"/g,'""')+'"').join(',')).join('\\n');
  const blob = new Blob([csv], {type:'text/csv;charset=utf-8'});
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = 'ruvo-orders-'+new Date().toISOString().slice(0,10)+'.csv';
  a.click();
}

function renderAll(d){
  currentData = d;
  const q = (document.getElementById('searchBox').value||'').trim().toLowerCase();
  const match = (...vals) => !q || vals.some(v=>String(v||'').toLowerCase().includes(q));
  document.getElementById('updatedAt').textContent = 'Updated ' + new Date(d.generated_at).toLocaleTimeString();

  const k = d.kpis;
  document.getElementById('kpiGrid').innerHTML = [
    ['Customers', k.total_customers, 'Registered buyers'],
    ['Riders', `${k.active_riders} / ${k.total_riders}`, 'Active / Total'],
    ['Orders (24h / 7d)', `${k.orders_today} / ${k.orders_7d}`, `Delivered total: ${k.delivered_total}`],
    ['Sales 7d (GMV)', `Rs. ${k.gmv_7d_rs.toLocaleString()}`, `Total: Rs. ${k.gmv_total_rs.toLocaleString()}`],
    ['4% COD Comm (7d)', `Rs. ${k.commission_4pct_7d_rs.toLocaleString()}`, `Total: Rs. ${k.commission_4pct_total_rs.toLocaleString()}`],
  ].map(([l,v,s])=>`<div class="kpi"><div class="lbl">${l}</div><div class="val">${v}</div><div class="sub">${s}</div></div>`).join('');

  // 14-Day Trend Bar Chart
  const trend = d.daily_trend_14d || [];
  const maxGmv = Math.max(1, ...trend.map(x=>x.gmv_rs));
  document.getElementById('trendCard').innerHTML =
    `<div style="display:flex;justify-content:space-between;align-items:center"><b style="font-size:13px">14-Day Sales Trend (GMV Rs.)</b><span style="font-size:11px;color:var(--muted)">Hover bars for daily orders &amp; Rs.</span></div>` +
    `<div class="bars">` + trend.map(x=>{
      const h = Math.max(4, Math.round((x.gmv_rs / maxGmv) * 74));
      return `<div class="bar-col" title="${x.date}: ${x.orders} orders · Rs. ${x.gmv_rs.toLocaleString()}"><div class="bar" style="height:${h}px"></div><div class="bar-lbl">${x.date.slice(5)}</div></div>`;
    }).join('') + `</div>`;

  // Active riders dropdown for order reassign
  const activeRiders = d.users.filter(u=>u.role==='driver' && u.is_active);
  const riderOpts = `<option value="">Reassign...</option>` + activeRiders.map(r=>`<option value="${r.id}">${esc(r.full_name)} (#${r.id})</option>`).join('');

  // Live Orders
  const filteredOrders = d.recent_orders.filter(o=>match(o.id,o.status,o.customer_name,o.customer_phone,o.rider_name,o.address,o.items_summary));
  document.getElementById('tab-orders').innerHTML = `<table><thead><tr><th>#</th><th>Status</th><th>Customer &amp; Phone</th><th>Rider</th><th>Dishes &amp; Address</th><th>Total</th><th>Ops Actions</th></tr></thead><tbody>` +
    (filteredOrders.length ? filteredOrders.map(o=>{
      const cls = o.status==='delivered'?'green':(o.status==='cancelled'?'red':'orange');
      const actions = o.status==='delivered'
        ? `<span style="color:var(--muted);font-size:11px">Completed</span>`
        : `<div style="display:flex;flex-direction:column;gap:5px"><select onchange="if(this.value)orderAction(${o.id},'reassign',this.value)">${riderOpts}</select>${o.status!=='cancelled'?`<button class="btn btn-sm btn-red" onclick="orderAction(${o.id},'cancel')">Cancel</button>`:''}</div>`;
      return `<tr><td><b>#${o.id}</b><br><span style="color:var(--muted);font-size:11px">${fmtDate(o.created_at)}</span></td><td><span class="pill ${cls}">${esc(o.status)}</span></td><td><b>${esc(o.customer_name)}</b><br>${esc(o.customer_phone)}<br>${waLink(o.customer_phone)}</td><td>${esc(o.rider_name)}</td><td>${esc(o.items_summary)}<br><span style="color:var(--muted)">${esc(o.address)}</span></td><td><b>Rs. ${o.total_rs}</b></td><td>${actions}</td></tr>`;
    }).join('') : '<tr><td colspan="7" style="color:var(--muted)">No matching orders.</td></tr>') + '</tbody></table>';

  // 4% COD Settlements per Rider
  const settlements = (d.rider_settlements||[]).filter(r=>match(r.name,r.phone,r.driver_id));
  document.getElementById('tab-settlements').innerHTML = `<table><thead><tr><th>Rider</th><th>Today (24h)</th><th>7d Delivered</th><th>7d Cancel %</th><th>7d Sales</th><th>7d 4% Due</th><th>All-Time 4%</th><th>Invoice</th></tr></thead><tbody>` +
    (settlements.length ? settlements.map(r=>{
      const msg = encodeURIComponent(`Hi ${r.name}, RUVO Weekly 4% COD Settlement:\\n- Delivered Orders (7d): ${r.delivered_7d}\\n- Delivered Sales: Rs. ${r.delivered_gmv_7d_rs}\\n- 4% Platform Fee Due: Rs. ${r.commission_4pct_7d_rs}\\nThank you for riding with RUVO!`);
      const invBtn = digits(r.phone) ? `<a class="btn btn-sm btn-green" style="text-decoration:none;display:inline-block" href="https://wa.me/${digits(r.phone)}?text=${msg}" target="_blank" rel="noopener">WhatsApp Invoice</a>` : '-';
      const flag = r.suspicious_cancel ? ` <span class="pill red">HIGH CANCEL</span>` : '';
      return `<tr><td><b>${esc(r.name)}</b> (#${r.driver_id})<br><span style="color:var(--muted);font-size:11px">${esc(r.phone)}</span></td><td><b>Rs. ${(r.delivered_gmv_24h_rs||0).toLocaleString()}</b><br><span style="color:var(--muted);font-size:11px">${r.delivered_24h||0} orders · 4%: Rs. ${r.commission_4pct_24h_rs||0}</span></td><td><b>${r.delivered_7d}</b></td><td>${r.cancel_rate_7d_pct}% (${r.cancelled_7d})${flag}</td><td>Rs. ${r.delivered_gmv_7d_rs.toLocaleString()}</td><td><b style="color:#4ce09b">Rs. ${r.commission_4pct_7d_rs.toLocaleString()}</b></td><td style="color:var(--muted)">Rs. ${r.commission_4pct_total_rs.toLocaleString()} (${r.delivered_total})</td><td>${invBtn}</td></tr>`;
    }).join('') : '<tr><td colspan="8" style="color:var(--muted)">No riders yet.</td></tr>') + '</tbody></table>';

  // Users helper with 1-click Activate/Hide
  function renderUsers(list){
    const filtered = list.filter(u=>match(u.id,u.full_name,u.phone,u.email,u.availability));
    return `<table><thead><tr><th>ID</th><th>Name</th><th>Phone &amp; Contact</th><th>Email</th><th>Status</th><th>Orders</th><th>Control</th></tr></thead><tbody>` +
      (filtered.length ? filtered.map(u=>`<tr><td>#${u.id}</td><td><b>${esc(u.full_name)}</b><br><span style="color:var(--muted);font-size:11px">${fmtDate(u.created_at)}</span></td><td>${esc(u.phone)}<br>${waLink(u.phone)}</td><td>${esc(u.email||'-')}</td><td><span class="pill ${u.is_active?'green':'red'}">${u.is_active?(u.availability||'active'):'hidden'}</span></td><td><b>${u.orders_count}</b></td><td><button class="btn btn-sm ${u.is_active?'btn-red':'btn-green'}" onclick="toggleUserActive(${u.id},${!u.is_active})">${u.is_active?'Hide / Suspend':'Activate'}</button></td></tr>`).join('')
      : '<tr><td colspan="7" style="color:var(--muted)">No matching users.</td></tr>') + '</tbody></table>';
  }
  document.getElementById('tab-riders').innerHTML = renderUsers(d.users.filter(u=>u.role==='driver'));
  document.getElementById('tab-customers').innerHTML = renderUsers(d.users.filter(u=>u.role==='customer'));

  // Analytics
  const funnelRows = Object.entries(d.funnel_7d).sort((a,b)=>b[1]-a[1])
    .map(([k,v])=>`<tr><td>${esc(k)}</td><td><b>${v}</b></td></tr>`).join('') || '<tr><td colspan="2" style="color:var(--muted)">No events in last 7 days.</td></tr>';
  const dishRows = d.top_dishes
    .map(x=>`<tr><td>${esc(x.name)}</td><td><b>${x.units_sold}</b></td><td>Rs. ${x.revenue_rs.toLocaleString()}</td></tr>`).join('') || '<tr><td colspan="3" style="color:var(--muted)">No orders yet.</td></tr>';
  const searchRows = d.top_searches_7d
    .map(x=>`<tr><td>${esc(x.query)}</td><td><b>${x.count}</b></td></tr>`).join('') || '<tr><td colspan="2" style="color:var(--muted)">No search queries logged yet.</td></tr>';
  document.getElementById('tab-analytics').innerHTML = `<div class="grid2">
    <div><h3 style="margin:0 0 8px">Top Ordered Dishes</h3><table><thead><tr><th>Dish</th><th>Sold</th><th>Revenue</th></tr></thead><tbody>${dishRows}</tbody></table></div>
    <div><h3 style="margin:0 0 8px">7-Day Activity Funnel</h3><table><thead><tr><th>Event</th><th>Count</th></tr></thead><tbody>${funnelRows}</tbody></table>
    <h3 style="margin:18px 0 8px">Top Searches (7d)</h3><table><thead><tr><th>Search</th><th>Count</th></tr></thead><tbody>${searchRows}</tbody></table></div>
  </div>`;

  // Errors
  document.getElementById('tab-errors').innerHTML = `<table><thead><tr><th>Time</th><th>Method</th><th>Path</th><th>Error</th></tr></thead><tbody>` +
    (d.server_errors_24h.length ? d.server_errors_24h.map(e=>`<tr><td>${fmtDate(e.created_at)}</td><td>${esc(e.method)}</td><td>${esc(e.path)}</td><td><span class="pill red">${esc(e.error_type)}</span></td></tr>`).join('')
    : '<tr><td colspan="4" style="color:#4ce09b">Zero server 500 errors in the last 24 hours.</td></tr>') + '</tbody></table>';
}

function scheduleAuto(){
  if(autoTimer) clearInterval(autoTimer);
  if(autoRefresh){
    autoTimer = setInterval(()=>{ const k = getKey(); if(k) loadOverview(k); }, 30000);
  }
}

async function loadOverview(key){
  const errEl = document.getElementById('lockErr');
  errEl.textContent = '';
  try{
    const r = await fetch('/api/admin/overview', {headers:{'X-Admin-Key': key}});
    const data = await r.json().catch(()=>({}));
    if(!r.ok){
      errEl.textContent = data.detail || ('Access denied ('+r.status+')');
      sessionStorage.removeItem(KEY_STORAGE);
      document.getElementById('lockScreen').classList.remove('hidden');
      document.getElementById('dash').classList.add('hidden');
      return;
    }
    sessionStorage.setItem(KEY_STORAGE, key);
    document.getElementById('lockScreen').classList.add('hidden');
    document.getElementById('dash').classList.remove('hidden');
    renderAll(data);
    scheduleAuto();
  }catch(_){
    errEl.textContent = 'Network error loading dashboard.';
  }
}

document.getElementById('loginForm').addEventListener('submit', e=>{
  e.preventDefault();
  loadOverview(document.getElementById('keyInput').value.trim());
});
document.getElementById('refreshBtn').addEventListener('click', ()=>{ const k=getKey(); if(k) loadOverview(k); });
document.getElementById('csvBtn').addEventListener('click', exportOrdersCsv);
document.getElementById('autoBtn').addEventListener('click', ()=>{
  autoRefresh = !autoRefresh;
  document.getElementById('autoBtn').textContent = 'Auto 30s: ' + (autoRefresh ? 'ON' : 'OFF');
  scheduleAuto();
});
document.getElementById('searchBox').addEventListener('input', ()=>{ if(currentData) renderAll(currentData); });
document.getElementById('lockBtn').addEventListener('click', ()=>{
  if(autoTimer) clearInterval(autoTimer);
  sessionStorage.removeItem(KEY_STORAGE);
  document.getElementById('keyInput').value = '';
  document.getElementById('dash').classList.add('hidden');
  document.getElementById('lockScreen').classList.remove('hidden');
});
document.querySelectorAll('.tab').forEach(btn=>{
  btn.addEventListener('click', ()=>{
    document.querySelectorAll('.tab').forEach(b=>b.classList.remove('active'));
    btn.classList.add('active');
    const name = btn.getAttribute('data-tab');
    ['orders','settlements','riders','customers','analytics','errors'].forEach(t=>{
      document.getElementById('tab-'+t).classList.toggle('hidden', t!==name);
    });
  });
});
const saved = getKey();
if(saved) loadOverview(saved);
</script>
</body>
</html>"""
    return HTMLResponse(html, headers=_NO_INDEX_HEADERS)
