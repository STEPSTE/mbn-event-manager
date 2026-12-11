-- Informations communiquées par l'organisation (11/12/2026) :
-- lieu du gala : 38 avenue de Lingenfeld, 77200 Torcy ; date : 18/12/2026.
-- L'heure de début n'a pas encore été communiquée : elle n'est pas inventée
-- (la date sera enregistrée avec l'heure dès qu'elle sera connue, ou saisie
-- dans Paramètres › Événement).
update public.events
   set venue_name = coalesce(nullif(venue_name, ''), '38 avenue de Lingenfeld, Torcy'),
       address = coalesce(nullif(address, ''), '38 avenue de Lingenfeld, 77200 Torcy')
 where slug = 'gala-noel-mbn';
