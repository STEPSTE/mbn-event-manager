-- =============================================================================
-- MBN Event Manager — planification des tâches (à exécuter UNE fois, dans
-- l'éditeur SQL de Supabase, après le déploiement des migrations et des
-- Edge Functions). Ce fichier n'est PAS une migration : il contient des
-- valeurs propres à votre projet, à saisir au moment de l'exécution.
--
-- Prérequis :
--   • extensions pg_cron et pg_net activées (Database → Extensions) ;
--   • Edge Function « scheduler » déployée (--no-verify-jwt) ;
--   • secret CRON_SECRET défini pour les fonctions (même valeur que ci-dessous).
-- =============================================================================

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- 1. Secrets stockés dans Supabase Vault (jamais en clair dans le code).
--    Remplacez les deux valeurs entre chevrons AVANT d'exécuter.
select vault.create_secret('https://<VOTRE-PROJET>.supabase.co', 'mbn_project_url', 'URL du projet Supabase');
select vault.create_secret('<VALEUR-DE-CRON_SECRET>', 'mbn_cron_secret', 'Secret partagé avec l''Edge Function scheduler');

-- 2. Automatisations métier (en base) toutes les 5 minutes :
--    expiration des réservations non payées, liste d'attente, rappels de
--    paiement et d'événement, remerciements, contrôle de cohérence,
--    conservation des données (RGPD), purge technique.
select cron.schedule('mbn-maintenance', '*/5 * * * *', $$ select public.run_maintenance(); $$);

-- 3. Envoi des e-mails et suppression des fichiers : chaque minute, via
--    l'Edge Function (qui seule détient la clé Resend).
select cron.schedule('mbn-scheduler', '* * * * *', $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'mbn_project_url') || '/functions/v1/scheduler',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mbn_cron_secret')
    ),
    body := '{"tasks":["emails","storage"]}'::jsonb,
    timeout_milliseconds := 55000
  );
$$);

-- Vérification :
--   select jobname, schedule, active from cron.job;
--   select * from cron.job_run_details order by start_time desc limit 20;
--   select id, status_code, content from net._http_response order by created desc limit 10;
-- Désactivation :
--   select cron.unschedule('mbn-scheduler'); select cron.unschedule('mbn-maintenance');
