-- =============================================================================
-- MBN Event Manager — Migration 010 : communications
-- File d'attente avec nouvelles tentatives (backoff exponentiel), idempotence,
-- modèles modifiables, envois individuels/groupés, historique.
-- Le traitement effectif (rendu + envoi Resend) est assuré par l'Edge Function
-- « process-email-queue » qui appelle email_claim_jobs / email_complete_job.
-- =============================================================================

-- Contexte complet de rendu d'un message
create or replace function public.email_job_context(p_job_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_job public.email_jobs;
  v_b public.bookings;
  v_e public.events;
  v_only uuid[];
begin
  select * into v_job from public.email_jobs where id = p_job_id;
  select * into v_e from public.events where id = v_job.event_id;
  if v_job.booking_id is not null then
    select * into v_b from public.bookings where id = v_job.booking_id;
  end if;
  if v_job.payload ? 'participant_ids' then
    select array_agg(value::uuid) into v_only from jsonb_array_elements_text(v_job.payload -> 'participant_ids');
  end if;

  return jsonb_build_object(
    'job', jsonb_build_object('id', v_job.id, 'template_code', v_job.template_code, 'to_email', v_job.to_email,
                              'to_name', v_job.to_name, 'payload', v_job.payload - 'tracking_token', 'attempts', v_job.attempts),
    'template', (select jsonb_build_object('subject', t.subject, 'body_html', t.body_html, 'attach_tickets', t.attach_tickets,
                                           'is_active', t.is_active)
                   from public.email_templates t where t.event_id = v_job.event_id and t.code = v_job.template_code),
    'event', jsonb_build_object('name', v_e.name, 'organization_name', v_e.organization_name, 'starts_at', v_e.starts_at,
                                'ends_at', v_e.ends_at, 'doors_open_at', v_e.doors_open_at, 'timezone', v_e.timezone,
                                'venue_name', v_e.venue_name, 'address', v_e.address, 'dress_code', v_e.dress_code,
                                'access_conditions', v_e.access_conditions, 'contact_email', v_e.contact_email,
                                'contact_phone', v_e.contact_phone, 'logo_url', v_e.logo_url, 'currency', v_e.currency,
                                'is_demo', v_e.is_demo),
    'booking', case when v_b.id is not null then jsonb_build_object(
        'id', v_b.id, 'reference', v_b.reference, 'tracking_token', v_b.tracking_token, 'status', v_b.status,
        'payment_status', v_b.payment_status, 'total_cents', v_b.total_cents,
        'amount_paid_cents', v_b.amount_paid_cents - v_b.amount_refunded_cents,
        'amount_due_cents', greatest(v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents), 0),
        'currency', v_b.currency, 'payment_method', v_b.payment_method,
        'payment_method_label', public.payment_method_label(v_b.payment_method),
        'pass_name', v_b.ticket_type_snapshot ->> 'name', 'category_label', v_b.ticket_type_snapshot ->> 'category_label',
        'seats_count', v_b.seats_count, 'expires_at', v_b.expires_at, 'cancel_reason', v_b.cancel_reason,
        'anonymized', v_b.anonymized_at is not null) end,
    'participants', case when v_b.id is not null then (
        select coalesce(jsonb_agg(public.checkin_participant_payload(p.id)
                                  || jsonb_build_object('email', p.email, 'position', p.position) order by p.position), '[]'::jsonb)
          from public.participants p where p.booking_id = v_b.id) else '[]'::jsonb end,
    'payment_instructions', case when v_b.id is not null then public.payment_instructions(v_b.event_id, v_b.payment_method) end,
    'tickets', case when v_b.id is not null and v_b.status = 'confirmed' then (
        select coalesce(jsonb_agg(public.get_ticket_document(t.id) order by p.position), '[]'::jsonb)
          from public.tickets t join public.participants p on p.id = t.participant_id
         where t.booking_id = v_b.id and t.status = 'active' and (v_only is null or t.participant_id = any (v_only)))
      else '[]'::jsonb end
  );
end;
$$;

-- --------------------------------------------------- Worker (service_role) --
-- Réserve un lot de messages à envoyer (FOR UPDATE SKIP LOCKED : plusieurs
-- exécutions simultanées ne traitent jamais le même message).
create or replace function public.email_claim_jobs(p_limit int default 10)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_ids uuid[];
begin
  -- Messages restés « en cours » (worker interrompu) : remis en file
  update public.email_jobs set status = 'pending', locked_at = null
   where status = 'processing' and locked_at < now() - interval '15 minutes';

  with picked as (
    select id from public.email_jobs
     where status = 'pending' and next_attempt_at <= now()
     order by next_attempt_at, created_at
     limit least(greatest(p_limit, 1), 50)
     for update skip locked
  ),
  updated as (
    update public.email_jobs j set status = 'processing', locked_at = now(), attempts = j.attempts + 1
      from picked where j.id = picked.id
    returning j.id
  )
  select array_agg(id) into v_ids from updated;

  return (select coalesce(jsonb_agg(public.email_job_context(id)), '[]'::jsonb) from unnest(v_ids) id);
end;
$$;

create or replace function public.email_complete_job(
  p_job_id uuid,
  p_success boolean,
  p_provider_id text default null,
  p_error text default null,
  p_subject text default null,
  p_permanent boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_job public.email_jobs;
  v_final boolean;
begin
  select * into v_job from public.email_jobs where id = p_job_id for update;
  if not found or v_job.status <> 'processing' then
    return jsonb_build_object('ok', false, 'reason', 'not_processing');
  end if;
  if p_success then
    update public.email_jobs set status = 'sent', sent_at = now(), provider_message_id = p_provider_id, subject = p_subject,
           last_error = null, locked_at = null,
           payload = payload - 'tracking_token'  -- aucun secret conservé après envoi
     where id = p_job_id;
    insert into public.email_logs (job_id, event_id, template_code, to_email, subject, status, provider_message_id)
    values (p_job_id, v_job.event_id, v_job.template_code, v_job.to_email, p_subject, 'sent', p_provider_id);
    return jsonb_build_object('ok', true, 'status', 'sent');
  end if;
  v_final := p_permanent or v_job.attempts >= v_job.max_attempts;
  update public.email_jobs set
    status = case when v_final then 'failed' else 'pending' end::public.email_job_status,
    next_attempt_at = now() + make_interval(mins => least(power(2, v_job.attempts)::int, 240)),
    last_error = left(p_error, 1000), subject = coalesce(p_subject, subject), locked_at = null
   where id = p_job_id;
  insert into public.email_logs (job_id, event_id, template_code, to_email, subject, status, error)
  values (p_job_id, v_job.event_id, v_job.template_code, v_job.to_email, p_subject,
          case when p_permanent and p_error like 'SKIPPED%' then 'skipped' else 'failed' end, left(p_error, 1000));
  return jsonb_build_object('ok', true, 'status', case when v_final then 'failed' else 'retry' end);
end;
$$;

-- ------------------------------------------------------- Back-office --------
create or replace function public.admin_list_email_templates(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_any_permission(array['communications.send', 'communications.templates']);
  return (select coalesce(jsonb_agg(to_jsonb(t) order by t.code), '[]'::jsonb) from public.email_templates t where t.event_id = p_event_id);
end;
$$;

create or replace function public.admin_update_email_template(p_template_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_t public.email_templates;
begin
  perform public.require_permission('communications.templates');
  if p_data ? 'body_html' and (p_data ->> 'body_html') ~* '<\s*(script|iframe|object|embed|form)\y|javascript:|\son[a-z]+\s*=' then
    perform public.raise_app_error('UNSAFE_TEMPLATE', 'Le modèle contient du contenu interdit (scripts, formulaires ou gestionnaires d''événements).');
  end if;
  update public.email_templates set
    subject = coalesce(public.clean_text(p_data ->> 'subject', 200), subject),
    body_html = coalesce(nullif(p_data ->> 'body_html', ''), body_html),
    attach_tickets = coalesce((p_data ->> 'attach_tickets')::boolean, attach_tickets),
    is_active = coalesce((p_data ->> 'is_active')::boolean, is_active),
    updated_by = auth.uid()
  where id = p_template_id
  returning * into v_t;
  if v_t.id is null then
    perform public.raise_app_error('TEMPLATE_NOT_FOUND', 'Modèle introuvable.');
  end if;
  perform public.log_audit(v_t.event_id, 'communications.template_updated', 'email_template', v_t.id, jsonb_build_object('code', v_t.code));
  return to_jsonb(v_t);
end;
$$;

-- Contexte de prévisualisation basé sur une réservation réelle (lecture seule)
create or replace function public.admin_email_preview_context(p_event_id uuid, p_booking_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_booking uuid := p_booking_id;
  v_e public.events;
  v_b public.bookings;
begin
  perform public.require_any_permission(array['communications.send', 'communications.templates']);
  select * into v_e from public.events where id = p_event_id;
  if v_booking is null then
    select id into v_booking from public.bookings where event_id = p_event_id and anonymized_at is null
     order by (status = 'confirmed') desc, created_at desc limit 1;
  end if;
  select * into v_b from public.bookings where id = v_booking;
  return jsonb_build_object(
    'event', jsonb_build_object('name', v_e.name, 'organization_name', v_e.organization_name, 'starts_at', v_e.starts_at,
                                'ends_at', v_e.ends_at, 'doors_open_at', v_e.doors_open_at, 'timezone', v_e.timezone,
                                'venue_name', v_e.venue_name, 'address', v_e.address, 'dress_code', v_e.dress_code,
                                'access_conditions', v_e.access_conditions, 'contact_email', v_e.contact_email,
                                'contact_phone', v_e.contact_phone, 'logo_url', v_e.logo_url, 'currency', v_e.currency,
                                'is_demo', v_e.is_demo),
    'booking', case when v_b.id is not null then jsonb_build_object(
        'id', v_b.id, 'reference', v_b.reference, 'tracking_token', 'APERCU-JETON-FICTIF', 'status', v_b.status,
        'payment_status', v_b.payment_status, 'total_cents', v_b.total_cents,
        'amount_paid_cents', v_b.amount_paid_cents - v_b.amount_refunded_cents,
        'amount_due_cents', greatest(v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents), 0),
        'currency', v_b.currency, 'payment_method', v_b.payment_method,
        'payment_method_label', public.payment_method_label(v_b.payment_method),
        'pass_name', v_b.ticket_type_snapshot ->> 'name', 'category_label', v_b.ticket_type_snapshot ->> 'category_label',
        'seats_count', v_b.seats_count, 'expires_at', v_b.expires_at, 'cancel_reason', v_b.cancel_reason) end,
    'participants', case when v_b.id is not null then (
        select coalesce(jsonb_agg(public.checkin_participant_payload(p.id) || jsonb_build_object('position', p.position) order by p.position), '[]'::jsonb)
          from public.participants p where p.booking_id = v_b.id) else '[]'::jsonb end,
    'payment_instructions', case when v_b.id is not null then public.payment_instructions(v_b.event_id, v_b.payment_method) end,
    'tickets', '[]'::jsonb
  );
end;
$$;

-- Envoi individuel ou groupé (destinataires : participants principaux des
-- réservations ciblées ; option : seconds participants ayant un e-mail)
create or replace function public.admin_send_email(p_event_id uuid, p_params jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_code text := p_params ->> 'template_code';
  v_batch text := public.gen_code(10);
  v_ids uuid[];
  v_id uuid;
  v_count int := 0;
  v_payload jsonb := '{}'::jsonb;
  v_filters jsonb := coalesce(p_params -> 'filters', '{}'::jsonb);
begin
  perform public.require_permission('communications.send');
  if not exists (select 1 from public.email_templates where event_id = p_event_id and code = v_code and is_active) then
    perform public.raise_app_error('TEMPLATE_NOT_FOUND', 'Modèle introuvable ou désactivé.');
  end if;
  if v_code = 'custom_message' then
    if public.clean_text(p_params ->> 'subject', 200) is null or public.clean_text(p_params ->> 'message', 10000) is null then
      perform public.raise_app_error('INVALID_PAYLOAD', 'Objet et message obligatoires.');
    end if;
    v_payload := jsonb_build_object('subject', public.clean_text(p_params ->> 'subject', 200),
                                    'message', public.clean_text(p_params ->> 'message', 10000));
  end if;
  if v_code in ('payment_validated', 'tickets_resend') then
    perform public.require_permission('tickets.issue');
  end if;

  if jsonb_typeof(p_params -> 'booking_ids') = 'array' then
    select array_agg(value::uuid) into v_ids from jsonb_array_elements_text(p_params -> 'booking_ids');
  else
    select array_agg(b.id) into v_ids
      from public.bookings b
     where b.event_id = p_event_id and b.anonymized_at is null
       and (v_filters ->> 'status' is null or b.status::text = v_filters ->> 'status')
       and (v_filters ->> 'status' is not null or b.status in ('pending', 'confirmed'))
       and (v_filters ->> 'payment_status' is null or b.payment_status::text = v_filters ->> 'payment_status')
       and (v_filters ->> 'category' is null or b.ticket_type_snapshot ->> 'category_code' = v_filters ->> 'category')
       and (v_filters ->> 'pass' is null or b.ticket_type_snapshot ->> 'code' = v_filters ->> 'pass')
       and (v_filters ->> 'room_id' is null or exists (
             select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
              where sa.booking_id = b.id and sa.status <> 'released' and s.room_id = (v_filters ->> 'room_id')::uuid));
  end if;
  if v_ids is null then
    return jsonb_build_object('queued', 0, 'batch', v_batch);
  end if;
  if array_length(v_ids, 1) > 1000 then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Envoi limité à 1000 réservations par lot.');
  end if;

  foreach v_id in array v_ids loop
    if (select event_id from public.bookings where id = v_id) <> p_event_id then
      continue;
    end if;
    v_count := v_count + public.enqueue_booking_email(v_id, v_code, 'manual:' || v_batch || ':' || v_id, v_payload,
                                                      coalesce((p_params ->> 'include_secondary')::boolean, false));
  end loop;
  perform public.log_audit(p_event_id, 'communications.sent', 'event', p_event_id,
    jsonb_build_object('template', v_code, 'batch', v_batch, 'bookings', array_length(v_ids, 1), 'queued', v_count));
  return jsonb_build_object('queued', v_count, 'batch', v_batch);
end;
$$;

create or replace function public.admin_list_email_jobs(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := nullif(btrim(p_params ->> 'search'), '');
  v_limit int := least(greatest(coalesce((p_params ->> 'limit')::int, 50), 1), 500);
  v_offset int := greatest(coalesce((p_params ->> 'offset')::int, 0), 0);
  v_result jsonb;
begin
  perform public.require_permission('communications.send');
  with base as (
    select j.id, j.template_code, j.to_email, j.to_name, j.status, j.attempts, j.max_attempts, j.next_attempt_at,
           j.last_error, j.subject, j.sent_at, j.created_at, j.booking_id, b.reference
      from public.email_jobs j left join public.bookings b on b.id = j.booking_id
     where j.event_id = p_event_id
       and (p_params ->> 'status' is null or j.status::text = p_params ->> 'status')
       and (p_params ->> 'template_code' is null or j.template_code = p_params ->> 'template_code')
       and (v_search is null or j.to_email ilike '%' || v_search || '%' or b.reference ilike '%' || v_search || '%'
            or j.to_name ilike '%' || v_search || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'rows', coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc)
                        from (select * from base order by created_at desc limit v_limit offset v_offset) x), '[]'::jsonb),
    'summary', (select jsonb_object_agg(status, n) from (select status, count(*) n from public.email_jobs
                                                           where event_id = p_event_id group by status) s)
  ) into v_result;
  return v_result;
end;
$$;

create or replace function public.admin_retry_email_job(p_job_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_job public.email_jobs;
begin
  perform public.require_permission('communications.send');
  update public.email_jobs set status = 'pending', attempts = 0, next_attempt_at = now(), last_error = null
   where id = p_job_id and status in ('failed', 'cancelled')
  returning * into v_job;
  if v_job.id is null then
    perform public.raise_app_error('INVALID_JOB_STATE', 'Seul un envoi en échec ou annulé peut être relancé.');
  end if;
  perform public.log_audit(v_job.event_id, 'communications.retry', 'email_job', p_job_id, '{}'::jsonb);
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_cancel_email_job(p_job_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_job public.email_jobs;
begin
  perform public.require_permission('communications.send');
  update public.email_jobs set status = 'cancelled', last_error = 'Annulé par ' || public.actor_label()
   where id = p_job_id and status = 'pending'
  returning * into v_job;
  if v_job.id is null then
    perform public.raise_app_error('INVALID_JOB_STATE', 'Seul un envoi en attente peut être annulé.');
  end if;
  perform public.log_audit(v_job.event_id, 'communications.cancelled', 'email_job', p_job_id, '{}'::jsonb);
  return jsonb_build_object('ok', true);
end;
$$;
