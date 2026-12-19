#!/usr/bin/env bash
# Builds a throwaway database, applies the Supabase stand-in, all migrations and the demo seed, then runs the SQL tests.
# Usage: tests/run_local.sh [psql connection options]   (default: -h 127.0.0.1 -p 54329 -U postgres)
set -euo pipefail
cd "$(dirname "$0")/.."
CONN=("$@"); [ ${#CONN[@]} -eq 0 ] && CONN=(-h 127.0.0.1 -p 54329 -U postgres)
DB=${TEST_DB:-portfolio_test}
psql "${CONN[@]}" -X -q -d postgres -c "drop database if exists $DB" -c "create database $DB" >/dev/null
P=(psql "${CONN[@]}" -X -q -v ON_ERROR_STOP=1 -d "$DB")
"${P[@]}" -f tests/supabase_stub.sql >/dev/null
for f in supabase/migrations/*.sql; do "${P[@]}" -f "$f" >/dev/null || { echo "FAILED: $f"; exit 1; }; done
"${P[@]}" -f supabase/seed.sql >/dev/null
"${P[@]}" -f tests/helpers.sql >/dev/null
echo "schema + seed applied to $DB"
[ "${SKIP_SQL_TESTS:-0}" = 1 ] && exit 0
fail=0
for t in tests/sql/*.sql; do
  if out=$("${P[@]}" -t -A -f "$t" 2>&1); then echo "PASS $(basename "$t")"; echo "$out" | grep -E '^ok ' || true
  else echo "FAIL $(basename "$t")"; echo "$out" | grep -v NOTICE | grep -E "^ok|ERROR|NOT OK|CONTEXT|LINE" | tail -8; fail=1; fi
done
exit $fail
