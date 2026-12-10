// Fiche réservation : participants, placement, paiements (validation manuelle),
// justificatifs, billets, e-mails, notes internes et historique.
import { useState, type ReactNode } from 'react';
import { Link, useParams } from 'react-router-dom';
import {
  AlertTriangle, ArrowLeft, Ban, CheckCircle2, Download, Lock, MailPlus, Pencil, RotateCcw,
  Send, ShieldOff, Ticket as TicketIcon, Undo2, XCircle,
} from 'lucide-react';
import { Alert, Badge, Button, DefinitionList, Dialog, Field, Input, Select, Spinner, Textarea } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { env } from '@/lib/env';
import { AppError, errorMessage } from '@/lib/errors';
import { downloadBytes } from '@/lib/download';
import { useAsync } from '@/lib/useAsync';
import { formatCents, formatCompactDateTime } from '@shared/format.ts';
import type { TicketDocument } from '@shared/types.ts';
import { useAdmin } from '../AdminContext';
import { AmountInput, ConfirmDialog, LoadError, Section, StatusBadge, centsToInput, parseEuros } from '../components/common';
import { ProofList, ValidateDialog } from '../components/payment-widgets';
import {
  ASSIGNMENT_STATUS, BOOKING_STATUS, EMAIL_STATUS, METHOD_LABEL, PAYMENT_RECORD_STATUS, PAYMENT_STATUS,
  SOURCE_LABEL, TICKET_STATUS, VERIFICATION_STATUS, auditLabel,
} from '../lib/labels';
import type { BookingDetail, BookingParticipant, PaymentRecord, ProofRecord } from '../lib/types';

type Run = (label: string, fn: () => Promise<unknown>) => Promise<void>;

export default function BookingDetailPage() {
  const { id = '' } = useParams();
  const { can } = useAdmin();
  const toast = useToast();
  const { data: b, error, loading, reload } = useAsync(() => rpc<BookingDetail>('admin_get_booking', { p_booking_id: id }), [id]);
  const [dialog, setDialog] = useState<null | 'cancel' | 'reactivate' | 'extend' | 'attention' | 'anonymize' | 'verify' | 'reject_category' | 'record' | 'refund'>(null);
  const [busy, setBusy] = useState<string | null>(null);

  const run: Run = async (label, fn) => {
    setBusy(label);
    try {
      await fn();
      toast.success(label);
      await reload();
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setBusy(null);
    }
  };

  if (error && !b) return <LoadError error={error} onRetry={reload} />;
  if (!b) return <Spinner />;

  const active = b.status === 'pending' || b.status === 'confirmed' || b.status === 'waitlisted';
  const due = Math.max(0, b.total_cents - (b.amount_paid_cents - b.amount_refunded_cents));
  const hasTickets = b.tickets_active > 0;
  const anonymized = Boolean(b.anonymized_at);

  const downloadTickets = async () => {
    setBusy('pdf');
    try {
      const docs = await rpc<TicketDocument[]>('admin_get_ticket_documents', { p_booking_id: b.id });
      if (!docs.length) throw new Error('Aucun billet actif.');
      const { buildTicketsPdf } = await import('@shared/ticket-pdf.ts');
      const bytes = await buildTicketsPdf(docs, { siteUrl: env.siteUrl, title: `Billets ${b.reference}` });
      downloadBytes(bytes, `billets-${b.reference}.pdf`, 'application/pdf');
    } catch (e) {
      toast.error(e instanceof Error && e.message === 'Aucun billet actif.' ? e.message : errorMessage(e));
    } finally {
      setBusy(null);
    }
  };

  return (
    <div className="space-y-6">
      <Link to="/admin/reservations" className="inline-flex items-center gap-1.5 text-sm font-medium text-burgundy hover:underline">
        <ArrowLeft className="size-4" aria-hidden /> Retour aux réservations
      </Link>

      <div className="flex flex-col gap-4 lg:flex-row lg:items-start lg:justify-between">
        <div>
          <p className="text-xs font-semibold tracking-wider text-muted uppercase">Réservation</p>
          <h1 className="font-mono text-2xl font-bold text-night sm:text-3xl">{b.reference}</h1>
          <div className="mt-2 flex flex-wrap gap-2">
            <StatusBadge map={BOOKING_STATUS} value={b.status} />
            <StatusBadge map={PAYMENT_STATUS} value={b.payment_status} />
            {b.category_verification !== 'not_required' && <StatusBadge map={VERIFICATION_STATUS} value={b.category_verification} />}
            {b.is_demo && <Badge tone="gold">Démo</Badge>}
            {anonymized && <Badge tone="neutral">Anonymisée</Badge>}
          </div>
        </div>
        <div className="flex flex-wrap gap-2">
          {can('tickets.read') && hasTickets && (
            <Button size="sm" variant="secondary" loading={busy === 'pdf'} onClick={downloadTickets} icon={<Download className="size-4" aria-hidden />}>Billets PDF</Button>
          )}
          {can('tickets.issue') && b.status === 'confirmed' && !hasTickets && (
            <Button size="sm" loading={busy === 'Billets émis.'} onClick={() => run('Billets émis.', () => rpc('admin_issue_tickets', { p_booking_id: b.id }))}
              icon={<TicketIcon className="size-4" aria-hidden />}>Émettre les billets</Button>
          )}
          {can('tickets.issue') && b.status === 'confirmed' && hasTickets && (
            <Button size="sm" variant="secondary" loading={busy === 'Billets renvoyés par e-mail.'}
              onClick={() => run('Billets renvoyés par e-mail.', () => rpc('admin_resend_tickets', { p_booking_id: b.id }))}
              icon={<Send className="size-4" aria-hidden />}>Renvoyer les billets</Button>
          )}
          {can('bookings.write') && b.status === 'pending' && (
            <Button size="sm" variant="secondary" onClick={() => setDialog('extend')}>Prolonger l’échéance</Button>
          )}
          {can('bookings.write') && !anonymized && (
            <Button size="sm" variant="secondary" onClick={() => setDialog('attention')} icon={<AlertTriangle className="size-4" aria-hidden />}>
              {b.needs_attention ? 'Intervention traitée' : 'Signaler'}
            </Button>
          )}
          {can('bookings.write') && (b.status === 'cancelled' || b.status === 'expired') && !anonymized && (
            <Button size="sm" variant="secondary" onClick={() => setDialog('reactivate')} icon={<RotateCcw className="size-4" aria-hidden />}>Réactiver</Button>
          )}
          {can('bookings.write') && active && (
            <Button size="sm" variant="danger" onClick={() => setDialog('cancel')} icon={<Ban className="size-4" aria-hidden />}>Annuler</Button>
          )}
        </div>
      </div>

      {b.needs_attention && (
        <Alert tone="warning" title="Intervention nécessaire">{b.attention_reason ?? 'Cette réservation doit être vérifiée.'}</Alert>
      )}
      {b.category_verification === 'pending' && can('bookings.write') && (
        <Alert tone="info" title="Appartenance à l’administration à vérifier"
          action={<div className="flex flex-wrap gap-2">
            <Button size="sm" variant="success" onClick={() => setDialog('verify')} icon={<CheckCircle2 className="size-4" aria-hidden />}>Confirmer l’appartenance</Button>
            <Button size="sm" variant="secondary" onClick={() => setDialog('reject_category')} icon={<XCircle className="size-4" aria-hidden />}>Refuser</Button>
          </div>}>
          La réservation ne sera confirmée qu’après cette vérification (en plus du paiement).
        </Alert>
      )}

      <div className="grid gap-6 xl:grid-cols-[1fr_380px]">
        <div className="space-y-6">
          <Section title="Résumé">
            <DefinitionList items={[
              ['Pass', `${b.pass_name} — ${b.category_label}`],
              ['Montant', <span key="m" className="tabular-nums">{formatCents(b.total_cents)} · payé {formatCents(b.amount_paid_cents)}{b.amount_refunded_cents > 0 && ` · remboursé ${formatCents(b.amount_refunded_cents)}`}{due > 0 && active && <strong className="text-burgundy"> · reste {formatCents(due)}</strong>}</span>],
              ['Moyen de paiement', METHOD_LABEL[b.payment_method] ?? b.payment_method],
              ['Créée le', `${formatCompactDateTime(b.created_at)} (${SOURCE_LABEL[b.source] ?? b.source})`],
              ...(b.status === 'pending' && b.expires_at ? [['Échéance de paiement', formatCompactDateTime(b.expires_at)] as [ReactNode, ReactNode]] : []),
              ...(b.confirmed_at ? [['Confirmée le', formatCompactDateTime(b.confirmed_at)] as [ReactNode, ReactNode]] : []),
              ...(b.cancelled_at ? [['Annulée le', `${formatCompactDateTime(b.cancelled_at)} — ${b.cancel_reason ?? ''}`] as [ReactNode, ReactNode]] : []),
              ...(b.waitlist ? [['Liste d’attente', `${b.waitlist.status === 'waiting' ? `Position ${b.waitlist.position}` : b.waitlist.status}`] as [ReactNode, ReactNode]] : []),
              ['Placement', b.placement ?? 'Non placé'],
              ['Consentement', b.consent_accepted_at ? `${formatCompactDateTime(b.consent_accepted_at)} (version ${b.consent_version ?? '—'})` : 'Non recueilli (saisie équipe)'],
              ...(b.user_comment ? [['Commentaire du participant', <span key="c" className="whitespace-pre-line">{b.user_comment}</span>] as [ReactNode, ReactNode]] : []),
            ]} />
          </Section>

          <Section title={`Participants (${b.participants.length})`}>
            <div className="space-y-4">
              {b.participants.map((p) => <ParticipantCard key={p.id} p={p} booking={b} run={run} />)}
            </div>
          </Section>

          {b.payments && (
            <Section title="Paiements"
              actions={<>
                {can('payments.validate') && active && due > 0 && <Button size="sm" onClick={() => setDialog('record')}>Enregistrer un paiement</Button>}
                {can('payments.refund') && b.amount_paid_cents - b.amount_refunded_cents > 0 && <Button size="sm" variant="secondary" onClick={() => setDialog('refund')} icon={<Undo2 className="size-4" aria-hidden />}>Remboursement</Button>}
              </>}>
              {b.payments.length === 0 ? <p className="text-sm text-muted">Aucun paiement déclaré ni enregistré.</p> : (
                <ul className="space-y-3">
                  {b.payments.map((pay) => <PaymentItem key={pay.id} pay={pay} due={due} onDone={reload} proofs={(b.proofs ?? []).filter((pr) => pr.payment_id === pay.id)} />)}
                </ul>
              )}
              {(b.proofs ?? []).some((pr) => !pr.payment_id) && (
                <div className="mt-4">
                  <h3 className="mb-2 text-sm font-semibold">Justificatifs non rattachés</h3>
                  <ProofList proofs={(b.proofs ?? []).filter((pr) => !pr.payment_id)} onDone={reload} />
                </div>
              )}
            </Section>
          )}

          {b.history && <Section title="Historique">
            {b.history.length === 0 ? <p className="text-sm text-muted">Aucun événement.</p> : (
              <ol className="relative space-y-3 border-l border-line pl-5">
                {b.history.map((h, i) => (
                  <li key={i} className="text-sm">
                    <span className="absolute -left-[5px] mt-1.5 size-2.5 rounded-full bg-gold" aria-hidden />
                    <p className="font-medium text-night">{auditLabel(h.action)}</p>
                    <p className="text-xs text-muted">{formatCompactDateTime(h.created_at)} · {h.actor}</p>
                    {historyDetail(h.details) && <p className="mt-0.5 text-xs text-night/80">{historyDetail(h.details)}</p>}
                  </li>
                ))}
              </ol>
            )}
          </Section>}
        </div>

        <div className="space-y-6">
          <NotesPanel booking={b} onDone={reload} />
          {b.emails && <Section title="E-mails">
            {b.emails.length === 0 ? <p className="text-sm text-muted">Aucun e-mail.</p> : (
              <ul className="space-y-2 text-sm">
                {b.emails.map((m) => (
                  <li key={m.id} className="rounded-lg border border-line px-3 py-2">
                    <div className="flex items-center justify-between gap-2">
                      <span className="font-medium">{m.template_code}</span>
                      <StatusBadge map={EMAIL_STATUS} value={m.status} />
                    </div>
                    <p className="text-xs text-muted">{m.to_email} · {formatCompactDateTime(m.sent_at ?? m.created_at)}{m.attempts > 1 && ` · ${m.attempts} tentatives`}</p>
                    {m.last_error && m.status !== 'sent' && <p className="mt-1 text-xs text-red-700">{m.last_error}</p>}
                  </li>
                ))}
              </ul>
            )}
            {can('communications.send') && (
              <Link to={`/admin/communications?onglet=envoyer&booking=${b.id}&ref=${b.reference}`} className="mt-3 inline-flex items-center gap-1.5 text-sm font-medium text-burgundy hover:underline">
                <MailPlus className="size-4" aria-hidden /> Envoyer un e-mail
              </Link>
            )}
          </Section>}
          {can('data.manage') && !anonymized && !active && (
            <Section title="Données personnelles">
              <p className="text-sm text-muted">Anonymiser supprime définitivement les données personnelles de cette réservation (noms, e-mails, téléphones, justificatifs). Les montants restent dans les statistiques.</p>
              <Button className="mt-3" size="sm" variant="danger" icon={<ShieldOff className="size-4" aria-hidden />} onClick={() => setDialog('anonymize')}>Anonymiser</Button>
            </Section>
          )}
        </div>
      </div>

      {/* ------------------------------------------------------- Dialogues */}
      <ConfirmDialog open={dialog === 'cancel'} onClose={() => setDialog(null)} tone="danger" confirmLabel="Annuler la réservation"
        title={`Annuler ${b.reference}`}
        description={`Les places sont libérées immédiatement et les billets révoqués.${b.amount_paid_cents > 0 ? ' Le montant déjà payé devra être remboursé (enregistrez ensuite le remboursement).' : ''}`}
        reason={{ label: 'Motif (communiqué au participant)', required: true }}
        options={[{ key: 'notify', label: 'Informer le participant par e-mail', initial: true }]}
        onConfirm={async ({ reason, options }) => { await rpc('admin_cancel_booking', { p_booking_id: b.id, p_reason: reason, p_notify: options.notify }); toast.success('Réservation annulée.'); await reload(); }} />
      <ConfirmDialog open={dialog === 'reactivate'} onClose={() => setDialog(null)} confirmLabel="Réactiver"
        title={`Réactiver ${b.reference}`}
        description="La réservation repasse en attente de paiement et de nouvelles places compatibles lui sont attribuées automatiquement, si la capacité le permet."
        onConfirm={async () => { await rpc('admin_reactivate_booking', { p_booking_id: b.id }); toast.success('Réservation réactivée.'); await reload(); }} />
      <ExtendDialog open={dialog === 'extend'} onClose={() => setDialog(null)} booking={b} onDone={reload} />
      <ConfirmDialog open={dialog === 'attention'} onClose={() => setDialog(null)}
        title={b.needs_attention ? 'Marquer comme traitée' : 'Signaler une intervention nécessaire'}
        reason={b.needs_attention ? undefined : { label: 'Raison', required: true }}
        confirmLabel={b.needs_attention ? 'Marquer comme traitée' : 'Signaler'}
        onConfirm={async ({ reason }) => {
          await rpc('admin_update_booking', { p_booking_id: b.id, p_data: { needs_attention: !b.needs_attention, attention_reason: reason || null } });
          await reload();
        }} />
      <ConfirmDialog open={dialog === 'verify'} onClose={() => setDialog(null)} tone="success" confirmLabel="Confirmer"
        title="Confirmer l’appartenance à l’administration" reason={{ label: 'Note interne (facultative)' }}
        onConfirm={async ({ reason }) => { await rpc('admin_verify_category', { p_booking_id: b.id, p_verified: true, p_note: reason || null }); toast.success('Catégorie vérifiée.'); await reload(); }} />
      <ConfirmDialog open={dialog === 'reject_category'} onClose={() => setDialog(null)} tone="danger" confirmLabel="Refuser"
        title="Refuser la catégorie Administration"
        description="La réservation est signalée pour intervention : contactez le participant pour l’orienter vers le bon tarif ou annuler."
        reason={{ label: 'Motif', required: true }}
        onConfirm={async ({ reason }) => { await rpc('admin_verify_category', { p_booking_id: b.id, p_verified: false, p_note: reason }); await reload(); }} />
      <ConfirmDialog open={dialog === 'anonymize'} onClose={() => setDialog(null)} tone="danger" confirmLabel="Anonymiser définitivement"
        title="Anonymiser la réservation" description="Action irréversible."
        reason={{ label: 'Motif (ex. demande d’effacement RGPD)', required: true }}
        onConfirm={async ({ reason }) => { await rpc('admin_anonymize_booking', { p_booking_id: b.id, p_reason: reason }); toast.success('Données anonymisées.'); await reload(); }} />
      <MoneyDialog open={dialog === 'record'} onClose={() => setDialog(null)} kind="payment" booking={b} initialCents={due} onDone={reload} />
      <MoneyDialog open={dialog === 'refund'} onClose={() => setDialog(null)} kind="refund" booking={b}
        initialCents={b.amount_paid_cents - b.amount_refunded_cents} onDone={reload} />
      {loading && <span className="sr-only" role="status">Mise à jour…</span>}
    </div>
  );
}

function historyDetail(d: Record<string, unknown> | null): string | null {
  if (!d) return null;
  const parts: string[] = [];
  if (typeof d.reason === 'string') parts.push(`Motif : ${d.reason}`);
  if (typeof d.amount_cents === 'number') parts.push(formatCents(d.amount_cents));
  if (typeof d.note === 'string' && d.note) parts.push(d.note);
  if (typeof d.to_seat_code === 'string') parts.push(`→ ${d.to_seat_code}`);
  return parts.length ? parts.join(' · ') : null;
}

// ----------------------------------------------------------- Participant --
function ParticipantCard({ p, booking, run }: { p: BookingParticipant; booking: BookingDetail; run: Run }) {
  const { can } = useAdmin();
  const [editing, setEditing] = useState(false);
  const [revoking, setRevoking] = useState(false);
  const a = p.assignment;
  return (
    <article className="rounded-xl border border-line p-4">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <p className="text-xs font-semibold text-muted uppercase">Participant {p.position}</p>
          <h3 className="text-lg font-semibold text-night">{p.first_name} {p.last_name}</h3>
          <p className="text-sm text-muted">{p.category_label}{p.class_name ? ` · ${p.class_name}` : ''}{p.job_title ? ` · ${p.job_title}` : ''}{p.institution ? ` · ${p.institution}` : ''}{p.campus ? ` (${p.campus})` : ''}</p>
          {(p.email || p.phone) && <p className="text-sm">{[p.email, p.phone].filter(Boolean).join(' · ')}</p>}
        </div>
        {can('participants.write') && !booking.anonymized_at && (
          <Button size="sm" variant="ghost" icon={<Pencil className="size-4" aria-hidden />} onClick={() => setEditing(true)}>Modifier</Button>
        )}
      </div>
      <div className="mt-3 grid gap-3 sm:grid-cols-3">
        <div className="rounded-lg bg-ivory px-3 py-2">
          <p className="text-xs text-muted">Placement</p>
          {a ? (
            <>
              <p className="font-mono text-sm font-semibold">{a.seat_code}</p>
              <p className="text-xs text-muted">{a.room_name} · {a.table_label} · place {a.seat_number}</p>
              <div className="mt-1 flex flex-wrap gap-1">
                <StatusBadge map={ASSIGNMENT_STATUS} value={a.status} />
                {a.locked && <Badge tone="neutral" icon={<Lock className="size-3" aria-hidden />}>Verrouillé</Badge>}
              </div>
              {can('placement.read') && <Link to={`/admin/placement?salle=${a.room_id}&siege=${a.seat_id}`} className="mt-1 inline-block text-xs font-medium text-burgundy hover:underline">Voir sur le plan</Link>}
            </>
          ) : <p className="text-sm">Non placé</p>}
        </div>
        <div className="rounded-lg bg-ivory px-3 py-2">
          <p className="text-xs text-muted">Billet</p>
          {p.ticket ? (
            <>
              <p className="font-mono text-sm font-semibold">{p.ticket.reference}</p>
              <div className="mt-1 flex flex-wrap items-center gap-1">
                <StatusBadge map={TICKET_STATUS} value={p.ticket.status} />
                {p.ticket.version > 1 && <span className="text-xs text-muted">v{p.ticket.version}</span>}
              </div>
              {can('tickets.issue') && p.ticket.status === 'active' && (
                <button type="button" className="mt-1 cursor-pointer text-xs font-medium text-red-700 hover:underline" onClick={() => setRevoking(true)}>Révoquer / réémettre</button>
              )}
            </>
          ) : <p className="text-sm">Pas encore émis</p>}
        </div>
        <div className="rounded-lg bg-ivory px-3 py-2">
          <p className="text-xs text-muted">Entrée</p>
          {p.checkin ? (
            <><Badge tone="success">Présent</Badge><p className="mt-1 text-xs text-muted">{formatCompactDateTime(p.checkin.checked_in_at)} ({p.checkin.method === 'scan' ? 'scan' : 'manuelle'})</p></>
          ) : <p className="text-sm">Non enregistrée</p>}
        </div>
      </div>
      {editing && <EditParticipantDialog p={p} onClose={() => setEditing(false)} onSaved={() => run('Participant mis à jour.', async () => undefined)} />}
      <ConfirmDialog open={revoking} onClose={() => setRevoking(false)} tone="danger" confirmLabel="Révoquer"
        title={`Révoquer le billet ${p.ticket?.reference ?? ''}`}
        description="Le QR code révoqué sera refusé à l’entrée. Un nouveau billet peut être émis immédiatement (nouveau QR code)."
        reason={{ label: 'Motif', required: true }}
        options={[{ key: 'reissue', label: 'Émettre un nouveau billet et l’envoyer par e-mail', initial: true }]}
        onConfirm={async ({ reason, options }) => {
          await run(options.reissue ? 'Billet révoqué et réémis.' : 'Billet révoqué.',
            () => rpc('admin_revoke_ticket', { p_ticket_id: p.ticket!.id, p_reason: reason, p_reissue: options.reissue }));
        }} />
    </article>
  );
}

function EditParticipantDialog({ p, onClose, onSaved }: { p: BookingParticipant; onClose: () => void; onSaved: () => void }) {
  const [v, setV] = useState({
    first_name: p.first_name, last_name: p.last_name, email: p.email ?? '', phone: p.phone ?? '',
    institution: p.institution ?? '', campus: p.campus ?? '', class_name: p.class_name ?? '', job_title: p.job_title ?? '',
  });
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const fields: Array<[keyof typeof v, string, boolean]> = [
    ['first_name', 'Prénom', true], ['last_name', 'Nom', true], ['email', 'E-mail', p.position === 1], ['phone', 'Téléphone', p.position === 1],
    ['institution', 'Établissement', p.position === 1], ['campus', 'Campus', false],
    ...(p.category_code === 'student' ? [['class_name', 'Classe ou formation', p.position === 1] as [keyof typeof v, string, boolean]] : []),
    ...(p.category_code === 'staff' ? [['job_title', 'Fonction ou service', p.position === 1] as [keyof typeof v, string, boolean]] : []),
  ];
  const save = async () => {
    setSaving(true);
    setError(null);
    try {
      await rpc('admin_update_participant', {
        p_participant_id: p.id,
        p_data: Object.fromEntries(Object.entries(v).map(([k, x]) => [k, x.trim() || null])),
      });
      onSaved();
      onClose();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setSaving(false);
    }
  };
  return (
    <Dialog open onClose={onClose} title={`Modifier ${p.first_name} ${p.last_name}`} size="lg"
      description="Les billets déjà émis affichent le nom au moment de l’émission : réémettez le billet si le nom change."
      footer={<><Button variant="secondary" onClick={onClose}>Annuler</Button><Button onClick={save} loading={saving}>Enregistrer</Button></>}>
      <div className="grid gap-4 sm:grid-cols-2">
        {fields.map(([k, label, req]) => (
          <Field key={k} label={label} required={req}>
            {({ id }) => <Input id={id} value={v[k]} onChange={(e) => setV((s) => ({ ...s, [k]: e.target.value }))} />}
          </Field>
        ))}
      </div>
      {error && <Alert tone="error" className="mt-4">{error}</Alert>}
    </Dialog>
  );
}

// -------------------------------------------------------------- Paiements --
function PaymentItem({ pay, due, proofs, onDone }: { pay: PaymentRecord; due: number; proofs: ProofRecord[]; onDone: () => Promise<void> }) {
  const { can } = useAdmin();
  const toast = useToast();
  const [validating, setValidating] = useState(false);
  const [rejecting, setRejecting] = useState(false);
  return (
    <li className="rounded-xl border border-line p-4">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <p className="font-semibold text-night">
            {pay.kind === 'refund' ? 'Remboursement' : 'Paiement'} · {formatCents(pay.amount_cents)} · {METHOD_LABEL[pay.method]}
          </p>
          <p className="text-xs text-muted">
            Déclaré le {formatCompactDateTime(pay.declared_at)}
            {pay.validated_at && ` · validé le ${formatCompactDateTime(pay.validated_at)}`}
            {pay.validated_by_name && ` par ${pay.validated_by_name}`}
          </p>
          {pay.transaction_reference && <p className="mt-1 text-sm">Référence : <span className="font-mono">{pay.transaction_reference}</span></p>}
          {pay.payer_comment && <p className="mt-1 text-sm text-night/80">« {pay.payer_comment} »</p>}
          {pay.internal_note && <p className="mt-1 text-xs text-muted">Note : {pay.internal_note}</p>}
          {pay.rejection_reason && <p className="mt-1 text-sm text-red-700">Motif du refus : {pay.rejection_reason}</p>}
        </div>
        <StatusBadge map={PAYMENT_RECORD_STATUS} value={pay.status} />
      </div>
      {proofs.length > 0 && <div className="mt-3"><ProofList proofs={proofs} onDone={onDone} /></div>}
      {pay.status === 'declared' && can('payments.validate') && (
        <div className="mt-3 flex flex-wrap gap-2">
          <Button size="sm" variant="success" icon={<CheckCircle2 className="size-4" aria-hidden />} onClick={() => setValidating(true)}>Valider</Button>
          <Button size="sm" variant="secondary" icon={<XCircle className="size-4" aria-hidden />} onClick={() => setRejecting(true)}>Refuser / demander une correction</Button>
        </div>
      )}
      <ValidateDialog open={validating} onClose={() => setValidating(false)} pay={pay} due={due} onDone={onDone} />
      <ConfirmDialog open={rejecting} onClose={() => setRejecting(false)} tone="danger" confirmLabel="Refuser le paiement"
        title="Refuser ce paiement" description="Le participant est informé par e-mail avec le motif indiqué."
        reason={{ label: 'Motif (communiqué au participant)', required: true, placeholder: 'Ex. : montant reçu incorrect, paiement introuvable…' }}
        options={[{ key: 'correction', label: 'Demander une correction (le participant peut déclarer un nouveau paiement)', initial: true }]}
        onConfirm={async ({ reason, options }) => {
          await rpc('admin_reject_payment', { p_payment_id: pay.id, p_reason: reason, p_request_correction: options.correction });
          toast.success('Paiement refusé.');
          await onDone();
        }} />
    </li>
  );
}

function MoneyDialog({ open, onClose, kind, booking, initialCents, onDone }: {
  open: boolean; onClose: () => void; kind: 'payment' | 'refund'; booking: BookingDetail; initialCents: number; onDone: () => Promise<void>;
}) {
  const toast = useToast();
  const [amount, setAmount] = useState(centsToInput(initialCents));
  const [method, setMethod] = useState<string>(booking.payment_method);
  const [tx, setTx] = useState('');
  const cents = parseEuros(amount);
  return (
    <ConfirmDialog open={open} onClose={onClose} tone={kind === 'refund' ? 'danger' : 'success'}
      confirmLabel={kind === 'refund' ? 'Enregistrer le remboursement' : 'Enregistrer le paiement'}
      title={kind === 'refund' ? 'Enregistrer un remboursement' : 'Enregistrer un paiement reçu'}
      description={kind === 'refund'
        ? 'Enregistrez le remboursement une fois effectué (aucun remboursement automatique n’est déclenché).'
        : 'Pour un paiement reçu directement par l’équipe (espèces au guichet, virement constaté). Il est validé immédiatement.'}
      reason={{ label: kind === 'refund' ? 'Motif / note' : 'Note interne (facultative)', required: kind === 'refund' }}
      onConfirm={async ({ reason }) => {
        if (cents === null || cents <= 0) throw new AppError('INVALID_INPUT', 'Montant invalide.');
        if (kind === 'refund') {
          await rpc('admin_record_refund', { p_booking_id: booking.id, p_amount_cents: cents, p_method: method, p_note: reason });
          toast.success('Remboursement enregistré.');
        } else {
          await rpc('admin_record_payment', { p_booking_id: booking.id, p_amount_cents: cents, p_method: method, p_transaction_reference: tx || null, p_note: reason || null });
          toast.success('Paiement enregistré.');
        }
        await onDone();
      }}>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Montant" required error={cents === null ? 'Montant invalide.' : undefined}>
          {({ id, invalid }) => <AmountInput id={id} value={amount} onChange={setAmount} invalid={invalid} />}
        </Field>
        <Field label="Moyen" required>
          {({ id }) => (
            <Select id={id} value={method} onChange={(e) => setMethod(e.target.value)}>
              {Object.entries(METHOD_LABEL).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
            </Select>
          )}
        </Field>
        {kind === 'payment' && (
          <Field label="Référence de transaction" className="sm:col-span-2">
            {({ id }) => <Input id={id} value={tx} onChange={(e) => setTx(e.target.value)} />}
          </Field>
        )}
      </div>
    </ConfirmDialog>
  );
}

// ----------------------------------------------------------------- Notes --
function NotesPanel({ booking, onDone }: { booking: BookingDetail; onDone: () => Promise<void> }) {
  const { can } = useAdmin();
  const [text, setText] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const add = async () => {
    if (text.trim().length < 2) return;
    setSaving(true);
    setError(null);
    try {
      await rpc('admin_add_note', { p_booking_id: booking.id, p_body: text.trim() });
      setText('');
      await onDone();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setSaving(false);
    }
  };
  return (
    <Section title="Notes internes" description="Visibles uniquement par l’équipe.">
      {can('bookings.write') && (
        <div className="mb-4 space-y-2">
          <label htmlFor="new-note" className="sr-only">Nouvelle note</label>
          <Textarea id="new-note" rows={3} value={text} onChange={(e) => setText(e.target.value)} placeholder="Ajouter une note…" maxLength={2000} />
          {error && <Alert tone="error">{error}</Alert>}
          <Button size="sm" onClick={add} loading={saving} disabled={text.trim().length < 2}>Ajouter la note</Button>
        </div>
      )}
      {booking.notes.length === 0 ? <p className="text-sm text-muted">Aucune note.</p> : (
        <ul className="space-y-3">
          {booking.notes.map((n) => (
            <li key={n.id} className="rounded-lg bg-ivory px-3 py-2 text-sm">
              <p className="whitespace-pre-line text-night">{n.body}</p>
              <p className="mt-1 text-xs text-muted">{n.author_name ?? 'Équipe'} · {formatCompactDateTime(n.created_at)}</p>
            </li>
          ))}
        </ul>
      )}
    </Section>
  );
}

function ExtendDialog({ open, onClose, booking, onDone }: { open: boolean; onClose: () => void; booking: BookingDetail; onDone: () => Promise<void> }) {
  const toast = useToast();
  const toLocal = (iso: string | null) => {
    const d = iso ? new Date(iso) : new Date(Date.now() + 48 * 3600_000);
    const p = (n: number) => String(n).padStart(2, '0');
    return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`;
  };
  const [value, setValue] = useState(toLocal(booking.expires_at));
  return (
    <ConfirmDialog open={open} onClose={onClose} title="Prolonger l’échéance de paiement" confirmLabel="Enregistrer"
      description="Les places restent réservées jusqu’à la nouvelle échéance."
      onConfirm={async () => {
        const d = new Date(value);
        if (Number.isNaN(d.getTime()) || d.getTime() <= Date.now()) throw new AppError('INVALID_INPUT', 'Choisissez une date future.');
        await rpc('admin_update_booking', { p_booking_id: booking.id, p_data: { expires_at: d.toISOString() } });
        toast.success('Échéance mise à jour.');
        await onDone();
      }}>
      <Field label="Nouvelle échéance" required>
        {({ id }) => <Input id={id} type="datetime-local" value={value} onChange={(e) => setValue(e.target.value)} />}
      </Field>
    </ConfirmDialog>
  );
}
