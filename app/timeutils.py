"""Helpers for parsing input datetimes and rendering UTC responses."""
from datetime import datetime, timezone


def parse_input_datetime(value: str) -> datetime:
    """Parse an ISO 8601 datetime into a naive UTC datetime for storage.

    Per spec §4.1: inputs carrying a UTC offset are converted to UTC; naive
    inputs are treated as UTC. The DB stores naive UTC, so we strip tzinfo
    after the conversion.
    """
    dt = datetime.fromisoformat(value)
    if dt.tzinfo is not None:
        # Convert to UTC then drop tzinfo for storage (DB columns are naive UTC).
        dt = dt.astimezone(timezone.utc).replace(tzinfo=None)
    return dt


def iso_utc(dt: datetime) -> str:
    """Render a stored (naive UTC) datetime with an explicit UTC designator."""
    return dt.replace(tzinfo=timezone.utc).isoformat()
