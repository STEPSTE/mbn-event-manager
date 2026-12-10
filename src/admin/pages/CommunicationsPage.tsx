// Communications : modèles d'e-mails (édition + aperçu), envoi manuel ciblé ou
// groupé, suivi de la file d'envoi (relance, annulation, traitement immédiat).
// L'aperçu utilise exactement le même moteur de rendu que l'envoi réel.
import { useEffect, useMemo, useRef, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { Eye, Mail, Play, RefreshCw, RotateCcw, Save, Send, XCircle } from 'lucide-react';
import { EMAIL_BLOCKS, EMAIL_VARIABLES, renderEmail, unknownPlaceholders } from '@shared/email-render.ts';
import type { EmailContext } from '@shared/types.ts';
import { Alert, Badge, Button, Checkbox, EmptyState, Field, Input, Select, Spinner, Textarea } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { callFunction, rpc } from '@/lib/api';
import { env } from '@/lib/env';
import { errorMessage } from '@/lib/errors';
import { useAsync } from '@/lib/useAsync';
import { cn } from '@/lib/cn';
import { useAdmin } from '../AdminContext';
import {
  ConfirmDialog, DataTable, FilterSelect, LoadError, PageHeader, Pagination, SearchInput, StatusBadge, optionsFrom, type Column,
} from '../components/common';
import { compact, useRooms, useSearchField, useUrlFilters } from '../lib/hooks';
import { BOOKING_STATUS, EMAIL_STATUS, PAYMENT_STATUS } from '../lib/labels';
import type { BookingRow, EmailJobRow, EmailTemplateRow } from '../lib/types';

type Tab = 'envoyer' | 'modeles' | 'file';
const fmt = (iso?: string | null) => (iso ? new Date(iso).toLocaleString('fr-FR', { dateStyle: 'short', timeStyle: 'short' }) : '—');

export default function CommunicationsPage() {
  const { can } = useAdmin();
  const [params, setParams] = useSearchParams();
  const tabs = ([
    can('communications.send') && ['envoyer', 'Envoyer'],
    can('communications.templates') && ['modeles', 'Modèles'],
    can('communications.send') && ['file', 'File d’envoi'],
  ].filter(Boolean) as Array<[Tab, string]>);
  const requested = params.get('onglet') as Tab | null;
  const tab: Tab = tabs.some(([k]) => k === requested) ? requested! : tabs[0]?.[0] ?? 'modeles';
  const setTab = (t: Tab) => setParams((p) => { const n = new URLSearchParams(); n.set('onglet', t); if (t === 'envoyer') { for (const k of ['booking', 'ref']) if (p.get(k)) n.set(k, p.get(k)!); } return n; });

  return (
    <div className="space-y-5">
      <PageHeader title="E-mails" description="Modèles transactionnels, envois manuels et suivi de la file d’envoi (nouvelle tentative automatique en cas d’échec)." />
      <div className="flex gap-1 border-b border-line" role="tablist" aria-label="Sections">
        {tabs.map(([k, l]) => (
          <button key={k} type="button" role="tab" aria-selected={tab === k} onClick={() => setTab(k)}
            className={cn('-mb-px border-b-2 px-4 py-2.5 text-sm font-semibold', tab === k ? 'border-burgundy text-burgundy' : 'border-transparent text-muted hover:text-night')}>
            {l}
          </button>
        ))}
      </div>
      {tab === 'envoyer' && <SendTab />}
      {tab === 'modeles' && <TemplatesTab />}
      {tab === 'file' && <QueueTab />}
    </div>
  );
}

// ---------------------------------------------------------------------------
// Aperçu

function EmailPreview({ template, payload, bookingId }: {
  template: Pick<EmailTemplateRow, 'subject' | 'body_html' | 'attach_tickets' | 'is_active'>; payload?: Record<string, unknown>; bookingId?: string | null;
}) {
  const { eventId } = useAdmin();
  const ctx = useAsync(() => rpc<EmailContext>('admin_email_preview_context', { p_event_id: eventId, p_booking_id: bookingId || null }), [eventId, bookingId]);
  const rendered = useMemo(() => {
    if (!ctx.data) return null;
    try {
      return renderEmail({
        ...ctx.data,
        template: { ...template, is_active: true },
        job: { id: 'apercu', template_code: 'apercu', to_email: ctx.data.booking ? 'destinataire' : '', payload: payload ?? {} },
      }, { siteUrl: env.siteUrl });
    } catch (e) {
      return { error: errorMessage(e) };
    }
  }, [ctx.data, template, payload]);
  if (ctx.error) return <LoadError error={ctx.error} onRetry={ctx.reload} />;
  if (!rendered) return <Spinner label="Préparation de l’aperçu…" />;
  if ('error' in rendered) return <Alert tone="error">{rendered.error}</Alert>;
  return (
    <div className="space-y-2">
      <p className="text-sm"><span className="text-muted">Objet :</span> <strong>{rendered.subject || '—'}</strong></p>
      {ctx.data?.booking && <p className="text-xs text-muted">Données de la réservation {ctx.data.booking.reference} (aperçu, aucun envoi).</p>}
      <iframe title="Aperçu de l’e-mail" sandbox="" srcDoc={rendered.html} className="h-[560px] w-full rounded-xl border border-line bg-white" />
    </div>
  );
}

// ---------------------------------------------------------------------------
// Modèles

function TemplatesTab() {
  const { eventId, can } = useAdmin();
  const toast = useToast();
  const list = useAsync(() => rpc<EmailTemplateRow[]>('admin_list_email_templates', { p_event_id: eventId }), [eventId]);
  const [selId, setSelId] = useState<string | null>(null);
  const [draft, setDraft] = useState<EmailTemplateRow | null>(null);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const bodyRef = useRef<HTMLTextAreaElement>(null);
  const canEdit = can('communications.templates');

  const current = list.data?.find((t) => t.id === selId) ?? list.data?.[0] ?? null;
  useEffect(() => { if (current) { setDraft({ ...current }); setError(null); } }, [current]);
  const dirty = draft && current && (draft.subject !== current.subject || draft.body_html !== current.body_html
    || draft.is_active !== current.is_active || draft.attach_tickets !== current.attach_tickets);
  const unknown = draft ? unknownPlaceholders(`${draft.subject}\n${draft.body_html}`) : [];

  const insert = (token: string) => {
    const el = bodyRef.current;
    if (!el || !draft) return;
    const { selectionStart: a, selectionEnd: b } = el;
    const body = draft.body_html.slice(0, a) + token + draft.body_html.slice(b);
    setDraft({ ...draft, body_html: body });
    requestAnimationFrame(() => { el.focus(); el.setSelectionRange(a + token.length, a + token.length); });
  };

  const save = async () => {
    if (!draft) return;
    setSaving(true);
    setError(null);
    try {
      await rpc('admin_update_email_template', { p_template_id: draft.id, p_data: {
        subject: draft.subject, body_html: draft.body_html, is_active: draft.is_active, attach_tickets: draft.attach_tickets,
      } });
      toast.success('Modèle enregistré.');
      await list.reload();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setSaving(false);
    }
  };

  if (list.error) return <LoadError error={list.error} onRetry={list.reload} />;
  if (!list.data || !draft) return <Spinner />;
  return (
    <div className="grid gap-5 xl:grid-cols-[260px_1fr]">
      <nav aria-label="Modèles d’e-mails" className="rounded-2xl border border-line bg-white p-2 shadow-sm">
        <ul className="space-y-0.5">
          {list.data.map((t) => (
            <li key={t.id}>
              <button type="button" onClick={() => setSelId(t.id)} aria-current={t.id === draft.id ? 'true' : undefined}
                className={cn('flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm', t.id === draft.id ? 'bg-burgundy-50 font-semibold text-burgundy' : 'hover:bg-ivory')}>
                <span className="truncate">{t.name}</span>
                {!t.is_active && <Badge tone="neutral">Off</Badge>}
              </button>
            </li>
          ))}
        </ul>
      </nav>
      <div className="grid gap-5 2xl:grid-cols-2">
        <section className="space-y-4 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="tpl-title">
          <div>
            <h2 id="tpl-title" className="font-display text-xl font-semibold">{draft.name}</h2>
            {draft.description && <p className="text-sm text-muted">{draft.description}</p>}
            <p className="mt-1 text-xs text-muted">Code : <span className="font-mono">{draft.code}</span> · modifié le {fmt(draft.updated_at)}</p>
          </div>
          <Field label="Objet" required>{({ id }) => <Input id={id} value={draft.subject} maxLength={200} disabled={!canEdit} onChange={(e) => setDraft({ ...draft, subject: e.target.value })} />}</Field>
          <Field label="Contenu (HTML simple)" hint="Balises autorisées : paragraphes, titres, listes, liens, gras… Les scripts, formulaires et iframes sont refusés.">
            {({ id, describedBy }) => <Textarea id={id} ref={bodyRef} aria-describedby={describedBy} rows={16} value={draft.body_html} disabled={!canEdit}
              onChange={(e) => setDraft({ ...draft, body_html: e.target.value })} className="font-mono text-xs leading-relaxed" />}
          </Field>
          {unknown.length > 0 && <Alert tone="warning" title="Champs inconnus">Ces champs ne seront pas remplacés : {unknown.join(', ')}</Alert>}
          <details className="rounded-xl bg-ivory p-3 text-sm">
            <summary className="cursor-pointer font-semibold">Champs disponibles (cliquer pour insérer)</summary>
            <div className="mt-3 flex flex-wrap gap-1.5">
              {Object.entries(EMAIL_VARIABLES).map(([k, l]) => (
                <button key={k} type="button" disabled={!canEdit} onClick={() => insert(`{{${k}}}`)} title={l}
                  className="rounded-md border border-line bg-white px-2 py-1 font-mono text-xs hover:border-burgundy">{`{{${k}}}`}</button>
              ))}
            </div>
            <p className="mt-3 text-xs text-muted">Blocs générés automatiquement :</p>
            <div className="mt-1 flex flex-wrap gap-1.5">
              {EMAIL_BLOCKS.map((k) => (
                <button key={k} type="button" disabled={!canEdit} onClick={() => insert(`{{{${k}}}}`)}
                  className="rounded-md border border-gold/60 bg-white px-2 py-1 font-mono text-xs hover:border-burgundy">{`{{{${k}}}}`}</button>
              ))}
            </div>
          </details>
          <div className="flex flex-wrap gap-x-6 gap-y-2">
            <Checkbox label="Modèle actif (envois automatiques et manuels)" checked={draft.is_active} disabled={!canEdit} onChange={(e) => setDraft({ ...draft, is_active: e.target.checked })} />
            <Checkbox label="Joindre les billets PDF" checked={draft.attach_tickets} disabled={!canEdit} onChange={(e) => setDraft({ ...draft, attach_tickets: e.target.checked })} />
          </div>
          {error && <Alert tone="error">{error}</Alert>}
          {canEdit && (
            <div className="flex gap-2">
              <Button icon={<Save className="size-4" aria-hidden />} onClick={save} loading={saving} disabled={!dirty || !draft.subject.trim()}>Enregistrer</Button>
              <Button variant="ghost" onClick={() => current && setDraft({ ...current })} disabled={!dirty}>Annuler les modifications</Button>
            </div>
          )}
        </section>
        <section className="space-y-3 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="tpl-preview">
          <h2 id="tpl-preview" className="flex items-center gap-2 font-semibold"><Eye className="size-4" aria-hidden />Aperçu</h2>
          <EmailPreview template={draft} payload={draft.code === 'custom_message' ? { subject: 'Objet de démonstration', message: 'Votre message apparaîtra ici.' } : { reason: 'Motif saisi par l’équipe' }} />
        </section>
      </div>
    </div>
  );
}

// ---------------------------------------------------------------------------
// Envoi manuel

function SendTab() {
  const { eventId } = useAdmin();
  const toast = useToast();
  const [params, setParams] = useSearchParams();
  const templates = useAsync(() => rpc<EmailTemplateRow[]>('admin_list_email_templates', { p_event_id: eventId }), [eventId]);
  const rooms = useRooms(eventId);
  const preset = params.get('booking');
  const presetRef = params.get('ref');
  const [code, setCode] = useState('custom_message');
  const [mode, setMode] = useState<'booking' | 'filters'>(preset ? 'booking' : 'filters');
  const [filters, setFilters] = useState({ status: '', payment_status: '', category: '', pass: '', room_id: '' });
  const [subject, setSubject] = useState('');
  const [message, setMessage] = useState('');
  const [secondary, setSecondary] = useState(false);
  const [confirm, setConfirm] = useState(false);
  const active = (templates.data ?? []).filter((t) => t.is_active);
  const tpl = active.find((t) => t.code === code);
  const isCustom = code === 'custom_message';

  // Estimation du nombre de réservations visées (mêmes critères que l'envoi)
  const estimate = useAsync(async () => {
    if (mode === 'booking') return preset ? 1 : 0;
    const base = compact({ ...filters, limit: 1 });
    const count = async (status: string) => (await rpc<{ total: number; rows: BookingRow[] }>('admin_list_bookings', { p_event_id: eventId, p_params: { ...base, status } })).total;
    return filters.status ? count(filters.status) : (await count('pending')) + (await count('confirmed'));
  }, [eventId, mode, preset, JSON.stringify(filters)]);

  const payload = useMemo(() => (isCustom ? { subject, message } : {}), [isCustom, subject, message]);
  const previewTemplate = useMemo(() => tpl && { subject: tpl.subject, body_html: tpl.body_html, attach_tickets: tpl.attach_tickets, is_active: true }, [tpl]);
  const invalid = !tpl || (isCustom && (!subject.trim() || !message.trim())) || (mode === 'booking' && !preset) || (estimate.data ?? 0) === 0;

  if (templates.error) return <LoadError error={templates.error} onRetry={templates.reload} />;
  if (!templates.data) return <Spinner />;
  return (
    <div className="grid gap-5 2xl:grid-cols-2">
      <section className="space-y-4 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="send-title">
        <h2 id="send-title" className="font-display text-xl font-semibold">Nouvel envoi</h2>
        <Field label="Modèle">{({ id }) => (
          <Select id={id} value={code} onChange={(e) => setCode(e.target.value)}>
            {active.map((t) => <option key={t.code} value={t.code}>{t.name}</option>)}
          </Select>
        )}</Field>
        <fieldset className="space-y-2">
          <legend className="mb-1 text-sm font-semibold">Destinataires</legend>
          {preset && (
            <label className="flex items-center gap-2 text-sm"><input type="radio" name="mode" className="accent-burgundy" checked={mode === 'booking'} onChange={() => setMode('booking')} />
              Réservation <span className="font-mono">{presetRef ?? preset.slice(0, 8)}</span></label>
          )}
          <label className="flex items-center gap-2 text-sm"><input type="radio" name="mode" className="accent-burgundy" checked={mode === 'filters'} onChange={() => setMode('filters')} />
            Toutes les réservations correspondant aux critères</label>
        </fieldset>
        {mode === 'filters' && (
          <div className="grid gap-3 sm:grid-cols-2">
            <FilterSelect label="Statut" value={filters.status} onChange={(v) => setFilters({ ...filters, status: v })} allLabel="En attente + confirmées"
              options={optionsFrom(BOOKING_STATUS).filter((o) => o.value !== 'draft')} />
            <FilterSelect label="Paiement" value={filters.payment_status} onChange={(v) => setFilters({ ...filters, payment_status: v })} options={optionsFrom(PAYMENT_STATUS)} />
            <FilterSelect label="Catégorie" value={filters.category} onChange={(v) => setFilters({ ...filters, category: v })}
              options={[{ value: 'student', label: 'Étudiant' }, { value: 'staff', label: 'Administration' }, { value: 'guest', label: 'Invité extérieur' }]} />
            <FilterSelect label="Pass" value={filters.pass} onChange={(v) => setFilters({ ...filters, pass: v })} options={[{ value: 'solo', label: 'Solo' }, { value: 'couple', label: 'Couple' }]} />
            <FilterSelect label="Salle" value={filters.room_id} onChange={(v) => setFilters({ ...filters, room_id: v })} allLabel="Toutes"
              options={(rooms.data ?? []).map((r) => ({ value: r.id, label: r.name }))} />
          </div>
        )}
        <p className="text-sm" aria-live="polite">
          {estimate.loading ? 'Calcul…' : estimate.error ? <span className="text-red-700">Estimation indisponible</span>
            : <><strong>{estimate.data}</strong> réservation(s) visée(s). Les envois non pertinents (ex. rappel de paiement pour une réservation réglée) sont ignorés automatiquement.</>}
        </p>
        {isCustom && (
          <>
            <Field label="Objet" required>{({ id }) => <Input id={id} value={subject} maxLength={200} onChange={(e) => setSubject(e.target.value)} />}</Field>
            <Field label="Message" required hint="Texte brut : une ligne vide sépare les paragraphes. Les champs {{…}} ne sont pas interprétés ici.">
              {({ id, describedBy }) => <Textarea id={id} aria-describedby={describedBy} rows={8} value={message} maxLength={10000} onChange={(e) => setMessage(e.target.value)} />}
            </Field>
          </>
        )}
        <Checkbox label="Envoyer aussi au second participant d’un pass couple (s’il a une adresse distincte)" checked={secondary} onChange={(e) => setSecondary(e.target.checked)} />
        <div className="flex flex-wrap gap-2">
          <Button icon={<Send className="size-4" aria-hidden />} disabled={invalid} onClick={() => setConfirm(true)}>Mettre en file d’envoi</Button>
          {preset && <Button variant="ghost" onClick={() => { setParams({ onglet: 'envoyer' }); setMode('filters'); }}>Retirer la réservation présélectionnée</Button>}
        </div>
      </section>
      <section className="space-y-3 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="send-preview">
        <h2 id="send-preview" className="flex items-center gap-2 font-semibold"><Eye className="size-4" aria-hidden />Aperçu</h2>
        {previewTemplate ? <EmailPreview template={previewTemplate} payload={payload} bookingId={mode === 'booking' ? preset : null} /> : <p className="text-sm text-muted">Sélectionnez un modèle.</p>}
      </section>
      <ConfirmDialog open={confirm} onClose={() => setConfirm(false)} title="Confirmer l’envoi" confirmLabel="Envoyer"
        description={<>Le modèle « {tpl?.name} » sera envoyé à <strong>{estimate.data}</strong> réservation(s). Les e-mails partent via la file d’envoi (nouvelle tentative automatique en cas d’échec).</>}
        onConfirm={async () => {
          const res = await rpc<{ queued: number; batch: string }>('admin_send_email', { p_event_id: eventId, p_params: {
            template_code: code, include_secondary: secondary,
            ...(mode === 'booking' ? { booking_ids: [preset] } : { filters: compact(filters) }),
            ...(isCustom ? { subject: subject.trim(), message: message.trim() } : {}),
          } });
          toast.success(`${res.queued} e-mail(s) mis en file (lot ${res.batch}).`);
          setConfirm(false);
          if (isCustom) { setSubject(''); setMessage(''); }
        }} />
    </div>
  );
}

// ---------------------------------------------------------------------------
// File d'envoi

const LIMIT = 25;
const QUEUE_KEYS = ['onglet', 'status', 'template_code', 'search', 'page'] as const;

function QueueTab() {
  const { eventId } = useAdmin();
  const toast = useToast();
  const [f, set] = useUrlFilters(QUEUE_KEYS);
  const [search, setSearch] = useSearchField(f.search, (v) => set({ search: v }, true));
  const offset = (Number(f.page || 1) - 1) * LIMIT;
  const templates = useAsync(() => rpc<EmailTemplateRow[]>('admin_list_email_templates', { p_event_id: eventId }), [eventId]);
  const jobs = useAsync(() => rpc<{ rows: EmailJobRow[]; total: number; summary: Record<string, number> | null }>('admin_list_email_jobs', {
    p_event_id: eventId, p_params: compact({ status: f.status, template_code: f.template_code, search: f.search, limit: LIMIT, offset }),
  }), [eventId, f.status, f.template_code, f.search, offset]);
  const [running, setRunning] = useState(false);
  const names = Object.fromEntries((templates.data ?? []).map((t) => [t.code, t.name]));

  const act = async (fn: string, id: string, ok: string) => {
    try {
      await rpc(fn, { p_job_id: id });
      toast.success(ok);
      void jobs.reload();
    } catch (e) { toast.error(errorMessage(e)); }
  };
  const runNow = async () => {
    setRunning(true);
    try {
      const r = await callFunction<{ emails?: { claimed: number; sent: number; skipped: number; failed: number; stopped: string | null } }>('scheduler', { tasks: ['emails'] });
      const e = r.emails;
      if (e) {
        const msg = `${e.sent} envoyé(s), ${e.skipped} ignoré(s), ${e.failed} en échec sur ${e.claimed} traité(s).`;
        if (e.stopped) toast.error(`${msg} Arrêt : ${e.stopped}`); else toast.success(msg);
      }
      void jobs.reload();
    } catch (e) { toast.error(errorMessage(e)); } finally { setRunning(false); }
  };

  const columns: Column<EmailJobRow>[] = [
    { key: 'created_at', header: 'Créé', cell: (j) => <span className="whitespace-nowrap">{fmt(j.created_at)}</span> },
    { key: 'to', header: 'Destinataire', cell: (j) => (
      <div className="min-w-0"><p className="truncate font-medium">{j.to_name ?? j.to_email}</p><p className="truncate text-xs text-muted">{j.to_email}{j.reference ? ` · ${j.reference}` : ''}</p></div>
    ) },
    { key: 'template', header: 'Modèle', hideOnMobile: true, cell: (j) => <div><p>{names[j.template_code] ?? j.template_code}</p>{j.subject && <p className="max-w-xs truncate text-xs text-muted">{j.subject}</p>}</div> },
    { key: 'status', header: 'Statut', cell: (j) => (
      <div><StatusBadge map={EMAIL_STATUS} value={j.status} />
        {j.status === 'sent' && <p className="mt-0.5 text-xs text-muted">{fmt(j.sent_at)}</p>}
        {j.status === 'pending' && j.attempts > 0 && <p className="mt-0.5 text-xs text-muted">Tentative {j.attempts + 1}/{j.max_attempts} vers {fmt(j.next_attempt_at)}</p>}
        {j.last_error && j.status !== 'sent' && <p className="mt-0.5 max-w-xs truncate text-xs text-red-700" title={j.last_error}>{j.last_error}</p>}
      </div>
    ) },
    { key: 'attempts', header: 'Essais', hideOnMobile: true, cell: (j) => <span className="tabular-nums">{j.attempts}/{j.max_attempts}</span> },
    { key: 'actions', header: <span className="sr-only">Actions</span>, cell: (j) => (
      <div className="flex justify-end gap-1">
        {(j.status === 'failed' || j.status === 'cancelled') && <Button size="sm" variant="secondary" icon={<RotateCcw className="size-4" aria-hidden />} onClick={() => act('admin_retry_email_job', j.id, 'Envoi relancé.')} aria-label={`Relancer l’envoi à ${j.to_email}`} title="Relancer" />}
        {j.status === 'pending' && <Button size="sm" variant="ghost" icon={<XCircle className="size-4" aria-hidden />} onClick={() => act('admin_cancel_email_job', j.id, 'Envoi annulé.')} aria-label={`Annuler l’envoi à ${j.to_email}`} title="Annuler" />}
      </div>
    ) },
  ];

  const summary = jobs.data?.summary ?? {};
  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-2">
        {Object.entries(EMAIL_STATUS).map(([k, v]) => (
          <button key={k} type="button" onClick={() => set({ status: f.status === k ? '' : k }, true)} aria-pressed={f.status === k}
            className={cn('rounded-full border px-3 py-1 text-sm', f.status === k ? 'border-burgundy bg-burgundy-50 font-semibold text-burgundy' : 'border-line bg-white hover:border-night/30')}>
            {v.label} <span className="tabular-nums">{summary[k] ?? 0}</span>
          </button>
        ))}
        <div className="ml-auto flex gap-2">
          <Button size="sm" variant="ghost" icon={<RefreshCw className="size-4" aria-hidden />} onClick={() => jobs.reload()}>Actualiser</Button>
          <Button size="sm" variant="secondary" icon={<Play className="size-4" aria-hidden />} loading={running} onClick={runNow}>Traiter la file maintenant</Button>
        </div>
      </div>
      <div className="flex flex-wrap gap-3">
        <SearchInput value={search} onChange={setSearch} placeholder="Destinataire, e-mail, référence" className="w-full sm:w-72" />
        <FilterSelect label="Modèle" value={f.template_code} onChange={(v) => set({ template_code: v }, true)} options={(templates.data ?? []).map((t) => ({ value: t.code, label: t.name }))} />
      </div>
      {jobs.error ? <LoadError error={jobs.error} onRetry={jobs.reload} /> : !jobs.data ? <Spinner /> : jobs.data.rows.length === 0 ? (
        <EmptyState icon={<Mail className="size-6" aria-hidden />} title="Aucun envoi">Aucun e-mail ne correspond à ces critères.</EmptyState>
      ) : (
        <>
          <DataTable rows={jobs.data.rows} columns={columns} caption="File d’envoi des e-mails" dense />
          <Pagination total={jobs.data.total} limit={LIMIT} offset={offset} onChange={(o) => set({ page: String(o / LIMIT + 1) }, false)} />
        </>
      )}
      <p className="text-xs text-muted">La file est traitée automatiquement par la tâche planifiée (toutes les quelques minutes). Un envoi en échec est retenté avec un délai croissant, jusqu’au nombre maximal d’essais.</p>
    </div>
  );
}
