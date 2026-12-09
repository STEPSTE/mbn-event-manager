import { useMemo, useRef, useState, type FormEvent } from 'react';
import { Link, useLocation, useParams } from 'react-router-dom';
import {
  BadgeCheck, CheckCircle2, Circle, Clock, Download, FileUp, Hourglass, Mail, MapPin, Ticket, XCircle,
} from 'lucide-react';
import { capitalize, formatCents, formatDate, formatDateTime, placementLabel } from '@shared/format.ts';
import { MAX_PROOF_BYTES } from '@shared/proof-file.ts';
import type { TicketDocument } from '@shared/types.ts';
import { PaymentInstructionsPanel } from '@/components/PaymentInstructionsPanel';
import { Alert, Badge, Button, Field, Input, Spinner, Textarea, type BadgeTone } from '@/components/ui';
import { callFunction, rpc } from '@/lib/api';
import { cn } from '@/lib/cn';
import { env } from '@/lib/env';
import { errorCode, errorMessage } from '@/lib/errors';
import type { PublicTicket, TrackedBooking } from '@/lib/types';
import { useAsync } from '@/lib/useAsync';
import { downloadBytes } from '@/lib/download';

// ------------------------------------------------- Demande de lien de suivi --
export function TrackingRequestPage() {
  const [reference, setReference] = useState('');
  const [email, setEmail] = useState('');
  const [state, setState] = useState<'idle' | 'loading' | 'sent' | 'error'>('idle');
  const [error, setError] = useState('');

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!reference.trim() || !email.trim()) {
      setError('Indiquez votre référence et votre adresse e-mail.');
      setState('error');
      return;
    }
    setState('loading');
    try {
      await rpc('request_tracking_link', { p_reference: reference.trim(), p_email: email.trim() });
      setState('sent');
    } catch (err) {
      setError(errorMessage(err));
      setState('error');
    }
  }

  return (
    <div className="container-page max-w-xl py-12 sm:py-16">
      <h1 className="text-3xl font-semibold sm:text-4xl">Suivre ma réservation</h1>
      <p className="mt-3 text-muted">
        Utilisez le lien personnel reçu par e-mail. Si vous l’avez perdu, indiquez votre référence et l’adresse e-mail du participant principal : un nouveau lien vous sera envoyé.
      </p>
      {state === 'sent' ? (
        <Alert tone="success" className="mt-8" title="Demande prise en compte">
          Si une réservation correspond à ces informations, un e-mail contenant un nouveau lien de suivi vient d’être envoyé. Les liens précédents ne sont plus valables.
        </Alert>
      ) : (
        <form onSubmit={submit} className="card mt-8 space-y-5 p-6" noValidate>
          <Field label="Référence de réservation" required hint="Format : GALA-XXXXXX">
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} value={reference} onChange={(e) => setReference(e.target.value.toUpperCase())} autoComplete="off" placeholder="GALA-" />}
          </Field>
          <Field label="Adresse e-mail" required>
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} type="email" inputMode="email" autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} />}
          </Field>
          {state === 'error' && <Alert tone="error">{error}</Alert>}
          <Button type="submit" loading={state === 'loading'} icon={<Mail className="size-4" aria-hidden />} className="w-full">
            Recevoir mon lien de suivi
          </Button>
        </form>
      )}
    </div>
  );
}

// ---------------------------------------------------------- Suivi détaillé --
export function readTrackingToken(hash: string, search: string): string {
  const fromHash = new URLSearchParams(hash.replace(/^#/, '')).get('t');
  const fromQuery = new URLSearchParams(search).get('t');
  return (fromHash || fromQuery || '').trim();
}

const STATUS: Record<TrackedBooking['booking']['status'], { label: string; tone: BadgeTone }> = {
  pending: { label: 'En attente de paiement', tone: 'warning' },
  confirmed: { label: 'Confirmée', tone: 'success' },
  waitlisted: { label: 'Liste d’attente', tone: 'info' },
  expired: { label: 'Expirée', tone: 'neutral' },
  cancelled: { label: 'Annulée', tone: 'danger' },
};

const PAYMENT: Record<TrackedBooking['booking']['payment_status'], string> = {
  unpaid: 'Non payé',
  verifying: 'Paiement en cours de vérification',
  partially_paid: 'Partiellement payé',
  paid: 'Payé',
  refused: 'Paiement refusé',
  refunded: 'Remboursé',
};

export function TrackingPage() {
  const { reference = '' } = useParams();
  const location = useLocation();
  const token = useMemo(() => readTrackingToken(location.hash, location.search), [location.hash, location.search]);
  const { data, loading, error, reload } = useAsync(
    () => (token ? rpc<TrackedBooking>('get_booking_by_token', { p_reference: reference, p_token: token }) : Promise.resolve(null)),
    [reference, token],
  );

  if (!token) {
    return (
      <div className="container-page max-w-xl py-16">
        <Alert tone="warning" title="Lien incomplet">
          Ce lien de suivi est incomplet. Utilisez le lien reçu par e-mail ou <Link to="/suivi" className="font-semibold underline">demandez un nouveau lien</Link>.
        </Alert>
      </div>
    );
  }
  if (loading && !data) return <Spinner className="py-32" label="Chargement de votre réservation…" />;
  if (error || !data) {
    return (
      <div className="container-page max-w-xl py-16">
        <Alert tone="error" title="Réservation introuvable"
          action={errorCode(error) === 'BOOKING_NOT_FOUND'
            ? <Link to="/suivi"><Button variant="secondary">Recevoir un nouveau lien</Button></Link>
            : <Button variant="secondary" onClick={() => void reload()}>Réessayer</Button>}>
          {errorMessage(error)}
        </Alert>
      </div>
    );
  }
  return <TrackingDetails data={data} reference={reference} token={token} onChange={() => void reload()} />;
}

function Timeline({ b }: { b: TrackedBooking['booking'] }) {
  const closed = b.status === 'cancelled' || b.status === 'expired';
  const steps = [
    { label: 'Réservation enregistrée', done: true },
    { label: 'Paiement transmis', done: ['verifying', 'partially_paid', 'paid', 'refunded'].includes(b.payment_status) || b.status === 'confirmed' },
    { label: 'Paiement validé', done: b.payment_status === 'paid' || b.status === 'confirmed' },
    { label: 'Billets émis', done: b.status === 'confirmed' },
  ];
  return (
    <ol className="grid gap-3 sm:grid-cols-4" aria-label="Avancement de la réservation">
      {steps.map((s) => (
        <li key={s.label} className={cn('flex items-center gap-2 rounded-xl px-3 py-2.5 text-sm', s.done ? 'bg-forest-50 text-forest' : 'bg-white text-muted ring-1 ring-line', closed && !s.done && 'opacity-50')}>
          {s.done ? <CheckCircle2 className="size-4 shrink-0" aria-hidden /> : <Circle className="size-4 shrink-0" aria-hidden />}
          <span className="font-medium">{s.label}</span>
          <span className="sr-only">{s.done ? '(fait)' : '(à venir)'}</span>
        </li>
      ))}
    </ol>
  );
}

function TrackingDetails({ data, reference, token, onChange }: { data: TrackedBooking; reference: string; token: string; onChange: () => void }) {
  const b = data.booking;
  const tz = data.event.timezone;
  const status = STATUS[b.status];
  const awaitingPayment = b.status === 'pending' && b.payment_status !== 'paid';
  const [downloading, setDownloading] = useState(false);
  const [downloadError, setDownloadError] = useState<string | null>(null);

  async function downloadAll() {
    setDownloading(true);
    setDownloadError(null);
    try {
      const docs: TicketDocument[] = [];
      for (const t of data.tickets) {
        const res = await rpc<PublicTicket>('get_ticket_by_token', { p_token: t.token });
        docs.push(publicTicketToDocument(res));
      }
      const { buildTicketsPdf } = await import('@shared/ticket-pdf.ts');
      const bytes = await buildTicketsPdf(docs, { siteUrl: env.siteUrl, title: `Billets ${b.reference}` });
      downloadBytes(bytes, `billets-${b.reference}.pdf`, 'application/pdf');
    } catch (e) {
      setDownloadError(errorMessage(e));
    } finally {
      setDownloading(false);
    }
  }

  return (
    <div className="container-page max-w-4xl py-10 sm:py-14">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <p className="eyebrow text-gold-dark">{data.event.name}</p>
          <h1 className="mt-2 font-mono text-2xl font-bold tracking-wide sm:text-3xl">{b.reference}</h1>
          <p className="mt-1 text-sm text-muted">{b.pass_name} — {b.category_label} · réservée le {formatDate(b.created_at, tz)}</p>
        </div>
        <Badge tone={status.tone} className="px-3 py-1 text-sm">{status.label}</Badge>
      </div>

      <div className="mt-6"><Timeline b={b} /></div>

      {b.status === 'pending' && b.expires_at && (
        <Alert tone="warning" className="mt-6" title={`Paiement attendu avant le ${formatDateTime(b.expires_at, tz)}`}>
          Sans paiement validé dans ce délai, la réservation expire et les places sont libérées.
          {b.payment_status === 'verifying' && ' Votre paiement est en cours de vérification : aucune action n’est nécessaire.'}
        </Alert>
      )}
      {b.category_verification === 'pending' && b.status === 'pending' && (
        <Alert tone="info" className="mt-4" title="Vérification de votre catégorie en cours">
          Un gestionnaire vérifie votre appartenance à l’administration. Vous serez informé(e) par e-mail.
        </Alert>
      )}
      {b.category_verification === 'rejected' && (
        <Alert tone="error" className="mt-4" title="Catégorie non confirmée">Contactez l’organisation pour régulariser votre réservation.</Alert>
      )}
      {b.status === 'waitlisted' && (
        <Alert tone="info" className="mt-6" title="Vous êtes sur liste d’attente">
          Nous vous écrirons dès qu’une place compatible se libère. N’effectuez aucun paiement avant cette confirmation.
        </Alert>
      )}
      {b.status === 'cancelled' && (
        <Alert tone="error" className="mt-6" title="Réservation annulée">{b.cancel_reason || 'Cette réservation a été annulée.'}</Alert>
      )}
      {b.status === 'expired' && (
        <Alert tone="error" className="mt-6" title="Réservation expirée">
          Le délai de paiement est dépassé et les places ont été libérées. Si vous avez payé, contactez l’organisation{data.event.contact_email ? ` : ${data.event.contact_email}` : ''}.
        </Alert>
      )}

      <div className="mt-8 grid gap-6 lg:grid-cols-5">
        <div className="space-y-6 lg:col-span-3">
          {/* Billets */}
          {b.status === 'confirmed' && data.tickets.length > 0 && (
            <section className="card p-6" aria-labelledby="titre-billets">
              <div className="flex flex-wrap items-center justify-between gap-3">
                <h2 id="titre-billets" className="flex items-center gap-2 font-sans text-lg font-semibold"><Ticket className="size-5 text-burgundy" aria-hidden />Vos billets</h2>
                <Button size="sm" variant="secondary" loading={downloading} onClick={() => void downloadAll()} icon={<Download className="size-4" aria-hidden />}>
                  Tout télécharger (PDF)
                </Button>
              </div>
              {downloadError && <Alert tone="error" className="mt-3">{downloadError}</Alert>}
              <ul className="mt-4 divide-y divide-line">
                {data.tickets.map((t) => (
                  <li key={t.reference} className="flex flex-wrap items-center justify-between gap-3 py-3">
                    <div>
                      <p className="font-semibold">{t.participant_name}</p>
                      <p className="text-xs text-muted">{t.reference} · version {t.version}</p>
                    </div>
                    <Link to={`/billet/${encodeURIComponent(t.token)}`}><Button size="sm">Afficher le billet</Button></Link>
                  </li>
                ))}
              </ul>
            </section>
          )}

          {/* Participants */}
          <section className="card p-6" aria-labelledby="titre-participants">
            <h2 id="titre-participants" className="font-sans text-lg font-semibold">Participants</h2>
            <ul className="mt-4 divide-y divide-line">
              {data.participants.map((p) => (
                <li key={p.position} className="py-3">
                  <p className="font-semibold">{p.first_name} {p.last_name} <span className="font-normal text-muted">· {p.category_label}</span></p>
                  {p.placement ? (
                    <p className="mt-1 flex items-center gap-1.5 text-sm text-forest"><MapPin className="size-4" aria-hidden />{placementLabel(p.placement)}</p>
                  ) : b.status !== 'cancelled' && b.status !== 'expired' ? (
                    <p className="mt-1 text-sm text-muted">Placement communiqué après confirmation.</p>
                  ) : null}
                </li>
              ))}
            </ul>
          </section>

          {/* Paiement */}
          {awaitingPayment && (
            <section className="card p-6" aria-labelledby="titre-instructions">
              <h2 id="titre-instructions" className="font-sans text-lg font-semibold">Payer par {b.payment_method_label}</h2>
              <div className="mt-4"><PaymentInstructionsPanel instructions={data.payment_instructions} reference={b.reference} /></div>
            </section>
          )}
          {awaitingPayment && <DeclarePayment reference={reference} token={token} canUpload={data.can_upload_proof} onDone={onChange} />}
        </div>

        <aside className="space-y-6 lg:col-span-2">
          <section className="card p-6" aria-labelledby="titre-montants">
            <h2 id="titre-montants" className="font-sans text-lg font-semibold">Paiement</h2>
            <p className="mt-1 text-sm text-muted">{PAYMENT[b.payment_status]}</p>
            <dl className="mt-4 space-y-2 text-sm">
              <div className="flex justify-between"><dt className="text-muted">Total</dt><dd className="font-semibold">{formatCents(b.total_cents, b.currency)}</dd></div>
              <div className="flex justify-between"><dt className="text-muted">Validé</dt><dd className="font-semibold text-forest">{formatCents(b.amount_paid_cents, b.currency)}</dd></div>
              <div className="flex justify-between border-t border-line pt-2"><dt className="text-muted">Reste à payer</dt><dd className="font-semibold text-burgundy">{formatCents(b.amount_due_cents, b.currency)}</dd></div>
            </dl>
            {data.payments.length > 0 && (
              <ul className="mt-5 space-y-2 border-t border-line pt-4">
                {data.payments.map((p, i) => (
                  <li key={i} className="text-sm">
                    <div className="flex items-center justify-between gap-2">
                      <span>{p.kind === 'refund' ? 'Remboursement' : 'Paiement'} {formatCents(p.amount_cents, b.currency)}</span>
                      <PaymentRecordBadge status={p.status} />
                    </div>
                    {p.rejection_reason && <p className="mt-1 text-xs text-red-800">{p.rejection_reason}</p>}
                  </li>
                ))}
              </ul>
            )}
            {data.proofs.length > 0 && (
              <ul className="mt-4 space-y-2 border-t border-line pt-4">
                {data.proofs.map((p, i) => (
                  <li key={i} className="text-sm">
                    <div className="flex items-center justify-between gap-2">
                      <span className="flex items-center gap-1.5"><FileUp className="size-4 text-muted" aria-hidden />Justificatif du {formatDate(p.uploaded_at, tz)}</span>
                      <Badge tone={p.status === 'accepted' ? 'success' : p.status === 'rejected' ? 'danger' : 'warning'}>
                        {p.status === 'accepted' ? 'Accepté' : p.status === 'rejected' ? 'Refusé' : 'À vérifier'}
                      </Badge>
                    </div>
                    {p.review_note && <p className="mt-1 text-xs text-red-800">{p.review_note}</p>}
                  </li>
                ))}
              </ul>
            )}
          </section>

          <section className="card p-6" aria-labelledby="titre-evenement">
            <h2 id="titre-evenement" className="font-sans text-lg font-semibold">L’événement</h2>
            <ul className="mt-3 space-y-2 text-sm">
              <li className="flex gap-2"><Clock className="size-4 shrink-0 text-burgundy" aria-hidden />{capitalize(formatDateTime(data.event.starts_at, tz)) || 'Date à confirmer'}</li>
              <li className="flex gap-2"><MapPin className="size-4 shrink-0 text-burgundy" aria-hidden />{[data.event.venue_name, data.event.address].filter(Boolean).join(' — ') || 'Lieu à confirmer'}</li>
              {data.event.contact_email && <li className="flex gap-2"><Mail className="size-4 shrink-0 text-burgundy" aria-hidden /><a className="underline" href={`mailto:${data.event.contact_email}`}>{data.event.contact_email}</a></li>}
            </ul>
          </section>
        </aside>
      </div>
    </div>
  );
}

function PaymentRecordBadge({ status }: { status: TrackedBooking['payments'][number]['status'] }) {
  switch (status) {
    case 'validated': return <Badge tone="success" icon={<BadgeCheck className="size-3" aria-hidden />}>Validé</Badge>;
    case 'rejected': return <Badge tone="danger" icon={<XCircle className="size-3" aria-hidden />}>Refusé</Badge>;
    case 'correction_requested': return <Badge tone="warning">Correction demandée</Badge>;
    default: return <Badge tone="info" icon={<Hourglass className="size-3" aria-hidden />}>En vérification</Badge>;
  }
}

function DeclarePayment({ reference, token, canUpload, onDone }: { reference: string; token: string; canUpload: boolean; onDone: () => void }) {
  const [tx, setTx] = useState('');
  const [comment, setComment] = useState('');
  const [file, setFile] = useState<File | null>(null);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<{ tone: 'success' | 'error'; text: string } | null>(null);
  const fileRef = useRef<HTMLInputElement>(null);

  async function submit(e: FormEvent) {
    e.preventDefault();
    setMessage(null);
    if (!file && !tx.trim()) {
      setMessage({ tone: 'error', text: 'Indiquez la référence de votre transaction ou joignez un justificatif.' });
      return;
    }
    setBusy(true);
    try {
      if (file) {
        const fd = new FormData();
        fd.set('reference', reference);
        fd.set('token', token);
        fd.set('file', file);
        if (tx.trim()) fd.set('transaction_reference', tx.trim());
        if (comment.trim()) fd.set('comment', comment.trim());
        await callFunction('submit-payment-proof', fd);
      } else {
        await rpc('declare_payment', { p_reference: reference, p_token: token, p_transaction_reference: tx.trim(), p_comment: comment.trim() || null });
      }
      setMessage({ tone: 'success', text: 'Merci ! Votre paiement sera vérifié par notre équipe. Vous recevrez vos billets après validation.' });
      setTx('');
      setComment('');
      setFile(null);
      if (fileRef.current) fileRef.current.value = '';
      onDone();
    } catch (err) {
      setMessage({ tone: 'error', text: errorMessage(err) });
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="card p-6" aria-labelledby="titre-declarer">
      <h2 id="titre-declarer" className="font-sans text-lg font-semibold">J’ai effectué mon paiement</h2>
      <p className="mt-1 text-sm text-muted">Transmettez la référence de l’opération et, si possible, un justificatif. Le paiement reste à valider par l’équipe.</p>
      <form onSubmit={submit} className="mt-4 space-y-4" noValidate>
        <Field label="Référence de la transaction">
          {(a) => <Input id={a.id} aria-describedby={a.describedBy} value={tx} maxLength={120} onChange={(e) => setTx(e.target.value)} />}
        </Field>
        {canUpload && (
          <Field label="Justificatif" hint="PDF, JPEG, PNG, WebP ou HEIC — 5 Mo maximum.">
            {(a) => (
              <input
                ref={fileRef} id={a.id} aria-describedby={a.describedBy} type="file"
                accept="application/pdf,image/jpeg,image/png,image/webp,image/heic,.heic"
                className="block w-full cursor-pointer text-sm file:mr-3 file:cursor-pointer file:rounded-lg file:border-0 file:bg-burgundy-50 file:px-4 file:py-2.5 file:font-semibold file:text-burgundy"
                onChange={(e) => {
                  const f = e.target.files?.[0] ?? null;
                  if (f && f.size > MAX_PROOF_BYTES) {
                    setMessage({ tone: 'error', text: 'Le fichier dépasse la taille maximale de 5 Mo.' });
                    e.target.value = '';
                    setFile(null);
                    return;
                  }
                  setFile(f);
                }}
              />
            )}
          </Field>
        )}
        <Field label="Commentaire">
          {(a) => <Textarea id={a.id} aria-describedby={a.describedBy} value={comment} maxLength={1000} onChange={(e) => setComment(e.target.value)} />}
        </Field>
        {message && <Alert tone={message.tone}>{message.text}</Alert>}
        <Button type="submit" loading={busy}>Transmettre</Button>
      </form>
    </section>
  );
}

// -------------------------------------------------------------- Billet ------
export function publicTicketToDocument(t: PublicTicket): TicketDocument {
  return {
    token: t.ticket.token,
    reference: t.ticket.reference,
    version: t.ticket.version,
    status: t.ticket.status,
    issued_at: t.ticket.issued_at,
    snapshot: t.ticket.snapshot,
    booking_reference: t.booking.reference,
    event: t.event,
  };
}
