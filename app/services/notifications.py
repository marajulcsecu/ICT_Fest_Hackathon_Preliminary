"""Side effects that accompany booking lifecycle events.

Each booking change sends a (simulated) notification email and appends an
audit-log entry. Locks are always acquired in the SAME order (audit then
email) to prevent AB-BA deadlocks under concurrent create/cancel bursts
(spec §4.16: service must not hang).
"""
import threading
import time

_email_lock = threading.Lock()
_audit_lock = threading.Lock()


def _send_email(kind: str, booking) -> None:
    # Simulated SMTP round-trip.
    time.sleep(0.12)


def _write_audit(kind: str, booking) -> None:
    # Simulated audit-log formatting/flush.
    time.sleep(0.1)


def notify_created(booking) -> None:
    with _audit_lock:
        with _email_lock:
            _send_email("created", booking)
        _write_audit("created", booking)


def notify_cancelled(booking) -> None:
    with _audit_lock:
        with _email_lock:
            _send_email("cancelled", booking)
        _write_audit("cancelled", booking)
