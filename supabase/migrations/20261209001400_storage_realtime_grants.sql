-- =============================================================================
-- MBN Event Manager — Migration 014 : stockage, temps réel et droits d'accès
-- Principe du moindre privilège :
--   * anon          : uniquement les 6 fonctions publiques ;
--   * authenticated : lecture des tables filtrée par RLS + fonctions admin
--                     (chacune vérifie elle-même la permission requise) ;
--   * service_role  : Edge Functions (file d'e-mails, justificatifs, tâches).
-- =============================================================================

-- ----------------------------------------------------------------- Storage --
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('payment-proofs', 'payment-proofs', false, 5242880,
   array['application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'image/heic']),
  ('event-assets', 'event-assets', true, 5242880,
   array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

-- Justificatifs : bucket privé. Lecture (URL signée temporaire) réservée aux
-- personnes habilitées ; écriture uniquement par l'Edge Function (service_role).
create policy "proofs_read_finance" on storage.objects for select to authenticated
  using (bucket_id = 'payment-proofs' and public.has_permission('payments.read'));

-- Visuels de l'événement : lecture publique, écriture par les administrateurs
create policy "assets_public_read" on storage.objects for select to anon, authenticated
  using (bucket_id = 'event-assets');
create policy "assets_admin_insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'event-assets' and public.has_permission('event.manage'));
create policy "assets_admin_update" on storage.objects for update to authenticated
  using (bucket_id = 'event-assets' and public.has_permission('event.manage'));
create policy "assets_admin_delete" on storage.objects for delete to authenticated
  using (bucket_id = 'event-assets' and public.has_permission('event.manage'));

-- ---------------------------------------------------------------- Realtime --
-- Tables sans colonne secrète : servent de signal pour rafraîchir les écrans.
do $$
declare
  v_table text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach v_table in array array['checkins', 'payments', 'seat_assignments'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
                      and schemaname = 'public' and tablename = v_table) then
        execute format('alter publication supabase_realtime add table public.%I', v_table);
      end if;
    end loop;
  end if;
end $$;

-- ------------------------------------------------------------ Tables -------
revoke all on all tables in schema public from anon;
revoke insert, update, delete, truncate, references, trigger on all tables in schema public from authenticated;
grant select on all tables in schema public to authenticated;
revoke all on all sequences in schema public from anon, authenticated;

-- Colonnes secrètes jamais lisibles via l'API, même par l'équipe
revoke select on public.bookings from authenticated;
grant select (id, event_id, reference, ticket_type_id, category_id, ticket_type_snapshot, seats_count, total_cents, currency,
              payment_method, status, payment_status, category_verification, amount_paid_cents, amount_refunded_cents,
              expires_at, source, created_by, consent_accepted_at, consent_version, user_comment, needs_attention,
              attention_reason, confirmed_at, cancelled_at, cancel_reason, expired_at, anonymized_at, is_demo,
              created_at, updated_at)
  on public.bookings to authenticated;
revoke select on public.tickets from authenticated;
grant select (id, event_id, booking_id, participant_id, seat_assignment_id, reference, version, status, snapshot,
              supersedes_ticket_id, issued_at, issued_by, revoked_at, revoked_by, revoke_reason)
  on public.tickets to authenticated;
revoke select on public.rate_limits, public.storage_deletions from authenticated;

-- --------------------------------------------------------- Fonctions -------
revoke execute on all functions in schema public from public, anon, authenticated;
alter default privileges in schema public revoke execute on functions from public;

-- API publique (sans compte)
grant execute on function
  public.get_public_event(text),
  public.create_booking(jsonb),
  public.get_booking_by_token(text, text),
  public.declare_payment(text, text, text, text),
  public.get_ticket_by_token(text),
  public.request_tracking_link(text, text)
to anon, authenticated;

-- Fonctions utilisées par les politiques RLS
grant execute on function
  public.has_permission(text),
  public.has_any_permission(text[]),
  public.is_staff(),
  public.request_role(),
  public.jwt_claims()
to authenticated;

-- Back-office : chaque fonction contrôle la permission nécessaire
do $$
declare
  v_fn record;
begin
  for v_fn in
    select p.oid::regprocedure as sig
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and (p.proname like 'admin\_%' or p.proname like 'checkin\_%')
       and p.proname not in ('checkin_ticket', 'checkin_participant_payload')
  loop
    execute format('grant execute on function %s to authenticated', v_fn.sig);
  end loop;
end $$;

-- Edge Functions et tâches planifiées
grant execute on all functions in schema public to service_role;
