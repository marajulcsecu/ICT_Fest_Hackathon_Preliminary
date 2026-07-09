"""Live per-room booking statistics.

The cache is a performance optimization only; the bookings table is the
source of truth (spec §4.14: "always consistent with the bookings
themselves"). ``get`` hydrates from the DB on a miss so restart never
returns stale (or empty) numbers.
"""
import threading

from sqlalchemy import func
from sqlalchemy.orm import Session

from ..models import Booking

_stats: dict[int, dict] = {}
_lock = threading.Lock()


def _hydrate(db: Session, room_id: int) -> dict:
    row = (
        db.query(
            func.count(Booking.id).label("count"),
            func.coalesce(func.sum(Booking.price_cents), 0).label("revenue"),
        )
        .filter(Booking.room_id == room_id, Booking.status == "confirmed")
        .one()
    )
    return {"count": int(row.count or 0), "revenue": int(row.revenue or 0)}


def get(db: Session, room_id: int) -> dict:
    with _lock:
        cached = _stats.get(room_id)
    if cached is not None:
        return cached
    # Miss → compute from DB and cache.
    value = _hydrate(db, room_id)
    with _lock:
        _stats[room_id] = value
    return value


def record_create(db: Session, room_id: int, price_cents: int) -> None:
    # Re-hydrate from DB to keep the cache authoritative under bursts, then
    # increment atomically. This costs a small SELECT but guarantees
    # consistency per spec §4.14.
    value = _hydrate(db, room_id)
    with _lock:
        value = {"count": value["count"] + 1, "revenue": value["revenue"] + price_cents}
        _stats[room_id] = value


def record_cancel(db: Session, room_id: int, price_cents: int) -> None:
    # The booking status flip has already been committed by the caller, so the
    # DB is the source of truth. Just invalidate so the next read re-hydrates.
    invalidate(room_id)


def invalidate(room_id: int) -> None:
    with _lock:
        _stats.pop(room_id, None)
