// Expéditeur Resend (API HTTP). Aucun envoi simulé : sans clé valide,
// les messages restent en file et l'erreur est enregistrée.
import { bytesToBase64 } from './format.ts';
import type { OutgoingEmail, SendResult } from './email-worker.ts';

export interface ResendConfig {
  apiKey: string;
  /** ex. « Gala MBN <billetterie@domaine.fr> » (domaine vérifié chez Resend) */
  from: string;
  endpoint?: string;
  fetchImpl?: typeof fetch;
}

export function resendSender(cfg: ResendConfig) {
  const doFetch = cfg.fetchImpl ?? fetch;
  const endpoint = cfg.endpoint ?? 'https://api.resend.com/emails';

  return async function send(message: OutgoingEmail): Promise<SendResult> {
    const body = {
      from: cfg.from,
      to: [message.to],
      subject: message.subject,
      html: message.html,
      text: message.text,
      ...(message.replyTo ? { reply_to: message.replyTo } : {}),
      ...(message.attachments.length
        ? { attachments: message.attachments.map((a) => ({ filename: a.filename, content: bytesToBase64(a.content) })) }
        : {}),
      tags: [{ name: 'template', value: message.tag.replace(/[^A-Za-z0-9_-]/g, '_') }],
    };

    let response: Response;
    try {
      response = await doFetch(endpoint, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${cfg.apiKey}`,
          'Content-Type': 'application/json',
          'Idempotency-Key': message.idempotencyKey,
        },
        body: JSON.stringify(body),
      });
    } catch (e) {
      return { ok: false, error: `Réseau : ${e instanceof Error ? e.message : String(e)}`, permanent: false };
    }

    let payload: Record<string, unknown> = {};
    try {
      payload = await response.json();
    } catch {
      payload = {};
    }
    if (response.ok && typeof payload.id === 'string') return { ok: true, id: payload.id };

    const detail = `Resend ${response.status} : ${String(payload.message ?? payload.name ?? response.statusText)}`.slice(0, 900);
    if (response.status === 401 || response.status === 403) {
      return { ok: false, error: detail, permanent: false, fatal: true };
    }
    if (response.status === 400 || response.status === 422) {
      return { ok: false, error: detail, permanent: true };
    }
    // 409 (requête concurrente), 429 (débit), 5xx : nouvelle tentative plus tard
    return { ok: false, error: detail, permanent: false };
  };
}
