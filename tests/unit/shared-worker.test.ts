import { describe, expect, it } from 'vitest';
import { processEmailQueue } from '@shared/email-worker.ts';
import { resendSender } from '@shared/resend.ts';
import { sanitizeFileName, sniffProofType } from '@shared/proof-file.ts';
import type { EmailContext } from '@shared/types.ts';

function ctx(id: string, code = 'booking_confirmation', status = 'pending'): EmailContext {
  return {
    job: { id, template_code: code, to_email: `${id}@example.test`, payload: {}, attempts: 1 },
    template: { subject: 'Sujet {{reference}}', body_html: '<p>Bonjour {{first_name}}</p>', attach_tickets: false, is_active: true },
    event: { name: 'Gala' },
    booking: {
      id: 'b', reference: 'GALA-1', status, payment_status: 'unpaid', total_cents: 500, amount_paid_cents: 0,
      amount_due_cents: 500, currency: 'EUR', payment_method: 'wero', payment_method_label: 'Wero', seats_count: 1,
    },
    participants: [{ participant_id: 'p', first_name: 'Alice', last_name: 'M', email: `${id}@example.test`, position: 1 }],
    payment_instructions: null,
    tickets: [],
  };
}

function harness(batches: EmailContext[][], send: Parameters<typeof processEmailQueue>[0]['send']) {
  const completed: Array<{ id: string; success: boolean; permanent?: boolean; error?: string | null }> = [];
  let i = 0;
  return {
    completed,
    run: () => processEmailQueue({
      siteUrl: 'https://x.test', deadline: Date.now() + 5000,
      claim: async () => batches[i++] ?? [],
      complete: async (id, r) => { completed.push({ id, ...r }); },
      send,
    }),
  };
}

describe("file d'e-mails", () => {
  it('envoie, enregistre le succès et vide la file', async () => {
    const h = harness([[ctx('a'), ctx('b')]], async () => ({ ok: true, id: 'msg' }));
    const report = await h.run();
    expect(report).toMatchObject({ claimed: 2, sent: 2, failed: 0 });
    expect(h.completed.every((c) => c.success)).toBe(true);
  });

  it('ignore un rappel devenu sans objet sans appeler le fournisseur', async () => {
    let calls = 0;
    const h = harness([[ctx('a', 'payment_reminder', 'cancelled')]], async () => { calls++; return { ok: true, id: 'x' }; });
    const report = await h.run();
    expect(calls).toBe(0);
    expect(report.skipped).toBe(1);
    expect(h.completed[0]).toMatchObject({ success: false, permanent: true });
  });

  it('suspend le lot si la clé du fournisseur est refusée', async () => {
    const h = harness([[ctx('a'), ctx('b'), ctx('c')]], async () => ({ ok: false, error: 'Resend 401', permanent: false, fatal: true }));
    const report = await h.run();
    expect(report.stopped).toBe('Resend 401');
    expect(h.completed).toHaveLength(3);
    expect(h.completed.every((c) => !c.success && !c.permanent)).toBe(true);
  });
});

describe('expéditeur Resend', () => {
  const message = {
    to: 'a@example.test', subject: 's', html: '<p>h</p>', text: 't', attachments: [], idempotencyKey: 'k-1', tag: 'booking_confirmation',
  };
  const fake = (status: number, body: unknown) => (async () => new Response(JSON.stringify(body), { status })) as unknown as typeof fetch;

  it("transmet la clé d'idempotence et renvoie l'identifiant", async () => {
    let headers: Headers | null = null;
    const send = resendSender({
      apiKey: 'k', from: 'f@example.test',
      fetchImpl: (async (_url: string, init: RequestInit) => { headers = new Headers(init.headers); return new Response('{"id":"m1"}'); }) as unknown as typeof fetch,
    });
    expect(await send(message)).toEqual({ ok: true, id: 'm1' });
    expect(headers!.get('Idempotency-Key')).toBe('k-1');
  });

  it('classe les erreurs (définitive, temporaire, configuration)', async () => {
    expect(await resendSender({ apiKey: 'k', from: 'f', fetchImpl: fake(422, { message: 'invalid to' }) })(message))
      .toMatchObject({ ok: false, permanent: true });
    expect(await resendSender({ apiKey: 'k', from: 'f', fetchImpl: fake(429, { message: 'rate' }) })(message))
      .toMatchObject({ ok: false, permanent: false });
    expect(await resendSender({ apiKey: 'k', from: 'f', fetchImpl: fake(401, { message: 'key' }) })(message))
      .toMatchObject({ ok: false, fatal: true });
  });
});

describe('justificatifs', () => {
  const bytes = (s: number[] | string) => typeof s === 'string' ? new TextEncoder().encode(s) : new Uint8Array(s);
  it('reconnaît les formats autorisés par leur signature', () => {
    expect(sniffProofType(bytes('%PDF-1.7 ...'))?.mime).toBe('application/pdf');
    expect(sniffProofType(bytes([0xff, 0xd8, 0xff, 0xe0, 0, 0]))?.mime).toBe('image/jpeg');
    expect(sniffProofType(bytes([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))?.mime).toBe('image/png');
    expect(sniffProofType(bytes('RIFF\0\0\0\0WEBPVP8 '))?.mime).toBe('image/webp');
    expect(sniffProofType(bytes('\0\0\0\x18ftypheic'))?.mime).toBe('image/heic');
  });
  it('refuse les autres fichiers, même renommés', () => {
    expect(sniffProofType(bytes('<svg onload=alert(1)>'))).toBeNull();
    expect(sniffProofType(bytes('MZ\x90\0'))).toBeNull();
  });
  it('nettoie le nom de fichier', () => {
    expect(sanitizeFileName('C:\\Users\\x\\reçu<1>.pdf')).toBe('reçu1.pdf');
  });
});
