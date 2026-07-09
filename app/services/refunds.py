"""Refund bookkeeping.

When a booking is cancelled a refund is calculated from its price and the
applicable notice tier, then written to the refund ledger with a processed
status. Amounts are stored in whole cents, rounded to the nearest cent with
half-cent values rounding UP per spec §4.6.
"""
import math
from datetime import datetime

from sqlalchemy.orm import Session

from ..models import Booking, RefundLog


def compute_refund_cents(price_cents: int, percent: int) -> int:
    """Apply the percent to ``price_cents`` with half-cent round-up.

    Uses ``math.floor(x + 0.5)`` so a half-cent always rounds away from zero
    (i.e. rounds up), matching spec §4.6.
    """
    raw = price_cents * (percent / 100.0)
    return int(math.floor(raw + 0.5))


def log_refund(db: Session, booking: Booking, percent: int) -> RefundLog:
    amount_cents = compute_refund_cents(booking.price_cents, percent)
    entry = RefundLog(
        booking_id=booking.id,
        amount_cents=amount_cents,
        status="processed",
        processed_at=datetime.utcnow(),
    )
    db.add(entry)
    # Intentionally do NOT commit here; the caller controls the transaction
    # so the refund and the booking status flip succeed (or fail) atomically.
    db.flush()
    return entry
