#!/usr/bin/env bash
# =============================================================================
# Tests de la base de données sur un PostgreSQL local éphémère.
#   1. crée un cluster temporaire ;
#   2. applique le stub Supabase (rôles, auth, storage) puis les migrations ;
#   3. exécute les tests SQL (supabase/tests/*.test.sql) ;
#   4. exécute les tests de concurrence (sessions parallèles).
# Usage : npm run test:db   (variables : PG_BIN, PG_TEST_PORT, KEEP_DB=1)
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PG_BIN="${PG_BIN:-$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)}"
PORT="${PG_TEST_PORT:-54329}"
DATA_DIR="$(mktemp -d /tmp/mbn-pgtest.XXXXXX)"
SOCK_DIR="$DATA_DIR/sock"
mkdir -p "$SOCK_DIR"

RUN_AS=()
if [ "$(id -u)" = "0" ]; then
  chown -R postgres:postgres "$DATA_DIR"
  RUN_AS=(runuser -u postgres --)
fi

cleanup() {
  "${RUN_AS[@]}" "$PG_BIN/pg_ctl" -D "$DATA_DIR/data" -m immediate stop >/dev/null 2>&1 || true
  if [ "${KEEP_DB:-0}" != "1" ]; then rm -rf "$DATA_DIR"; fi
}
trap cleanup EXIT

"${RUN_AS[@]}" "$PG_BIN/initdb" -D "$DATA_DIR/data" -U postgres --auth=trust --encoding=UTF8 --locale=C.UTF-8 >/dev/null
"${RUN_AS[@]}" "$PG_BIN/pg_ctl" -D "$DATA_DIR/data" -l "$DATA_DIR/server.log" \
  -o "-p $PORT -k $SOCK_DIR -c listen_addresses='' -c max_connections=80 -c timezone=Europe/Paris -c wal_level=logical" -w start >/dev/null

export PGHOST="$SOCK_DIR" PGPORT="$PORT" PGUSER=postgres PGDATABASE=postgres
PSQL=(psql -X -q -v ON_ERROR_STOP=1)
"${PSQL[@]}" -c "create database mbn_template" >/dev/null
TPL=(psql -X -q -v ON_ERROR_STOP=1 -d mbn_template)
export MBN_TEST_TEMPLATE=mbn_template

echo "▶ Application du stub Supabase et des migrations"
"${TPL[@]}" -f "$ROOT/supabase/tests/setup/supabase_stub.sql" >/dev/null
for f in "$ROOT"/supabase/migrations/*.sql; do
  echo "  • $(basename "$f")"
  "${TPL[@]}" -f "$f" >/dev/null
done
"${TPL[@]}" -f "$ROOT/supabase/tests/setup/test_helpers.sql" >/dev/null

PASS=0
FAIL=0
FAILED_FILES=()
echo "▶ Tests SQL"
for t in "$ROOT"/supabase/tests/*.test.sql; do
  name="$(basename "$t")"
  # Chaque fichier s'exécute dans une base clonée pour garantir l'isolement
  "${PSQL[@]}" -c "drop database if exists t_run" -c "create database t_run template mbn_template" >/dev/null
  if out="$("${PSQL[@]}" -tA -d t_run -f "$t" 2>&1)"; then
    echo "  ✔ $name"
    echo "$out" | grep -E '^ok ' | sed 's/^/      /' || true
    PASS=$((PASS + 1))
  else
    echo "  ✘ $name"
    echo "$out" | sed 's/^/      /'
    FAIL=$((FAIL + 1))
    FAILED_FILES+=("$name")
  fi
done

echo "▶ Tests de concurrence"
"${PSQL[@]}" -c "drop database if exists t_run" >/dev/null
if bash "$ROOT/scripts/concurrency-test.sh"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  FAILED_FILES+=("concurrency-test.sh")
fi

echo
echo "Résultat : $PASS suite(s) réussie(s), $FAIL en échec."
if [ "$FAIL" -gt 0 ]; then
  printf '  - %s\n' "${FAILED_FILES[@]}"
  exit 1
fi
