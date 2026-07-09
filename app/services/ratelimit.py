"""Per-user rolling-window rate limiting for booking creation."""
import threading
import time

from ..errors import AppError

_WINDOW_SECONDS = 60
_MAX_REQUESTS = 20

_buckets: dict[int, list[float]] = {}
_lock = threading.Lock()


def record_and_check(user_id: int) -> None:
    # The entire trim+append+check MUST be atomic so concurrent requests can't
    # both observe the same pre-append state (spec §4.5: holds under concurrency).
    now = time.time()
    with _lock:
        bucket = [t for t in _buckets.get(user_id, []) if t > now - _WINDOW_SECONDS]
        if len(bucket) >= _MAX_REQUESTS:
            _buckets[user_id] = bucket
            raise AppError(429, "RATE_LIMITED", "Too many booking requests")
        bucket.append(now)
        _buckets[user_id] = bucket
