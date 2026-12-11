// Paramètres de l'événement. Les informations non fournies (date, lieu,
// coordonnées de paiement…) ne sont jamais inventées : elles se configurent ici
// et le site public affiche « à confirmer » tant qu'elles sont vides.
import { useEffect, useMemo, useState, type ReactNode } from 'react';
import { useSearchParams } from 'react-router-dom';
import { ArrowDown, ArrowUp, Plus, Save, Trash2 } from 'lucide-react';
import { z } from 'zod';
import { PAYMENT_METHOD_LABELS } from '@shared/payment.ts';
import { Alert, Badge, Button, Checkbox, Field, Input, Select, Spinner, Textarea } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { useAsync } from '@/lib/useAsync';
import { cn } from '@/lib/cn';
import { useAdmin } from '../AdminContext';
import { AmountInput, LoadError, PageHeader, centsToInput, parseEuros } from '../components/common';
import { EVENT_STATUS } from '../lib/labels';
import { isoToZonedInput, zonedInputToIso } from '../lib/tz';
import type { EventSettings } from '../lib/types';

type FieldType = 'text' | 'textarea' | 'datetime' | 'number' | 'select' | 'checkbox' | 'email' | 'url' | 'tel';
interface FieldSpec { key: string; label: string; type: FieldType; hint?: string; options?: Array<[string, string]>; min?: number; max?: number; wide?: boolean; optional?: boolean }

const SECTIONS: Array<{ key: string; label: string }> = [
  { key: 'evenement', label: 'Événement' },
  { key: 'reservations', label: 'Réservations' },
  { key: 'placement', label: 'Placement' },
  { key: 'automatisations', label: 'Automatisations' },
  { key: 'paiement', label: 'Moyens de paiement' },
  { key: 'tarifs', label: 'Tarifs et catégories' },
  { key: 'legal', label: 'Mentions légales' },
  { key: 'faq', label: 'FAQ' },
];

const EVENT_FIELDS: FieldSpec[] = [
  { key: 'name', label: 'Nom de l’événement', type: 'text' },
  { key: 'organization_name', label: 'Organisation', type: 'text' },
  { key: 'status', label: 'Statut', type: 'select', options: Object.entries(EVENT_STATUS).map(([k, v]) => [k, v.label]),
    hint: 'Les réservations publiques ne sont possibles que lorsque l’événement est publié.' },
  { key: 'timezone', label: 'Fuseau horaire', type: 'text', hint: 'Identifiant IANA, ex. Europe/Paris. Toutes les dates ci-dessous sont saisies dans ce fuseau.' },
  { key: 'starts_at', label: 'Début', type: 'datetime' },
  { key: 'doors_open_at', label: 'Ouverture des portes', type: 'datetime' },
  { key: 'ends_at', label: 'Fin', type: 'datetime' },
  { key: 'venue_name', label: 'Lieu', type: 'text' },
  { key: 'address', label: 'Adresse', type: 'text', wide: true },
  { key: 'description', label: 'Présentation', type: 'textarea', wide: true },
  { key: 'dress_code', label: 'Tenue', type: 'text' },
  { key: 'access_conditions', label: 'Conditions d’accès', type: 'textarea', wide: true },
  { key: 'contact_email', label: 'E-mail de contact', type: 'email' },
  { key: 'contact_phone', label: 'Téléphone de contact', type: 'tel' },
  { key: 'logo_url', label: 'URL du logo (https)', type: 'url' },
  { key: 'poster_url', label: 'URL de l’affiche (https)', type: 'url' },
];
const BOOKING_FIELDS: FieldSpec[] = [
  { key: 'booking_opens_at', label: 'Ouverture des réservations', type: 'datetime', hint: 'Vide : ouvertes dès la publication.' },
  { key: 'booking_closes_at', label: 'Clôture des réservations', type: 'datetime', hint: 'Vide : jusqu’au début de l’événement.' },
  { key: 'hold_duration_hours', label: 'Durée de blocage d’une place non payée (heures)', type: 'number', min: 1, max: 720, optional: true,
    hint: 'Vide (recommandé) : pas d’expiration automatique, la place reste bloquée jusqu’au passage d’un encadreur. Sinon, au-delà de ce délai la réservation expire et les places sont libérées.' },
  { key: 'max_active_bookings_per_email', label: 'Réservations actives maximum par adresse e-mail', type: 'number', min: 1, max: 20 },
  { key: 'waitlist_auto_offer', label: 'Proposer automatiquement les places libérées à la liste d’attente', type: 'checkbox' },
  { key: 'participation_terms', label: 'Conditions de participation', type: 'textarea', wide: true },
  { key: 'terms_version', label: 'Version des conditions', type: 'text', hint: 'À modifier à chaque changement des conditions : la version acceptée est enregistrée avec chaque réservation.' },
  { key: 'data_retention_days', label: 'Conservation des données après l’événement (jours)', type: 'number', min: 30, max: 1095 },
];
const PLACEMENT_FIELDS: FieldSpec[] = [
  { key: 'placement_strategy', label: 'Stratégie de placement automatique', type: 'select',
    options: [['balanced', 'Remplir les salles dans l’ordre, tables complètes en priorité'], ['fill_order', 'Ordre strict des salles et des tables']] },
  { key: 'admin_share_percent', label: 'Part des places réservées à l’Administration (%)', type: 'number', min: 0, max: 100,
    hint: 'Indicatif : le quota effectif se règle salle par salle (page Salles).' },
  { key: 'admin_priority_release_at', label: 'Libération des places prioritaires non utilisées', type: 'datetime',
    hint: 'À partir de cette date, les places prioritaires restées libres peuvent être attribuées aux étudiants. Vide : jamais.' },
];
const AUTOMATION_FIELDS: FieldSpec[] = [
  { key: 'payment_reminder_hours_before_expiry', label: 'Rappel de paiement (heures avant expiration)', type: 'number', min: 1, max: 240 },
  { key: 'event_reminder_hours_before', label: 'Rappel avant l’événement (heures)', type: 'number', min: 1, max: 720 },
  { key: 'thank_you_delay_hours', label: 'Remerciement (heures après la fin)', type: 'number', min: 0, max: 720 },
];

function validTimeZone(tz: string): boolean {
  try { new Intl.DateTimeFormat('fr-FR', { timeZone: tz }); return true; } catch { return false; }
}

function fieldError(spec: FieldSpec, value: unknown): string | null {
  if (spec.type === 'email' && value) return z.string().email().safeParse(value).success ? null : 'Adresse e-mail invalide.';
  if (spec.type === 'url' && value) return /^https:\/\/[^\s]+$/.test(String(value)) ? null : 'L’adresse doit commencer par https://';
  if (spec.type === 'number') {
    if (spec.optional && value === '') return null;
    const n = Number(value);
    if (value === '' || !Number.isFinite(n) || !Number.isInteger(n)) return 'Nombre entier attendu.';
    if ((spec.min !== undefined && n < spec.min) || (spec.max !== undefined && n > spec.max)) return `Entre ${spec.min} et ${spec.max}.`;
  }
  if (spec.key === 'timezone' && !validTimeZone(String(value))) return 'Fuseau horaire inconnu.';
  if (spec.key === 'name' && !String(value ?? '').trim()) return 'Le nom est obligatoire.';
  return null;
}

export default function SettingsPage() {
  const { eventId, reloadMe } = useAdmin();
  const data = useAsync(() => rpc<EventSettings>('admin_get_settings', { p_event_id: eventId }), [eventId]);
  const [params, setParams] = useSearchParams();
  const section = SECTIONS.some((s) => s.key === params.get('section')) ? params.get('section')! : 'evenement';

  if (data.error) return <LoadError error={data.error} onRetry={data.reload} />;
  if (!data.data) return <Spinner />;
  const d = data.data;
  const onSaved = async () => { await data.reload(); void reloadMe(); };
  return (
    <div className="space-y-5">
      <PageHeader title="Paramètres" description="Toutes les informations publiées (date, lieu, tarifs, coordonnées de paiement) se configurent ici. Chaque modification est tracée." />
      <div className="grid gap-5 lg:grid-cols-[220px_1fr]">
        <nav aria-label="Sections des paramètres" className="h-max rounded-2xl border border-line bg-white p-2 shadow-sm">
          <ul className="flex gap-1 overflow-x-auto lg:flex-col">
            {SECTIONS.map((s) => (
              <li key={s.key}>
                <button type="button" onClick={() => setParams({ section: s.key })} aria-current={section === s.key ? 'page' : undefined}
                  className={cn('w-full rounded-lg px-3 py-2 text-left text-sm whitespace-nowrap', section === s.key ? 'bg-burgundy-50 font-semibold text-burgundy' : 'hover:bg-ivory')}>
                  {s.label}
                </button>
              </li>
            ))}
          </ul>
        </nav>
        <div className="min-w-0">
          {section === 'evenement' && <EventForm key="e" title="Informations de l’événement" fields={EVENT_FIELDS} settings={d} onSaved={onSaved} />}
          {section === 'reservations' && <EventForm key="r" title="Réservations" fields={BOOKING_FIELDS} settings={d} onSaved={onSaved} />}
          {section === 'placement' && <EventForm key="p" title="Placement" fields={PLACEMENT_FIELDS} settings={d} onSaved={onSaved} />}
          {section === 'automatisations' && <EventForm key="a" title="E-mails automatiques" fields={AUTOMATION_FIELDS} settings={d} onSaved={onSaved}
            intro="Les e-mails de confirmation, de validation de paiement et d’annulation partent immédiatement ; les rappels ci-dessous sont envoyés par la tâche planifiée." />}
          {section === 'paiement' && <PaymentMethodsForm settings={d} onSaved={onSaved} />}
          {section === 'tarifs' && <PricingForm settings={d} onSaved={onSaved} />}
          {section === 'legal' && <LegalForm settings={d} onSaved={onSaved} />}
          {section === 'faq' && <FaqForm settings={d} onSaved={onSaved} />}
        </div>
      </div>
    </div>
  );
}

function Panel({ title, intro, children, footer }: { title: string; intro?: ReactNode; children: ReactNode; footer?: ReactNode }) {
  return (
    <section className="space-y-5 rounded-2xl border border-line bg-white p-5 shadow-sm sm:p-6" aria-label={title}>
      <div>
        <h2 className="font-display text-xl font-semibold">{title}</h2>
        {intro && <p className="mt-1 text-sm text-muted">{intro}</p>}
      </div>
      {children}
      {footer && <div className="flex flex-wrap items-center gap-3 border-t border-line pt-4">{footer}</div>}
    </section>
  );
}

// ---------------------------------------------------------------------------
// Champs de l'événement (enregistre uniquement les champs modifiés)

function EventForm({ title, intro, fields, settings, onSaved }: { title: string; intro?: string; fields: FieldSpec[]; settings: EventSettings; onSaved: () => Promise<void> }) {
  const toast = useToast();
  const tz = String(settings.event.timezone || 'Europe/Paris');
  const initial = useMemo(() => Object.fromEntries(fields.map((f) => {
    const v = settings.event[f.key];
    if (f.type === 'datetime') return [f.key, isoToZonedInput(v as string | null, tz)];
    if (f.type === 'checkbox') return [f.key, Boolean(v)];
    return [f.key, v === null || v === undefined ? '' : String(v)];
  })) as Record<string, string | boolean>, [settings, fields, tz]);
  const [values, setValues] = useState(initial);
  const [submitted, setSubmitted] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => { setValues(initial); }, [initial]);

  const errors = Object.fromEntries(fields.map((f) => [f.key, fieldError(f, values[f.key])]));
  const changed = fields.filter((f) => values[f.key] !== initial[f.key]);
  const save = async () => {
    setSubmitted(true);
    const invalid = fields.filter((f) => errors[f.key]);
    if (invalid.length > 0) {
      setError(`Rien n’a été enregistré : corrigez ${invalid.length > 1 ? 'les champs' : 'le champ'} « ${invalid.map((f) => f.label).join(' », « ')} ».`);
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const zone = String(values.timezone ?? tz);
      const payload = Object.fromEntries(changed.map((f) => {
        const v = values[f.key];
        if (f.type === 'datetime') return [f.key, v ? zonedInputToIso(String(v), zone) : null];
        if (f.type === 'number') return [f.key, v === '' ? null : Number(v)];
        if (f.type === 'checkbox') return [f.key, Boolean(v)];
        return [f.key, String(v).trim() === '' ? null : String(v).trim()];
      }));
      await rpc('admin_update_event', { p_event_id: settings.event.id, p_data: payload });
      toast.success('Paramètres enregistrés.');
      setSubmitted(false);
      await onSaved();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Panel title={title} intro={intro}
      footer={<>
        <Button icon={<Save className="size-4" aria-hidden />} onClick={save} loading={busy} disabled={changed.length === 0}>Enregistrer</Button>
        <Button variant="ghost" onClick={() => { setValues(initial); setSubmitted(false); }} disabled={changed.length === 0}>Annuler</Button>
        {changed.length > 0 && <span className="text-sm text-muted">{changed.length} champ(s) modifié(s)</span>}
        {error && <span role="alert" className="w-full text-right text-sm font-semibold text-red-700">{error}</span>}
      </>}>
      {error && <Alert tone="error">{error}</Alert>}
      <div className="grid gap-4 sm:grid-cols-2">
        {fields.map((f) => {
          const v = values[f.key];
          const err = submitted ? errors[f.key] ?? undefined : undefined;
          const set = (nv: string | boolean) => setValues((cur) => ({ ...cur, [f.key]: nv }));
          if (f.type === 'checkbox') {
            return <div key={f.key} className="sm:col-span-2"><Checkbox label={f.label} checked={Boolean(v)} onChange={(e) => set(e.target.checked)} /></div>;
          }
          return (
            <Field key={f.key} label={f.label} hint={f.hint} error={err} className={cn((f.wide || f.type === 'textarea') && 'sm:col-span-2')}>
              {({ id, describedBy, invalid }) => f.type === 'textarea'
                ? <Textarea id={id} aria-describedby={describedBy} invalid={invalid} rows={4} value={String(v)} onChange={(e) => set(e.target.value)} />
                : f.type === 'select'
                  ? <Select id={id} aria-describedby={describedBy} value={String(v)} onChange={(e) => set(e.target.value)}>{f.options!.map(([k, l]) => <option key={k} value={k}>{l}</option>)}</Select>
                  : <Input id={id} aria-describedby={describedBy} invalid={invalid} value={String(v)} onChange={(e) => set(e.target.value)}
                      type={f.type === 'datetime' ? 'datetime-local' : f.type === 'number' ? 'number' : f.type === 'email' ? 'email' : f.type === 'url' ? 'url' : f.type === 'tel' ? 'tel' : 'text'}
                      min={f.min} max={f.max} />}
            </Field>
          );
        })}
      </div>
    </Panel>
  );
}

// ---------------------------------------------------------------------------
// Moyens de paiement

const METHOD_FIELDS: Record<string, Array<[string, string]>> = {
  wero: [['beneficiary', 'Bénéficiaire'], ['phone', 'Numéro Wero (téléphone)']],
  paypal: [['email', 'Adresse PayPal'], ['link', 'Lien de paiement (https, facultatif)']],
  bank_transfer: [['holder', 'Titulaire du compte'], ['iban', 'IBAN'], ['bic', 'BIC'], ['bank_name', 'Banque']],
  cash: [['collector', 'Paiement remis à'], ['location', 'Lieu'], ['hours', 'Horaires']],
};

function PaymentMethodsForm({ settings, onSaved }: { settings: EventSettings; onSaved: () => Promise<void> }) {
  const toast = useToast();
  const initial = useMemo(() => {
    const src = settings.settings['payment.methods'] ?? {};
    return Object.fromEntries(Object.keys(METHOD_FIELDS).map((m) => [m, { enabled: false, instructions: '', ...(src[m] ?? {}) }])) as Record<string, Record<string, string | boolean>>;
  }, [settings]);
  const [draft, setDraft] = useState(initial);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => { setDraft(initial); }, [initial]);
  const dirty = JSON.stringify(draft) !== JSON.stringify(initial);
  const set = (m: string, k: string, v: string | boolean) => setDraft((cur) => ({ ...cur, [m]: { ...cur[m], [k]: v } }));
  const missing = (m: string) => METHOD_FIELDS[m].filter(([k]) => !(m === 'paypal' && k === 'link')).every(([k]) => !String(draft[m][k] ?? '').trim());
  const save = async () => {
    const link = String(draft.paypal.link ?? '').trim();
    if (link && !/^https:\/\/\S+$/.test(link)) { setError('Le lien PayPal doit commencer par https://'); return; }
    setBusy(true);
    setError(null);
    try {
      const value = Object.fromEntries(Object.entries(draft).map(([m, o]) => [m, Object.fromEntries(Object.entries(o).map(([k, v]) => [k, typeof v === 'string' ? v.trim() : v]))]));
      await rpc('admin_update_setting', { p_event_id: settings.event.id, p_key: 'payment.methods', p_value: value });
      toast.success('Moyens de paiement enregistrés.');
      await onSaved();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <Panel title="Moyens de paiement"
      intro="Le participant choisit seulement un mode : rien n’est payé en ligne. Un encadreur passe avec la liste des inscrits et encaisse sur place. Les coordonnées ci-dessous ne sont visibles que par l’équipe, sur l’écran Encaissement."
      footer={<Button icon={<Save className="size-4" aria-hidden />} onClick={save} loading={busy} disabled={!dirty}>Enregistrer</Button>}>
      {error && <Alert tone="error">{error}</Alert>}
      <div className="grid gap-4 xl:grid-cols-2">
        {Object.entries(METHOD_FIELDS).map(([m, fields]) => (
          <fieldset key={m} className={cn('space-y-3 rounded-xl border p-4', draft[m].enabled ? 'border-line' : 'border-dashed border-line bg-ivory/50')}>
            <legend className="px-1 font-semibold">{PAYMENT_METHOD_LABELS[m as keyof typeof PAYMENT_METHOD_LABELS]}</legend>
            <div className="flex flex-wrap items-center justify-between gap-2">
              <Checkbox label="Proposé aux participants" checked={Boolean(draft[m].enabled)} onChange={(e) => set(m, 'enabled', e.target.checked)} />
              {draft[m].enabled && missing(m) && <Badge tone="warning">Coordonnées manquantes</Badge>}
            </div>
            {fields.map(([k, l]) => (
              <Field key={k} label={l}>{({ id }) => <Input id={id} value={String(draft[m][k] ?? '')} maxLength={200} onChange={(e) => set(m, k, e.target.value)} />}</Field>
            ))}
            <Field label="Instructions complémentaires">{({ id }) => <Textarea id={id} rows={2} maxLength={1000} value={String(draft[m].instructions ?? '')} onChange={(e) => set(m, 'instructions', e.target.value)} />}</Field>
          </fieldset>
        ))}
      </div>
    </Panel>
  );
}

// ---------------------------------------------------------------------------
// Tarifs et catégories

function PricingForm({ settings, onSaved }: { settings: EventSettings; onSaved: () => Promise<void> }) {
  const toast = useToast();
  const { can } = useAdmin();
  const [prices, setPrices] = useState<Record<string, { name: string; description: string; price: string; is_active: boolean }>>({});
  const [cats, setCats] = useState<Record<string, { label: string; description: string; requires_verification: boolean; is_active: boolean }>>({});
  const [busy, setBusy] = useState<string | null>(null);
  useEffect(() => {
    setPrices(Object.fromEntries(settings.ticket_types.map((t) => [t.id, { name: t.name, description: t.description ?? '', price: centsToInput(t.price_cents), is_active: t.is_active }])));
    setCats(Object.fromEntries(settings.categories.map((c) => [c.id, { label: c.label, description: c.description ?? '', requires_verification: c.requires_verification, is_active: c.is_active }])));
  }, [settings]);

  const saveType = async (id: string) => {
    const t = settings.ticket_types.find((x) => x.id === id)!;
    const p = prices[id];
    const cents = parseEuros(p.price);
    if (cents === null || cents < 0 || cents > 100000) { toast.error('Prix invalide.'); return; }
    setBusy(id);
    try {
      await rpc('admin_update_ticket_type', { p_ticket_type_id: id, p_data: { name: p.name.trim(), description: p.description.trim(), price_cents: cents, is_active: p.is_active } });
      toast.success(`${t.category_label} — ${p.name} enregistré.`);
      await onSaved();
    } catch (e) { toast.error(errorMessage(e)); } finally { setBusy(null); }
  };
  const saveCat = async (id: string) => {
    const c = cats[id];
    setBusy(id);
    try {
      await rpc('admin_update_category', { p_category_id: id, p_data: { label: c.label.trim(), description: c.description.trim(), requires_verification: c.requires_verification, is_active: c.is_active } });
      toast.success('Catégorie enregistrée.');
      await onSaved();
    } catch (e) { toast.error(errorMessage(e)); } finally { setBusy(null); }
  };
  const typeDirty = (id: string) => {
    const t = settings.ticket_types.find((x) => x.id === id)!;
    const p = prices[id];
    return p && (p.name !== t.name || p.description !== (t.description ?? '') || parseEuros(p.price) !== t.price_cents || p.is_active !== t.is_active);
  };
  const catDirty = (id: string) => {
    const c = settings.categories.find((x) => x.id === id)!;
    const d = cats[id];
    return d && (d.label !== c.label || d.description !== (c.description ?? '') || d.requires_verification !== c.requires_verification || d.is_active !== c.is_active);
  };

  return (
    <div className="space-y-5">
      <Panel title="Tarifs" intro="Les réservations existantes conservent le tarif appliqué au moment de leur création. Un pass Couple attribue toujours deux places côte à côte.">
        {!can('event.manage') && <Alert tone="info">Lecture seule.</Alert>}
        <div className="space-y-3">
          {settings.ticket_types.map((t) => {
            const p = prices[t.id];
            if (!p) return null;
            return (
              <div key={t.id} className="grid items-end gap-3 rounded-xl border border-line p-4 sm:grid-cols-[1fr_1fr_120px_auto]">
                <div className="sm:col-span-4 flex items-center gap-2 text-sm"><Badge tone="neutral">{t.category_label}</Badge><span className="text-muted">{t.seats_count} place(s)</span></div>
                <Field label="Nom">{({ id }) => <Input id={id} value={p.name} maxLength={80} onChange={(e) => setPrices({ ...prices, [t.id]: { ...p, name: e.target.value } })} />}</Field>
                <Field label="Description">{({ id }) => <Input id={id} value={p.description} maxLength={500} onChange={(e) => setPrices({ ...prices, [t.id]: { ...p, description: e.target.value } })} />}</Field>
                <Field label="Prix">{({ id }) => <AmountInput id={id} value={p.price} onChange={(v) => setPrices({ ...prices, [t.id]: { ...p, price: v } })} invalid={parseEuros(p.price) === null} />}</Field>
                <div className="flex items-center gap-3 pb-1">
                  <Checkbox label="Actif" checked={p.is_active} onChange={(e) => setPrices({ ...prices, [t.id]: { ...p, is_active: e.target.checked } })} />
                  <Button size="sm" onClick={() => saveType(t.id)} loading={busy === t.id} disabled={!typeDirty(t.id)}>Enregistrer</Button>
                </div>
              </div>
            );
          })}
        </div>
      </Panel>
      <Panel title="Catégories de participants" intro="Une catégorie soumise à vérification est contrôlée par un gestionnaire avant confirmation (ex. appartenance à l’administration).">
        <div className="space-y-3">
          {settings.categories.map((c) => {
            const d = cats[c.id];
            if (!d) return null;
            return (
              <div key={c.id} className="grid items-end gap-3 rounded-xl border border-line p-4 sm:grid-cols-[1fr_2fr]">
                <Field label={`Libellé (${c.code})`}>{({ id }) => <Input id={id} value={d.label} maxLength={80} onChange={(e) => setCats({ ...cats, [c.id]: { ...d, label: e.target.value } })} />}</Field>
                <Field label="Description">{({ id }) => <Input id={id} value={d.description} maxLength={500} onChange={(e) => setCats({ ...cats, [c.id]: { ...d, description: e.target.value } })} />}</Field>
                <div className="flex flex-wrap items-center gap-4 sm:col-span-2">
                  <Checkbox label="Vérification requise" checked={d.requires_verification} onChange={(e) => setCats({ ...cats, [c.id]: { ...d, requires_verification: e.target.checked } })} />
                  <Checkbox label="Proposée à la réservation" checked={d.is_active} onChange={(e) => setCats({ ...cats, [c.id]: { ...d, is_active: e.target.checked } })} />
                  <Button size="sm" className="ml-auto" onClick={() => saveCat(c.id)} loading={busy === c.id} disabled={!catDirty(c.id)}>Enregistrer</Button>
                </div>
              </div>
            );
          })}
        </div>
      </Panel>
    </div>
  );
}

// ---------------------------------------------------------------------------
// Mentions légales

const LEGAL_FIELDS: Array<[string, string, boolean?]> = [
  ['publisher_name', 'Éditeur du site'],
  ['publisher_address', 'Adresse de l’éditeur'],
  ['publisher_registration', 'Immatriculation (RCS / SIREN / RNA)'],
  ['publication_director', 'Directeur ou directrice de la publication'],
  ['dpo_contact', 'Contact données personnelles (e-mail)'],
  ['host_frontend', 'Hébergeur du site', true],
  ['host_backend', 'Hébergeur des données', true],
  ['privacy_extra', 'Informations complémentaires (politique de confidentialité)', true],
];

function LegalForm({ settings, onSaved }: { settings: EventSettings; onSaved: () => Promise<void> }) {
  const toast = useToast();
  const initial = useMemo(() => Object.fromEntries(LEGAL_FIELDS.map(([k]) => [k, String(settings.settings.legal?.[k] ?? '')])), [settings]);
  const [values, setValues] = useState(initial);
  const [busy, setBusy] = useState(false);
  useEffect(() => { setValues(initial); }, [initial]);
  const dirty = JSON.stringify(values) !== JSON.stringify(initial);
  const save = async () => {
    setBusy(true);
    try {
      await rpc('admin_update_setting', { p_event_id: settings.event.id, p_key: 'legal', p_value: Object.fromEntries(Object.entries(values).map(([k, v]) => [k, v.trim()])) });
      toast.success('Mentions légales enregistrées.');
      await onSaved();
    } catch (e) { toast.error(errorMessage(e)); } finally { setBusy(false); }
  };
  return (
    <Panel title="Mentions légales et confidentialité" intro="Affichées sur les pages publiques « Mentions légales » et « Confidentialité ». À compléter par l’organisation : aucune valeur n’est inventée."
      footer={<Button icon={<Save className="size-4" aria-hidden />} onClick={save} loading={busy} disabled={!dirty}>Enregistrer</Button>}>
      <div className="grid gap-4 sm:grid-cols-2">
        {LEGAL_FIELDS.map(([k, l, wide]) => (
          <Field key={k} label={l} className={cn(wide && 'sm:col-span-2')}>
            {({ id }) => wide ? <Textarea id={id} rows={2} value={values[k]} onChange={(e) => setValues({ ...values, [k]: e.target.value })} />
              : <Input id={id} value={values[k]} onChange={(e) => setValues({ ...values, [k]: e.target.value })} />}
          </Field>
        ))}
      </div>
    </Panel>
  );
}

// ---------------------------------------------------------------------------
// FAQ

function FaqForm({ settings, onSaved }: { settings: EventSettings; onSaved: () => Promise<void> }) {
  const toast = useToast();
  const initial = useMemo(() => (settings.settings.faq ?? []).map((x) => ({ ...x })), [settings]);
  const [items, setItems] = useState(initial);
  const [busy, setBusy] = useState(false);
  useEffect(() => { setItems(initial); }, [initial]);
  const dirty = JSON.stringify(items) !== JSON.stringify(initial);
  const incomplete = items.some((i) => !i.question.trim() || !i.answer.trim());
  const move = (i: number, d: -1 | 1) => setItems((cur) => {
    const next = [...cur];
    [next[i], next[i + d]] = [next[i + d], next[i]];
    return next;
  });
  const save = async () => {
    setBusy(true);
    try {
      await rpc('admin_update_setting', { p_event_id: settings.event.id, p_key: 'faq', p_value: items.map((i) => ({ question: i.question.trim(), answer: i.answer.trim() })) });
      toast.success('FAQ enregistrée.');
      await onSaved();
    } catch (e) { toast.error(errorMessage(e)); } finally { setBusy(false); }
  };
  return (
    <Panel title="Questions fréquentes" intro="Affichées sur la page d’accueil publique, dans cet ordre."
      footer={<>
        <Button icon={<Save className="size-4" aria-hidden />} onClick={save} loading={busy} disabled={!dirty || incomplete}>Enregistrer</Button>
        <Button variant="secondary" icon={<Plus className="size-4" aria-hidden />} onClick={() => setItems([...items, { question: '', answer: '' }])}>Ajouter une question</Button>
        {incomplete && <span className="text-sm text-red-700">Chaque question doit avoir une réponse.</span>}
      </>}>
      <ol className="space-y-3">
        {items.map((it, i) => (
          <li key={i} className="space-y-2 rounded-xl border border-line p-4">
            <div className="flex items-center justify-between gap-2">
              <span className="text-sm font-semibold text-muted">Question {i + 1}</span>
              <div className="flex gap-1">
                <Button size="sm" variant="ghost" disabled={i === 0} onClick={() => move(i, -1)} aria-label={`Monter la question ${i + 1}`} icon={<ArrowUp className="size-4" aria-hidden />} />
                <Button size="sm" variant="ghost" disabled={i === items.length - 1} onClick={() => move(i, 1)} aria-label={`Descendre la question ${i + 1}`} icon={<ArrowDown className="size-4" aria-hidden />} />
                <Button size="sm" variant="ghost" onClick={() => setItems(items.filter((_, j) => j !== i))} aria-label={`Supprimer la question ${i + 1}`} icon={<Trash2 className="size-4" aria-hidden />} />
              </div>
            </div>
            <Field label="Question">{({ id }) => <Input id={id} value={it.question} maxLength={200} onChange={(e) => setItems(items.map((x, j) => (j === i ? { ...x, question: e.target.value } : x)))} />}</Field>
            <Field label="Réponse">{({ id }) => <Textarea id={id} rows={3} maxLength={2000} value={it.answer} onChange={(e) => setItems(items.map((x, j) => (j === i ? { ...x, answer: e.target.value } : x)))} />}</Field>
          </li>
        ))}
      </ol>
    </Panel>
  );
}
