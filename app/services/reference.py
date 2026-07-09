"""Human-facing booking reference codes.

Codes are issued as ``CW-`` followed by a random 10-hex-digit suffix so
distinct calls produce distinct codes, even under concurrency. Uniqueness
is enforced by a DB unique index on ``bookings.reference_code``; the caller
is responsible for retrying on ``IntegrityError`` (see ``create_booking``).
"""
import secrets


def next_reference_code() -> str:
    return f"CW-{secrets.token_hex(5).upper()}"
