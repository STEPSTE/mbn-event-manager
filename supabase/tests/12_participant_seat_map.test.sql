-- Plan de salle personnel (suivi et billet)
select tests.open_event();
create temp table u as select tests.create_user('finance@example.test', array['finance_manager']) as finance;
create temp table b as select tests.book('student', 'couple', 'cash') as res;
create temp table other as select tests.book('student', 'solo', 'cash') as res;

-- Avant encaissement : aucun plan
select tests.eq(jsonb_array_length(public.get_my_seat_map((select res ->> 'reference' from b), (select res ->> 'tracking_token' from b)) -> 'rooms'), 0,
                'pas de plan tant que la réservation n''est pas confirmée');

select tests.claims((select finance from u));
select public.admin_record_payment((select (res ->> 'booking_id')::uuid from b), 800, 'cash', null, null);
select public.admin_record_payment((select (res ->> 'booking_id')::uuid from other), 500, 'cash', null, null);
select tests.clear_claims();

create temp table m as select public.get_my_seat_map((select res ->> 'reference' from b), (select res ->> 'tracking_token' from b)) as j;
select tests.eq(jsonb_array_length((select j -> 'rooms' from m)), 1, 'un duo est dans une seule salle');
select tests.eq((select count(*)::int from m, jsonb_array_elements(j -> 'rooms' -> 0 -> 'seats') s where (s ->> 'mine')::boolean), 2,
                'les deux places du duo sont mises en évidence');
select tests.eq(jsonb_array_length((select j -> 'rooms' -> 0 -> 'my_seats' from m)), 2, 'liste des places du participant');
select tests.ok((select count(*) from m, jsonb_array_elements(j -> 'rooms' -> 0 -> 'seats') s) > 2, 'le plan contient toute la salle');
select tests.ok((select bool_and(s -> 'holder' = 'null'::jsonb and s -> 'code' = 'null'::jsonb)
                   from m, jsonb_array_elements(j -> 'rooms' -> 0 -> 'seats') s where not (s ->> 'mine')::boolean),
                'confidentialité : aucun nom ni code sur les autres sièges');
select tests.ok(not exists (select 1 from m, jsonb_array_elements(j -> 'rooms') r, jsonb_array_elements(r -> 'seats') s
                             where s ->> 'holder' like '%' || (select first_name from public.participants where booking_id = (select (res ->> 'booking_id')::uuid from other) limit 1) || '%'
                               and (select first_name from public.participants where booking_id = (select (res ->> 'booking_id')::uuid from other) limit 1)
                                   <> (select first_name from public.participants where booking_id = (select (res ->> 'booking_id')::uuid from b) limit 1)),
                'le voisin d''une autre réservation n''apparaît pas');

-- Billet : uniquement la place de ce billet
select tests.eq((select count(*)::int from jsonb_array_elements(
                   public.get_ticket_seat_map((select qr_token from public.tickets
                     where booking_id = (select (res ->> 'booking_id')::uuid from b) and status = 'active' limit 1)) -> 'rooms' -> 0 -> 'seats') s
                 where (s ->> 'mine')::boolean), 1, 'billet : une seule place mise en évidence');
select tests.throws($$select public.get_ticket_seat_map('inexistant-0000000000000000000000')$$, 'TICKET_NOT_FOUND', 'billet inconnu refusé');
select tests.throws($$select public.get_my_seat_map((select res ->> 'reference' from b), 'mauvais-jeton-mauvais-jeton-xx')$$, 'BOOKING_NOT_FOUND', 'jeton invalide refusé');
