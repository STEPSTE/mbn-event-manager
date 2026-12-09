#!/usr/bin/env bash
# =============================================================================
# Tests de concurrence : sessions PostgreSQL réellement parallèles.
#   • Scénario 18 : dernière place réservée simultanément par 10 personnes.
#   • Scénario 22 : double scan simultané du même billet (10 terminaux).
#   • Surréservation : 200 tentatives parallèles pour 160 places.
# Appelé par scripts/db-test.sh (variables PGHOST/PGPORT/PGUSER et
# MBN_TEST_TEMPLATE déjà définies).
# =============================================================================
set -euo pipefail

TEMPLATE="${MBN_TEST_TEMPLATE:-mbn_template}"
WORK="$(mktemp -d /tmp/mbn-conc.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
PSQL=(psql -X -q -v ON_ERROR_STOP=1)
export PGOPTIONS="-c client_min_messages=warning"
BARRIER_KEY=4242
FAILED=0

fresh_db() {
  "${PSQL[@]}" -d postgres -c "drop database if exists $1" -c "create database $1 template $TEMPLATE" >/dev/null
}

drop_db() {
  "${PSQL[@]}" -d postgres -c "drop database if exists $1" >/dev/null
}

# Barrière de départ : une session coordinatrice détient un verrou consultatif
# exclusif ; chaque session de test attend un verrou partagé sur la même clé.
# Quand toutes attendent, le coordinateur relâche le verrou et toutes les
# sessions démarrent au même instant.
start_barrier() {
  local db="$1" expected="$2"
  "${PSQL[@]}" -d "$db" -c "
    do \$\$
    declare i int := 0;
    begin
      perform pg_advisory_lock($BARRIER_KEY);
      loop
        exit when (select count(*) from pg_locks where locktype = 'advisory' and objid = $BARRIER_KEY and not granted) >= $expected
                  or i >= 300;
        perform pg_sleep(0.1);
        i := i + 1;
      end loop;
      perform pg_advisory_unlock($BARRIER_KEY);
    end \$\$;" >/dev/null &
  BARRIER_PID=$!
  # Attend que le coordinateur détienne effectivement le verrou
  for _ in $(seq 1 100); do
    if [ "$("${PSQL[@]}" -tA -d "$db" -c "select count(*) from pg_locks where locktype = 'advisory' and objid = $BARRIER_KEY and granted")" = "1" ]; then
      return 0
    fi
    sleep 0.05
  done
  echo "    impossible de mettre en place la barrière de départ" >&2
  return 1
}

wait_at_barrier() {
  echo "select pg_advisory_lock_shared($BARRIER_KEY); select pg_advisory_unlock_shared($BARRIER_KEY);"
}

check() {
  # check <condition SQL> <message> <base>
  local result
  result="$("${PSQL[@]}" -tA -d "$3" -c "select ($1)::boolean" 2>&1 || true)"
  if [ "$result" = "t" ]; then
    echo "      ok - $2"
  else
    echo "      ÉCHEC - $2 ($result)"
    FAILED=1
  fi
}

# -----------------------------------------------------------------------------
# Scénario 18 — dernière place disponible réservée simultanément
# -----------------------------------------------------------------------------
echo "  • Scénario 18 : dernière place disputée par 10 sessions"
DB=t_conc_last
fresh_db $DB
"${PSQL[@]}" -d $DB >/dev/null <<'SQL'
select tests.open_event();
-- Une seule place ouverte aux étudiants dans tout l'événement
with keep as (
  select s.id from public.seats s join public.rooms r on r.id = s.room_id
   where r.event_id = tests.event_id() and s.state = 'active' and s.zone in ('general', 'student')
   order by s.code limit 1
)
update public.seats s set state = 'blocked'
  from public.rooms r
 where r.id = s.room_id and r.event_id = tests.event_id() and s.state = 'active'
   and s.id not in (select id from keep);
SQL
N=10
start_barrier $DB $N
for i in $(seq 1 $N); do
  (
    "${PSQL[@]}" -tA -d $DB -c "$(wait_at_barrier)" \
      -c "select tests.claims(null, 'anon')" \
      -c "select 'RESULT:' || (public.create_booking(tests.payload('student', 'solo'))->>'status')" \
      >"$WORK/last_$i.out" 2>&1 || true
  ) &
done
wait
OK_COUNT=$(grep -l '^RESULT:pending' "$WORK"/last_*.out 2>/dev/null | wc -l)
FULL_COUNT=$(grep -l 'NO_SEATS_AVAILABLE' "$WORK"/last_*.out 2>/dev/null | wc -l)
if [ "$OK_COUNT" = "1" ] && [ "$FULL_COUNT" = "$((N - 1))" ]; then
  echo "      ok - une seule réservation acceptée, $FULL_COUNT refusées (complet)"
else
  echo "      ÉCHEC - réservations acceptées : $OK_COUNT, refusées pour cause de complet : $FULL_COUNT (sur $N)"
  cat "$WORK"/last_*.out | grep -vE '^(RESULT:|$)' | sort | uniq -c | head -5
  FAILED=1
fi
check "(select count(*) from public.seat_assignments where status in ('temporary','confirmed')) = 1" "une seule affectation de siège active" $DB
check "(select count(*) from public.bookings where status = 'pending') = 1" "une seule réservation enregistrée" $DB
drop_db $DB

# -----------------------------------------------------------------------------
# Scénario 22 — double scan simultané du même billet
# -----------------------------------------------------------------------------
echo "  • Scénario 22 : même billet scanné simultanément par 10 terminaux"
DB=t_conc_scan
fresh_db $DB
"${PSQL[@]}" -d $DB >/dev/null <<'SQL'
select tests.open_event();
create table tests.conc_ctx as
  select tests.create_user('finance.conc@example.test', array['finance_manager']) as finance,
         tests.create_user('agent.conc@example.test', array['checkin_agent']) as agent,
         null::uuid as booking, null::text as token;
update tests.conc_ctx set booking = (tests.book('student', 'solo')->>'booking_id')::uuid;
select tests.pay(booking, finance) from tests.conc_ctx;
update tests.conc_ctx set token = (select t.qr_token from public.tickets t where t.booking_id = conc_ctx.booking and t.status = 'active');
SQL
AGENT=$("${PSQL[@]}" -tA -d $DB -c "select agent from tests.conc_ctx")
TOKEN=$("${PSQL[@]}" -tA -d $DB -c "select token from tests.conc_ctx")
if [ -z "$TOKEN" ]; then
  echo "      ÉCHEC - aucun billet actif généré pour le test"
  FAILED=1
else
  N=10
  start_barrier $DB $N
  for i in $(seq 1 $N); do
    (
      "${PSQL[@]}" -tA -d $DB -c "$(wait_at_barrier)" \
        -c "select tests.claims('$AGENT')" \
        -c "select 'RESULT:' || (public.checkin_scan('MBNT1.$TOKEN', 'terminal-$i')->>'result')" \
        >"$WORK/scan_$i.out" 2>&1 || true
    ) &
  done
  wait
  VALID=$(grep -l '^RESULT:valid' "$WORK"/scan_*.out 2>/dev/null | wc -l)
  USED=$(grep -l '^RESULT:already_used' "$WORK"/scan_*.out 2>/dev/null | wc -l)
  if [ "$VALID" = "1" ] && [ "$USED" = "$((N - 1))" ]; then
    echo "      ok - une seule entrée validée, $USED scans signalés « déjà utilisé »"
  else
    echo "      ÉCHEC - validés : $VALID, déjà utilisés : $USED (sur $N)"
    cat "$WORK"/scan_*.out | grep -vE '^$' | sort | uniq -c | head -5
    FAILED=1
  fi
  check "(select count(*) from public.checkins where status = 'active') = 1" "un seul enregistrement d'entrée actif" $DB
fi
drop_db $DB

# -----------------------------------------------------------------------------
# Surréservation — 200 tentatives parallèles (solos et duos, deux catégories)
# -----------------------------------------------------------------------------
echo "  • Surréservation : 200 tentatives parallèles pour 160 places"
DB=t_conc_over
fresh_db $DB
"${PSQL[@]}" -d $DB -c "select tests.open_event()" >/dev/null
ATTEMPTS=200
PARALLEL=40
seq 1 $ATTEMPTS | xargs -P $PARALLEL -I{} bash -c '
  i={}
  case $((i % 4)) in
    0) cat=student; pass=solo ;;
    1) cat=student; pass=couple ;;
    2) cat=staff; pass=solo ;;
    3) cat=staff; pass=couple ;;
  esac
  psql -X -q -tA -d '"$DB"' -c "select tests.claims(null, '"'"'anon'"'"')" \
    -c "select '"'"'RESULT:'"'"' || (public.create_booking(tests.payload('"'"'$cat'"'"', '"'"'$pass'"'"'))->>'"'"'status'"'"')" \
    >"'"$WORK"'/over_$i.out" 2>&1 || true
'
ACCEPTED=$(grep -l '^RESULT:pending' "$WORK"/over_*.out 2>/dev/null | wc -l)
REFUSED=$(grep -l 'NO_SEATS_AVAILABLE' "$WORK"/over_*.out 2>/dev/null | wc -l)
OTHER=$((ATTEMPTS - ACCEPTED - REFUSED))
echo "      (acceptées : $ACCEPTED, refusées car complet : $REFUSED, autres : $OTHER)"
if [ "$OTHER" = "0" ]; then
  echo "      ok - chaque tentative aboutit ou est refusée proprement (aucune erreur inattendue)"
else
  echo "      ÉCHEC - $OTHER tentative(s) en erreur inattendue"
  grep -hvE '^(RESULT:|$)' "$WORK"/over_*.out | sed 's/^psql:[^:]*:[0-9]*: //' | sort | uniq -c | head -5
  FAILED=1
fi
check "(select count(*) from public.bookings where status = 'pending') = $ACCEPTED" "toutes les réservations acceptées sont enregistrées" $DB
check "(select count(*) from public.seat_assignments where status in ('temporary','confirmed'))
       <= (select count(*) from public.seats s join public.rooms r on r.id = s.room_id where r.event_id = tests.event_id() and s.state = 'active')" \
      "jamais plus de participants placés que de places actives" $DB
check "(select count(*) from public.seat_assignments where status in ('temporary','confirmed')) >= 150" \
      "la salle est (quasi) remplie : les places libres restantes ne peuvent accueillir personne" $DB
check "not exists (select seat_id from public.seat_assignments where status in ('temporary','confirmed') group by seat_id having count(*) > 1)" \
      "aucun siège attribué deux fois" $DB
check "not exists (select participant_id from public.seat_assignments where status in ('temporary','confirmed') group by participant_id having count(*) > 1)" \
      "aucun participant placé deux fois" $DB
check "not exists (
         select 1 from public.rooms r
          where r.event_id = tests.event_id()
            and (select count(*) from public.seat_assignments a join public.seats s on s.id = a.seat_id
                  where s.room_id = r.id and a.status in ('temporary','confirmed')) > r.capacity)" \
      "capacité de chaque salle respectée" $DB
check "not exists (
         select 1 from public.participants p join public.bookings b on b.id = p.booking_id
          where b.status = 'pending'
            and not exists (select 1 from public.seat_assignments a where a.participant_id = p.id and a.status in ('temporary','confirmed')))" \
      "aucun placement partiel : chaque participant d'une réservation acceptée a son siège" $DB
check "not exists (
         select 1 from public.bookings b
          where b.status = 'pending' and b.seats_count = 2
            and not (select public.seats_are_adjacent(min(a.seat_id::text)::uuid, max(a.seat_id::text)::uuid)
                       from public.seat_assignments a join public.participants p on p.id = a.participant_id
                      where p.booking_id = b.id and a.status in ('temporary','confirmed')))" \
      "chaque duo est placé sur deux sièges voisins" $DB
check "not exists (
         select 1 from public.seat_assignments a
           join public.seats s on s.id = a.seat_id
           join public.participants p on p.id = a.participant_id
           join public.participant_categories c on c.id = p.category_id
          where a.status in ('temporary','confirmed') and s.zone = 'admin' and c.code = 'student')" \
      "aucun étudiant sur les places réservées à l'administration" $DB
drop_db $DB

if [ "$FAILED" != "0" ]; then
  exit 1
fi
