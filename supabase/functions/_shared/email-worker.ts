// Traitement de la file d'e-mails, indépendant de la plateforme :
// l'Edge Function (Deno) fournit le client Supabase et l'expéditeur Resend.
//   1. email_claim_jobs   : réserve un lot (SKIP LOCKED, aucun doublon)
//   2. garde-fous         : messages devenus sans objet ignorés
//   3. rendu + billets PDF
//   4. envoi (clé d'idempotence par tentative)
//   5. email_complete_job : succès, ou nouvelle tentative avec backoff exponentiel
import { renderEmail, shouldSkip } from './email-render.ts';
import { buildTicketsPdf, ticketFileName } from './ticket-pdf.ts';
import type { EmailContext } from './types.ts';

export interface OutgoingEmail {
  to: string;
  replyTo?: string | null;
  subject: string;
  html: string;
  text: string;
  attachments: Array<{ filename: string; content: Uint8Array; contentType: string }>;
  idempotencyKey: string;
  tag: string;
}

export type SendResult =
  | { ok: true; id: string }
  | { ok: false; error: string; permanent: boolean; /** configuration invalide : arrêter le lot */ fatal?: boolean };

export interface WorkerDeps {
  claim(limit: number): Promise<EmailContext[]>;
  complete(jobId: string, r: { success: boolean; providerId?: string | null; error?: string | null; subject?: string | null; permanent?: boolean }): Promise<void>;
  send(message: OutgoingEmail): Promise<SendResult>;
  siteUrl: string;
  /** Horodatage (ms) au-delà duquel aucun nouveau lot n'est réservé */
  deadline: number;
  batchSize?: number;
  /** Pause entre deux envois (limite de débit du fournisseur) */
  pauseMs?: number;
  log?: (msg: string) => void;
}

export interface WorkerReport {
  claimed: number;
  sent: number;
  skipped: number;
  failed: number;
  stopped: string | null;
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

export async function buildOutgoingEmail(ctx: EmailContext, siteUrl: string): Promise<OutgoingEmail> {
  const job = ctx.job!;
  const rendered = renderEmail(ctx, { siteUrl });
  const attachments: OutgoingEmail['attachments'] = [];
  if (ctx.template?.attach_tickets) {
    for (const t of ctx.tickets.filter((x) => x.status === 'active' && x.token)) {
      attachments.push({
        filename: ticketFileName(t),
        content: await buildTicketsPdf([t], { siteUrl }),
        contentType: 'application/pdf',
      });
    }
  }
  return {
    to: job.to_email,
    replyTo: ctx.event.contact_email || null,
    subject: rendered.subject,
    html: rendered.html,
    text: rendered.text,
    attachments,
    idempotencyKey: `mbn-email-${job.id}-${job.attempts ?? 1}`,
    tag: job.template_code,
  };
}

export async function processEmailQueue(deps: WorkerDeps): Promise<WorkerReport> {
  const report: WorkerReport = { claimed: 0, sent: 0, skipped: 0, failed: 0, stopped: null };
  const log = deps.log ?? (() => {});
  while (Date.now() < deps.deadline && !report.stopped) {
    const batch = await deps.claim(deps.batchSize ?? 10);
    if (batch.length === 0) break;
    report.claimed += batch.length;

    for (let i = 0; i < batch.length; i++) {
      const ctx = batch[i];
      const job = ctx.job!;
      if (report.stopped) {
        // Lot interrompu : les messages restants repartent en file (nouvelle tentative)
        await deps.complete(job.id, { success: false, error: `Envoi suspendu : ${report.stopped}`, permanent: false });
        report.failed++;
        continue;
      }
      try {
        const skip = shouldSkip(ctx);
        if (skip) {
          await deps.complete(job.id, { success: false, error: skip.reason, permanent: true });
          if (skip.skipped) report.skipped++;
          else report.failed++;
          continue;
        }
        const message = await buildOutgoingEmail(ctx, deps.siteUrl);
        const result = await deps.send(message);
        if (result.ok) {
          await deps.complete(job.id, { success: true, providerId: result.id, subject: message.subject });
          report.sent++;
        } else {
          await deps.complete(job.id, { success: false, error: result.error, subject: message.subject, permanent: result.permanent });
          report.failed++;
          if (result.fatal) report.stopped = result.error;
        }
      } catch (e) {
        const msg = e instanceof Error ? e.message : String(e);
        log(`Erreur de traitement du message ${job.id} : ${msg}`);
        await deps.complete(job.id, { success: false, error: `Erreur de rendu : ${msg}`, permanent: false });
        report.failed++;
      }
      if (deps.pauseMs) await sleep(deps.pauseMs);
    }
  }
  return report;
}
