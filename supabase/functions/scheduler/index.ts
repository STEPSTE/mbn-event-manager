// =============================================================================
// Edge Function « scheduler » — traitement périodique
//   • emails  : envoi de la file d'e-mails via Resend (pièces jointes PDF)
//   • storage : suppression effective des justificatifs (RGPD)
// Appelée chaque minute par pg_cron + pg_net (en-tête x-cron-secret), ou par
// un membre de l'équipe disposant de « communications.send » (bouton
// « Traiter la file maintenant », tâche emails uniquement).
// Les automatisations métier (expiration, rappels, liste d'attente…) sont
// exécutées directement en base par pg_cron : select public.run_maintenance().
// Déployer avec : supabase functions deploy scheduler --no-verify-jwt
// =============================================================================
import { processEmailQueue } from '../_shared/email-worker.ts';
import { resendSender } from '../_shared/resend.ts';
import type { EmailContext } from '../_shared/types.ts';
import {
  adminClient, ConfigError, env, handler, HttpError, json, requireStaffPermission, safeEqual,
} from '../_shared/server/http.ts';

type Task = 'emails' | 'storage';
const TIME_BUDGET_MS = 45_000;

async function processStorageDeletions(): Promise<{ deleted: number }> {
  const db = adminClient();
  const { data, error } = await db.rpc('storage_pending_deletions', { p_limit: 100 });
  if (error) throw new Error(`storage_pending_deletions : ${error.message}`);
  const items = (data ?? []) as Array<{ id: string; bucket: string; path: string }>;
  const byBucket = new Map<string, Array<{ id: string; path: string }>>();
  for (const it of items) byBucket.set(it.bucket, [...(byBucket.get(it.bucket) ?? []), it]);
  let deleted = 0;
  for (const [bucket, list] of byBucket) {
    const { error: rmError } = await db.storage.from(bucket).remove(list.map((x) => x.path));
    if (rmError) {
      console.error(`Suppression impossible (${bucket}) : ${rmError.message}`);
      continue;
    }
    const { data: n } = await db.rpc('storage_mark_deleted', { p_ids: list.map((x) => x.id) });
    deleted += Number(n ?? 0);
  }
  return { deleted };
}

async function processEmails() {
  const apiKey = env('RESEND_API_KEY', false);
  const from = env('EMAIL_FROM', false);
  const siteUrl = env('PUBLIC_SITE_URL', false);
  if (!apiKey || !from || !siteUrl) {
    // Aucun message n'est réservé : ils restent en file jusqu'à la configuration.
    throw new ConfigError('RESEND_API_KEY, EMAIL_FROM et PUBLIC_SITE_URL doivent être définis pour envoyer les e-mails.');
  }
  const db = adminClient();
  return await processEmailQueue({
    siteUrl,
    deadline: Date.now() + TIME_BUDGET_MS,
    batchSize: 10,
    pauseMs: 550, // limite par défaut de Resend : 2 requêtes / seconde
    log: (m) => console.error(m),
    claim: async (limit) => {
      const { data, error } = await db.rpc('email_claim_jobs', { p_limit: limit });
      if (error) throw new Error(`email_claim_jobs : ${error.message}`);
      return (data ?? []) as EmailContext[];
    },
    complete: async (jobId, r) => {
      const { error } = await db.rpc('email_complete_job', {
        p_job_id: jobId,
        p_success: r.success,
        p_provider_id: r.providerId ?? null,
        p_error: r.error ?? null,
        p_subject: r.subject ?? null,
        p_permanent: r.permanent ?? false,
      });
      if (error) console.error(`email_complete_job ${jobId} : ${error.message}`);
    },
    send: resendSender({ apiKey, from }),
  });
}

Deno.serve(handler(async (req) => {
  let tasks: Task[] = ['emails', 'storage'];
  const cronSecret = env('CRON_SECRET', false);
  const provided = req.headers.get('x-cron-secret') ?? '';

  if (cronSecret && provided && safeEqual(provided, cronSecret)) {
    const body = await req.json().catch(() => ({}));
    if (Array.isArray(body?.tasks)) {
      tasks = body.tasks.filter((t: unknown): t is Task => t === 'emails' || t === 'storage');
    }
  } else if (req.headers.get('authorization')) {
    await requireStaffPermission(req, 'communications.send');
    tasks = ['emails'];
  } else {
    throw new HttpError(401, 'UNAUTHENTICATED', 'Accès refusé.');
  }

  const result: Record<string, unknown> = {};
  if (tasks.includes('storage')) result.storage = await processStorageDeletions();
  if (tasks.includes('emails')) result.emails = await processEmails();
  return json(req, 200, { ok: true, ...result });
}));
