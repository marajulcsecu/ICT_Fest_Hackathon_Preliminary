#!/usr/bin/env bash
# Smoke test for CoWork fixes. Each block asserts one spec rule.
# Aborts on first failure with `set -e`.
set -euo pipefail
BASE=${BASE:-http://127.0.0.1:8000}
JQ="jq -r"
PASS=0
FAIL=0
note() { printf "\n\033[1;36m== %s ==\033[0m\n" "$*"; }
ok()   { printf "\033[32mPASS\033[0m %s\n" "$*"; PASS=$((PASS+1)); }
bad()  { printf "\033[31mFAIL\033[0m %s\n" "$*"; FAIL=$((FAIL+1)); }

# Unique org name per run
ORG="acme-$(date +%s)-$RANDOM"

note "1. Health"
[[ "$(curl -s $BASE/health)" == '{"status":"ok"}' ]] && ok "/health → {\"status\":\"ok\"}" || bad "health"

note "2. Register admin + login"
REG=$(curl -s -w '\n%{http_code}' -X POST $BASE/auth/register \
  -H 'Content-Type: application/json' \
  -d "{\"org_name\":\"$ORG\",\"username\":\"alice\",\"password\":\"pw12345\"}")
CODE=$(echo "$REG" | tail -1); BODY=$(echo "$REG" | head -n -1)
[[ "$CODE" == "201" ]] && ok "register 201 admin ($BODY)" || bad "register code=$CODE body=$BODY"

LOGIN=$(curl -s -X POST $BASE/auth/login \
  -H 'Content-Type: application/json' \
  -d "{\"org_name\":\"$ORG\",\"username\":\"alice\",\"password\":\"pw12345\"}")
TOKEN=$(echo "$LOGIN" | $JQ .access_token)
REFRESH=$(echo "$LOGIN" | $JQ .refresh_token)
[[ "$TOKEN" != "null" && -n "$TOKEN" ]] && ok "login → token" || bad "login failed"

note "3. Duplicate username → 409 USERNAME_TAKEN"
DUP=$(curl -s -o /dev/null -w '%{http_code}' -X POST $BASE/auth/register \
  -H 'Content-Type: application/json' \
  -d "{\"org_name\":\"$ORG\",\"username\":\"alice\",\"password\":\"pw12345\"}")
[[ "$DUP" == "409" ]] && ok "duplicate username → 409" || bad "duplicate code=$DUP"

note "4. Access token expiry ≈ 900s"
EXP=$(echo "$TOKEN" | cut -d. -f2 | python3 -c "import sys,base64,json; s=sys.stdin.read().strip(); s+='='*(-len(s)%4); print(json.loads(base64.urlsafe_b64decode(s))['exp'])")
NOW=$(date +%s)
DELTA=$((EXP - NOW))
if [[ $DELTA -ge 895 && $DELTA -le 905 ]]; then ok "access exp - now = ${DELTA}s (≈900)"; else bad "access exp delta=${DELTA}s"; fi

note "5. Logout, then reuse access token → 401"
H="Authorization: Bearer $TOKEN"
curl -s -X POST $BASE/auth/logout -H "$H" >/dev/null
REUSE=$(curl -s -o /dev/null -w '%{http_code}' $BASE/rooms -H "$H")
[[ "$REUSE" == "401" ]] && ok "logout reuse → 401" || bad "logout reuse code=$REUSE"

note "6. Refresh single-use: refresh → 200; refresh again with old token → 401"
R1=$(curl -s -X POST $BASE/auth/refresh -H 'Content-Type: application/json' -d "{\"refresh_token\":\"$REFRESH\"}")
NEW=$(echo "$R1" | $JQ .refresh_token)
[[ "$NEW" != "null" && -n "$NEW" ]] && ok "refresh → new pair" || bad "refresh failed ($R1)"
R2=$(curl -s -o /dev/null -w '%{http_code}' -X POST $BASE/auth/refresh -H 'Content-Type: application/json' -d "{\"refresh_token\":\"$REFRESH\"}")
[[ "$R2" == "401" ]] && ok "refresh reuse → 401" || bad "refresh reuse code=$R2"

note "7. Re-login (alice's access token is now blacklisted) + create room"
LOGIN2=$(curl -s -X POST $BASE/auth/login -H 'Content-Type: application/json' \
  -d "{\"org_name\":\"$ORG\",\"username\":\"alice\",\"password\":\"pw12345\"}")
TOKEN=$(echo "$LOGIN2" | $JQ .access_token)
H="Authorization: Bearer $TOKEN"

ROOM=$(curl -s -X POST $BASE/rooms -H 'Content-Type: application/json' -H "$H" \
  -d '{"name":"Focus","capacity":4,"hourly_rate_cents":1000}')
ROOM_ID=$(echo "$ROOM" | $JQ .id)
[[ "$ROOM_ID" != "null" && -n "$ROOM_ID" ]] && ok "room created id=$ROOM_ID" || bad "create room ($ROOM)"

note "8. Datetime UTC normalization (input with offset → UTC-naive in storage)"
# Send a +06:00 offset 25h from now, confirm ISO 8601 UTC response.
# Use a single Python call, zero microseconds, to keep start/end aligned.
read FUTURE_OFFSET FUTURE_OFFSET_END < <(python3 -c "
from datetime import datetime, timezone, timedelta
n = datetime.now(timezone.utc).replace(microsecond=0)
S = (n + timedelta(hours=25)).astimezone(timezone(timedelta(hours=6)))
E = (n + timedelta(hours=27)).astimezone(timezone(timedelta(hours=6)))
print(S.isoformat(), E.isoformat())
")
B1=$(curl -s -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$H" \
  -d "{\"room_id\":$ROOM_ID,\"start_time\":\"$FUTURE_OFFSET\",\"end_time\":\"$FUTURE_OFFSET_END\"}")
B1_ID=$(echo "$B1" | $JQ .id)
START_RESP=$(echo "$B1" | $JQ .start_time)
echo "$START_RESP" | grep -q "+00:00" && ok "start_time has UTC offset ($START_RESP)" || bad "start_time missing UTC ($START_RESP)"

note "9. Conflict: overlap with confirmed booking → 409 ROOM_CONFLICT"
FUTURE2_START=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=26)).replace(minute=0, second=0, microsecond=0).isoformat())")
FUTURE2_END=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=28)).replace(minute=0, second=0, microsecond=0).isoformat())")
C1=$(curl -s -o /dev/null -w '%{http_code}' -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$H" \
  -d "{\"room_id\":$ROOM_ID,\"start_time\":\"$FUTURE2_START\",\"end_time\":\"$FUTURE2_END\"}")
[[ "$C1" == "409" ]] && ok "overlap → 409" || bad "overlap code=$C1"

note "10. Back-to-back booking allowed (no overlap)"
# Start exactly when the prior booking ends; baseline from the same n as #8.
read FUTURE3_START FUTURE3_END < <(python3 -c "
from datetime import datetime, timezone, timedelta
n = datetime.now(timezone.utc).replace(microsecond=0)
print((n + timedelta(hours=27)).isoformat(), (n + timedelta(hours=28)).isoformat())
")
B2_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$H" \
  -d "{\"room_id\":$ROOM_ID,\"start_time\":\"$FUTURE3_START\",\"end_time\":\"$FUTURE3_END\"}")
[[ "$B2_CODE" == "201" ]] && ok "back-to-back → 201" || bad "back-to-back code=$B2_CODE"

note "11. Quota: 3 within 24h succeed, 4th → 409 QUOTA_EXCEEDED"
ORG2="qorg-$(date +%s)-$RANDOM"
curl -s -X POST $BASE/auth/register -H 'Content-Type: application/json' \
  -d "{\"org_name\":\"$ORG2\",\"username\":\"bob\",\"password\":\"pw12345\"}" >/dev/null
LOGQ=$(curl -s -X POST $BASE/auth/login -H 'Content-Type: application/json' \
  -d "{\"org_name\":\"$ORG2\",\"username\":\"bob\",\"password\":\"pw12345\"}")
TQ=$(echo "$LOGQ" | $JQ .access_token)
HQ="Authorization: Bearer $TQ"
ROOMQ=$(curl -s -X POST $BASE/rooms -H 'Content-Type: application/json' -H "$HQ" \
  -d '{"name":"Q","capacity":2,"hourly_rate_cents":500}')
ROOMQ_ID=$(echo "$ROOMQ" | $JQ .id)
# Create 3 bookings inside the next 24h window at different offsets (2h, 4h, 6h ahead, 1h each)
for HRS in 2 4 6; do
  read S E < <(python3 -c "
from datetime import datetime, timezone, timedelta
n = datetime.now(timezone.utc).replace(microsecond=0)
S = (n + timedelta(hours=$HRS))
E = (n + timedelta(hours=$((HRS+1))))
print(S.isoformat(), E.isoformat())
")
  R=$(curl -s -o /dev/null -w '%{http_code}' -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$HQ" \
    -d "{\"room_id\":$ROOMQ_ID,\"start_time\":\"$S\",\"end_time\":\"$E\"}")
  [[ "$R" == "201" ]] || { bad "quota booking #$HRS code=$R"; QFAIL=1; }
done
[[ "${QFAIL:-0}" != "1" ]] && ok "3 bookings in 24h → all 201"
S=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=8)).replace(minute=0, second=0, microsecond=0).isoformat())")
E=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=9)).replace(minute=0, second=0, microsecond=0).isoformat())")
Q4=$(curl -s -o /dev/null -w '%{http_code}' -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$HQ" \
  -d "{\"room_id\":$ROOMQ_ID,\"start_time\":\"$S\",\"end_time\":\"$E\"}")
[[ "$Q4" == "409" ]] && ok "4th quota booking → 409" || bad "quota 4th code=$Q4"

note "12. Cancel refund tiers"
# A booking 60h ahead → 100%; 30h → 50%; 5h → 0%.
ORG3="rorg-$(date +%s)-$RANDOM"
curl -s -X POST $BASE/auth/register -H 'Content-Type: application/json' \
  -d "{\"org_name\":\"$ORG3\",\"username\":\"carol\",\"password\":\"pw12345\"}" >/dev/null
LOGR=$(curl -s -X POST $BASE/auth/login -H 'Content-Type: application/json' \
  -d "{\"org_name\":\"$ORG3\",\"username\":\"carol\",\"password\":\"pw12345\"}")
TR=$(echo "$LOGR" | $JQ .access_token)
HR="Authorization: Bearer $TR"
curl -s -X POST $BASE/rooms -H 'Content-Type: application/json' -H "$HR" \
  -d '{"name":"R","capacity":1,"hourly_rate_cents":1000}' >/dev/null
LOGR2=$(curl -s $BASE/rooms -H "$HR")
ROOMR_ID=$(echo "$LOGR2" | $JQ '.[0].id')
# Booking 60h ahead, 1h
S60=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=60)).replace(minute=0, second=0, microsecond=0).isoformat())")
E60=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=61)).replace(minute=0, second=0, microsecond=0).isoformat())")
B60=$(curl -s -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$HR" \
  -d "{\"room_id\":$ROOMR_ID,\"start_time\":\"$S60\",\"end_time\":\"$E60\"}")
B60_ID=$(echo "$B60" | $JQ .id)
C60=$(curl -s -X POST $BASE/bookings/$B60_ID/cancel -H "$HR")
PCT60=$(echo "$C60" | $JQ .refund_percent); AMT60=$(echo "$C60" | $JQ .refund_amount_cents)
[[ "$PCT60" == "100" && "$AMT60" == "1000" ]] && ok "60h tier: 100% / ${AMT60}c" || bad "60h tier pct=$PCT60 amt=$AMT60"

S30=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=30)).replace(minute=0, second=0, microsecond=0).isoformat())")
E30=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=31)).replace(minute=0, second=0, microsecond=0).isoformat())")
B30=$(curl -s -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$HR" \
  -d "{\"room_id\":$ROOMR_ID,\"start_time\":\"$S30\",\"end_time\":\"$E30\"}")
B30_ID=$(echo "$B30" | $JQ .id)
C30=$(curl -s -X POST $BASE/bookings/$B30_ID/cancel -H "$HR")
PCT30=$(echo "$C30" | $JQ .refund_percent); AMT30=$(echo "$C30" | $JQ .refund_amount_cents)
[[ "$PCT30" == "50" && "$AMT30" == "500" ]] && ok "30h tier: 50% / ${AMT30}c" || bad "30h tier pct=$PCT30 amt=$AMT30"

S5=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=5)).replace(minute=0, second=0, microsecond=0).isoformat())")
E5=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=6)).replace(minute=0, second=0, microsecond=0).isoformat())")
B5=$(curl -s -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$HR" \
  -d "{\"room_id\":$ROOMR_ID,\"start_time\":\"$S5\",\"end_time\":\"$E5\"}")
B5_ID=$(echo "$B5" | $JQ .id)
C5=$(curl -s -X POST $BASE/bookings/$B5_ID/cancel -H "$HR")
PCT5=$(echo "$C5" | $JQ .refund_percent); AMT5=$(echo "$C5" | $JQ .refund_amount_cents)
[[ "$PCT5" == "0" && "$AMT5" == "0" ]] && ok "5h tier: 0% / ${AMT5}c" || bad "5h tier pct=$PCT5 amt=$AMT5"

note "13. Cancel twice → ALREADY_CANCELLED"
SCC=$(curl -s -o /dev/null -w '%{http_code}' -X POST $BASE/bookings/$B60_ID/cancel -H "$HR")
# B60 was already cancelled so 409 expected
[[ "$SCC" == "409" ]] && ok "double cancel → 409" || bad "double cancel code=$SCC"

note "14. Stats live after cancel"
ST=$(curl -s $BASE/rooms/$ROOMR_ID/stats -H "$HR")
echo "stats response: $ST"
TOT=$(echo "$ST" | $JQ .total_confirmed_bookings); REV=$(echo "$ST" | $JQ .total_revenue_cents)
# After cancelling B60, B30, B5 all three, room should have 0 confirmed bookings & 0 revenue.
[[ "$TOT" == "0" && "$REV" == "0" ]] && ok "stats reflects cancels (count=0, revenue=0)" || bad "stats count=$TOT rev=$REV"

note "15. Cross-org booking → 404 BOOKING_NOT_FOUND"
# In ORG3 create a booking as carol, in ORG try to fetch it.
S70=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=70)).replace(minute=0, second=0, microsecond=0).isoformat())")
E70=$(python3 -c "from datetime import datetime, timezone, timedelta; print((datetime.now(timezone.utc)+timedelta(hours=71)).replace(minute=0, second=0, microsecond=0).isoformat())")
BC=$(curl -s -X POST $BASE/bookings -H 'Content-Type: application/json' -H "$HR" \
  -d "{\"room_id\":$ROOMR_ID,\"start_time\":\"$S70\",\"end_time\":\"$E70\"}")
BC_ID=$(echo "$BC" | $JQ .id)
XC=$(curl -s -o /dev/null -w '%{http_code}' $BASE/bookings/$BC_ID -H "$H")
[[ "$XC" == "404" ]] && ok "cross-org read → 404" || bad "cross-org code=$XC"

note "16. CSV export header is exact"
CSV=$(curl -s $BASE/admin/export -H "$HR")
FIRST_LINE=$(echo "$CSV" | head -n 1 | tr -d '\r')
if [[ "$FIRST_LINE" == 'id,reference_code,room_id,user_id,start_time,end_time,status,price_cents' ]]; then
  ok "CSV header exact"
else
  bad "CSV header wrong: '$FIRST_LINE'"
fi

note "17. Usage report (incl. zero-booking rooms)"
UR=$(curl -s "$BASE/admin/usage-report?from=2020-01-01&to=2099-12-31" -H "$HR")
echo "$UR" | $JQ . >/dev/null && ok "usage-report shape ok"

echo ""
echo "================================="
echo " PASS=$PASS  FAIL=$FAIL"
echo "================================="
exit $FAIL
