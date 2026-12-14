from datetime import datetime, timedelta, timezone
import hmac

from fastapi import APIRouter, Depends, Header, HTTPException
from fastapi.responses import HTMLResponse, JSONResponse
from sqlalchemy import func, select
from sqlalchemy.orm import Session, selectinload

from app.api.delivery import get_db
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
        .limit(150)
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

    # 2. Orders & GMV / 4% COD Commission
    all_orders = db.scalars(
        select(FoodOrder)
        .options(selectinload(FoodOrder.lines))
        .order_by(FoodOrder.id.desc())
        .limit(200)
    ).all()

    orders_today = 0
    orders_7d = 0
    delivered_total = 0
    gmv_7d = 0
    gmv_total = 0
    delivered_gmv_7d = 0
    delivered_gmv_total = 0
    recent_orders = []

    for o in all_orders:
        order_total = sum(int(l.price) * int(l.quantity) for l in o.lines)
        created = o.created_at
        if created is not None and created.tzinfo is None:
            created = created.replace(tzinfo=timezone.utc)
        is_24h = created is not None and created >= cutoff_24h
        is_7d = created is not None and created >= cutoff_7d
        is_delivered = o.status == "delivered"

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

        if len(recent_orders) < 40:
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
                    "rider_name": d_name,
                    "address": o.address,
                    "total_rs": order_total,
                    "items_summary": summary,
                }
            )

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
  <title>RUVO Owner Dashboard</title>
  <style>
    :root{--orange:#ff6900;--bg:#0f1115;--card:#171a21;--border:#262b36;--ink:#f4f6fa;--muted:#9aa3b2;--green:#159b60;--red:#e5484d}
    *{box-sizing:border-box}
    body{margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;background:var(--bg);color:var(--ink);line-height:1.45}
    .wrap{max-width:1160px;margin:0 auto;padding:18px 16px 56px}
    header{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px;margin-bottom:18px}
    .brand{display:flex;align-items:center;gap:10px;font-weight:800;font-size:20px}
    .badge{width:34px;height:34px;border-radius:10px;background:var(--orange);display:grid;place-items:center;color:#fff}
    .btn{background:var(--orange);color:#fff;border:0;padding:9px 14px;border-radius:10px;font-weight:700;cursor:pointer;font-size:13px}
    .btn-ghost{background:var(--card);color:var(--ink);border:1px solid var(--border)}
    .lock{max-width:400px;margin:64px auto;background:var(--card);border:1px solid var(--border);border-radius:18px;padding:24px}
    .lock h2{margin:0 0 8px}
    .lock p{margin:0 0 16px;color:var(--muted);font-size:13px}
    .lock input{width:100%;padding:11px 12px;border-radius:10px;border:1px solid var(--border);background:var(--bg);color:var(--ink);font-size:14px;margin-bottom:12px}
    .err{color:var(--red);font-size:13px;margin-top:8px}
    .kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:10px;margin-bottom:18px}
    .kpi{background:var(--card);border:1px solid var(--border);border-radius:14px;padding:14px}
    .kpi .lbl{font-size:12px;color:var(--muted)}
    .kpi .val{font-size:24px;font-weight:800;margin-top:4px}
    .kpi .sub{font-size:11px;color:var(--muted);margin-top:2px}
    .tabs{display:flex;flex-wrap:wrap;gap:8px;margin-bottom:14px}
    .tab{padding:8px 14px;border-radius:999px;background:var(--card);border:1px solid var(--border);color:var(--muted);cursor:pointer;font-weight:700;font-size:13px}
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
    @media(max-width:760px){.grid2{grid-template-columns:1fr}}
    .hidden{display:none}
  </style>
</head>
<body>
  <div class="wrap">
    <div id="lockScreen" class="lock">
      <div class="brand" style="margin-bottom:14px"><span class="badge">&#9889;</span>RUVO Owner</div>
      <h2>Private Dashboard</h2>
      <p>Enter your <code>ADMIN_DASHBOARD_KEY</code> to view live riders, customers, phone numbers, orders, and analytics.</p>
      <form id="loginForm">
        <input id="keyInput" type="password" placeholder="Admin key" autocomplete="current-password" required>
        <button class="btn" type="submit" style="width:100%">Unlock Dashboard</button>
      </form>
      <div id="lockErr" class="err"></div>
    </div>

    <div id="dash" class="hidden">
      <header>
        <div class="brand"><span class="badge">&#9889;</span>RUVO Owner Dashboard</div>
        <div style="display:flex;gap:8px;align-items:center">
          <span id="updatedAt" style="font-size:12px;color:var(--muted)"></span>
          <button class="btn" id="refreshBtn">Refresh</button>
          <button class="btn btn-ghost" id="lockBtn">Lock</button>
        </div>
      </header>

      <div class="kpis" id="kpiGrid"></div>

      <div class="tabs">
        <button class="tab active" data-tab="orders">Live Orders</button>
        <button class="tab" data-tab="riders">Riders</button>
        <button class="tab" data-tab="customers">Customers</button>
        <button class="tab" data-tab="analytics">What Customers Want</button>
        <button class="tab" data-tab="errors">Errors (24h)</button>
      </div>

      <div id="tab-orders" class="panel"></div>
      <div id="tab-riders" class="panel hidden"></div>
      <div id="tab-customers" class="panel hidden"></div>
      <div id="tab-analytics" class="panel hidden"></div>
      <div id="tab-errors" class="panel hidden"></div>
    </div>
  </div>
<script>
const KEY_STORAGE = 'ruvo_admin_key_v1';
let currentData = null;

function esc(s){return String(s==null?'':s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
function waLink(phone){
  const d = String(phone||'').replace(/\\D/g,'');
  if(!d) return '';
  return `<a class="link" href="https://wa.me/${d}" target="_blank" rel="noopener">WhatsApp</a> &middot; <a class="link" href="tel:+${d}">Call</a>`;
}
function fmtDate(iso){if(!iso)return '-';try{return new Date(iso).toLocaleString();}catch(_){return iso;}}

function renderAll(d){
  currentData = d;
  document.getElementById('updatedAt').textContent = 'Updated ' + new Date(d.generated_at).toLocaleTimeString();
  const k = d.kpis;
  document.getElementById('kpiGrid').innerHTML = [
    ['Customers', k.total_customers, 'Registered buyers'],
    ['Riders', `${k.active_riders} / ${k.total_riders}`, 'Active / Total'],
    ['Orders (24h / 7d)', `${k.orders_today} / ${k.orders_7d}`, `Delivered total: ${k.delivered_total}`],
    ['Sales 7d (GMV)', `Rs. ${k.gmv_7d_rs.toLocaleString()}`, `Total: Rs. ${k.gmv_total_rs.toLocaleString()}`],
    ['4% COD Comm (7d)', `Rs. ${k.commission_4pct_7d_rs.toLocaleString()}`, `Total: Rs. ${k.commission_4pct_total_rs.toLocaleString()}`],
  ].map(([l,v,s])=>`<div class="kpi"><div class="lbl">${l}</div><div class="val">${v}</div><div class="sub">${s}</div></div>`).join('');

  // Orders
  document.getElementById('tab-orders').innerHTML = `<table><thead><tr><th>#</th><th>Status</th><th>Customer & Phone</th><th>Rider</th><th>Dishes & Address</th><th>Total</th><th>Time</th></tr></thead><tbody>` +
    (d.recent_orders.length ? d.recent_orders.map(o=>{
      const cls = o.status==='delivered'?'green':(o.status==='cancelled'?'red':'orange');
      return `<tr><td><b>#${o.id}</b></td><td><span class="pill ${cls}">${esc(o.status)}</span></td><td><b>${esc(o.customer_name)}</b><br>${esc(o.customer_phone)}<br>${waLink(o.customer_phone)}</td><td>${esc(o.rider_name)}</td><td>${esc(o.items_summary)}<br><span style="color:var(--muted)">${esc(o.address)}</span></td><td><b>Rs. ${o.total_rs}</b></td><td style="color:var(--muted)">${fmtDate(o.created_at)}</td></tr>`;
    }).join('') : '<tr><td colspan="7" style="color:var(--muted)">No orders yet.</td></tr>') + '</tbody></table>';

  // Users helper
  function renderUsers(list){
    return `<table><thead><tr><th>ID</th><th>Name</th><th>Phone & Contact</th><th>Email</th><th>Status</th><th>Orders</th><th>Joined</th></tr></thead><tbody>` +
      (list.length ? list.map(u=>`<tr><td>#${u.id}</td><td><b>${esc(u.full_name)}</b></td><td>${esc(u.phone)}<br>${waLink(u.phone)}</td><td>${esc(u.email||'-')}</td><td><span class="pill ${u.is_active?'green':'red'}">${u.is_active?(u.availability||'active'):'inactive'}</span></td><td><b>${u.orders_count}</b></td><td style="color:var(--muted)">${fmtDate(u.created_at)}</td></tr>`).join('')
      : '<tr><td colspan="7" style="color:var(--muted)">None yet.</td></tr>') + '</tbody></table>';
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
  }catch(_){
    errEl.textContent = 'Network error loading dashboard.';
  }
}

document.getElementById('loginForm').addEventListener('submit', e=>{
  e.preventDefault();
  loadOverview(document.getElementById('keyInput').value.trim());
});
document.getElementById('refreshBtn').addEventListener('click', ()=>{
  const k = sessionStorage.getItem(KEY_STORAGE);
  if(k) loadOverview(k);
});
document.getElementById('lockBtn').addEventListener('click', ()=>{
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
    ['orders','riders','customers','analytics','errors'].forEach(t=>{
      document.getElementById('tab-'+t).classList.toggle('hidden', t!==name);
    });
  });
});
const saved = sessionStorage.getItem(KEY_STORAGE);
if(saved) loadOverview(saved);
</script>
</body>
</html>"""
    return HTMLResponse(html, headers=_NO_INDEX_HEADERS)
