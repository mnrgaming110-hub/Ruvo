"""Real PostgreSQL duplicate-order test; explicitly CI-only, synthetic data."""
import os
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from unittest.mock import patch
from uuid import uuid4
import pytest
from sqlalchemy import select, func
from app.database import Base, engine, SessionLocal
from app.api.food import create_food_order, OrderInput, OrderLineInput
from app.models.user import User
from app.models.food import FoodItem, FoodOrder

@pytest.mark.skipif(os.getenv("RUVO_CI_POSTGRES") != "1", reason="isolated PostgreSQL only")
def test_simultaneous_checkout_same_key():
    assert engine.url.database == "ruvo_test"
    assert engine.url.host == "127.0.0.1"
    Base.metadata.create_all(engine)
    suffix = str(uuid4().int)[:9]
    with SessionLocal() as db:
        buyer = User(full_name="CI buyer", phone="94"+suffix, role="customer", is_phone_verified=True)
        seller = User(full_name="CI seller", phone="95"+suffix, role="seller", is_phone_verified=True)
        db.add_all([buyer, seller])
        db.flush()
        item = FoodItem(seller_id=seller.id, name="CI meal", price=250, photo="", available=True, pickup_address="CI kitchen")
        db.add(item)
        db.flush()
        buyer_id, item_id = buyer.id, item.id
        db.commit()
    key = uuid4().hex
    barrier = Barrier(2, timeout=10)
    def submit():
        with SessionLocal() as db:
            buyer = db.get(User, buyer_id)
            barrier.wait()
            return create_food_order(OrderInput(items=[OrderLineInput(id=item_id, quantity=1, price=250)],
                address="CI test delivery address", request_key=key), user=buyer, db=db)["order"]["id"]
    with patch("app.services.fcm_push.notify_new_order"), ThreadPoolExecutor(max_workers=2) as pool:
        a, b = list(pool.map(lambda _: submit(), range(2)))
    assert a == b
    with SessionLocal() as db:
        assert db.scalar(select(func.count()).select_from(FoodOrder).where(FoodOrder.customer_id == buyer_id, FoodOrder.request_key == key)) == 1
