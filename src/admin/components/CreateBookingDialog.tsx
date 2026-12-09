// Réservation saisie par l'équipe (guichet, inscription pour un tiers).
// Le placement reste automatique : aucun choix de siège n'est proposé ici non
// plus ; un déplacement ultérieur se fait depuis le plan de placement.
import { useState } from 'react';
import { useForm, useWatch } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { Alert, Button, Checkbox, Dialog, Field, Input, Select, Spinner, Textarea } from '@/components/ui';
import { rpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { useAsync } from '@/lib/useAsync';
import type { PublicEvent } from '@/lib/types';
import { formatCents } from '@shared/format.ts';
import { EMAIL_RE, NAME_RE, PHONE_RE } from '@/public/booking/schema';
import { useAdmin } from '../AdminContext';
import { METHOD_LABEL } from '../lib/labels';

const name = (label: string) => z.string().trim().min(1, `${label} obligatoire.`).max(80).regex(NAME_RE, `${label} : caractères non autorisés.`);
const opt = z.string().trim().max(120).optional();

const schema = z.object({
  category: z.enum(['student', 'staff']),
  ticket_type_id: z.string().min(1, 'Choisissez un pass.'),
  payment_method: z.enum(['wero', 'paypal', 'bank_transfer', 'cash']),
  mark_paid: z.boolean(),
  transaction_reference: opt,
  category_verified: z.boolean(),
  accept_waitlist: z.boolean(),
  comment: z.string().trim().max(1000).optional(),
  p1: z.object({
    first_name: name('Prénom'),
    last_name: name('Nom'),
    email: z.string().trim().min(1, 'E-mail obligatoire.').regex(EMAIL_RE, 'E-mail invalide.'),
    phone: z.string().trim().min(1, 'Téléphone obligatoire.').regex(PHONE_RE, 'Téléphone invalide.'),
    institution: z.string().trim().min(1, 'Établissement obligatoire.').max(120),
    campus: opt,
    detail: opt,
  }),
  p2: z.object({
    first_name: z.string().trim().max(80),
    last_name: z.string().trim().max(80),
    category: z.enum(['student', 'staff', 'guest']),
    email: z.string().trim().max(254),
    institution: opt,
    detail: opt,
  }),
});
type Values = z.infer<typeof schema>;

export function CreateBookingDialog({ eventId, eventSlug, onClose, onCreated }: {
  eventId: string; eventSlug: string; onClose: () => void; onCreated: (bookingId: string) => void;
}) {
  const { can } = useAdmin();
  const pub = useAsync(() => rpc<PublicEvent>('get_public_event', { p_slug: eventSlug }), [eventSlug]);
  const [error, setError] = useState<string | null>(null);
  const form = useForm<Values>({
    resolver: zodResolver(schema),
    defaultValues: {
      category: 'student', ticket_type_id: '', payment_method: 'cash', mark_paid: false, transaction_reference: '',
      category_verified: false, accept_waitlist: false, comment: '',
      p1: { first_name: '', last_name: '', email: '', phone: '', institution: '', campus: '', detail: '' },
      p2: { first_name: '', last_name: '', category: 'student', email: '', institution: '', detail: '' },
    },
  });
  const { register, formState: { errors, isSubmitting } } = form;
  const category = useWatch({ control: form.control, name: 'category' });
  const typeId = useWatch({ control: form.control, name: 'ticket_type_id' });
  const p2cat = useWatch({ control: form.control, name: 'p2.category' });
  const passes = pub.data?.categories.find((c) => c.code === category)?.passes ?? [];
  const pass = passes.find((p) => p.id === typeId);
  const couple = pass?.seats_count === 2;

  const submit = form.handleSubmit(async (v) => {
    setError(null);
    if (couple && (!v.p2.first_name || !v.p2.last_name || !NAME_RE.test(v.p2.first_name) || !NAME_RE.test(v.p2.last_name))) {
      form.setError('p2.first_name', { message: 'Nom et prénom du second participant obligatoires.' });
      return;
    }
    if (couple && v.p2.email && !EMAIL_RE.test(v.p2.email)) {
      form.setError('p2.email', { message: 'E-mail invalide.' });
      return;
    }
    const detail = (cat: string, d?: string) => ({
      class_name: cat === 'student' ? d?.trim() || null : null,
      job_title: cat === 'staff' ? d?.trim() || null : null,
    });
    const participants: Array<Record<string, unknown>> = [{
      first_name: v.p1.first_name, last_name: v.p1.last_name, email: v.p1.email, phone: v.p1.phone,
      institution: v.p1.institution, campus: v.p1.campus || null, ...detail(v.category, v.p1.detail),
    }];
    if (couple) {
      participants.push({
        first_name: v.p2.first_name, last_name: v.p2.last_name, category: v.p2.category, email: v.p2.email || null,
        institution: v.p2.institution || null, ...detail(v.p2.category, v.p2.detail),
      });
    }
    try {
      const res = await rpc<{ booking_id: string }>('admin_create_booking', {
        p_event_id: eventId,
        p_payload: {
          category: v.category, ticket_type_id: v.ticket_type_id, payment_method: v.payment_method, participants,
          accept_waitlist: v.accept_waitlist, comment: v.comment || null, transaction_reference: v.transaction_reference || null,
          mark_paid: v.mark_paid, category_verified: v.category === 'staff' && v.category_verified,
        },
      });
      onCreated(res.booking_id);
    } catch (e) {
      setError(errorMessage(e));
    }
  });

  return (
    <Dialog open onClose={onClose} size="xl" title="Nouvelle réservation"
      description="Saisie par l’équipe (guichet, réservation pour un tiers). Le placement est attribué automatiquement."
      footer={<>
        <Button variant="secondary" onClick={onClose}>Annuler</Button>
        <Button onClick={submit} loading={isSubmitting} disabled={!pub.data}>Créer la réservation</Button>
      </>}>
      {!pub.data ? <Spinner /> : (
        <form onSubmit={submit} noValidate className="space-y-6">
          <fieldset className="grid gap-4 sm:grid-cols-3">
            <legend className="mb-2 text-sm font-semibold text-night">Pass</legend>
            <Field label="Catégorie" required>
              {({ id }) => (
                <Select id={id} {...register('category', { onChange: () => form.setValue('ticket_type_id', '') })}>
                  <option value="student">Étudiant</option>
                  <option value="staff">Membre de l’administration</option>
                </Select>
              )}
            </Field>
            <Field label="Pass" required error={errors.ticket_type_id?.message}>
              {({ id, invalid, describedBy }) => (
                <Select id={id} invalid={invalid} aria-describedby={describedBy} {...register('ticket_type_id')}>
                  <option value="">Choisir…</option>
                  {passes.map((p) => (
                    <option key={p.id} value={p.id}>{p.name} — {formatCents(p.price_cents)}{!p.available ? ' (complet)' : ''}</option>
                  ))}
                </Select>
              )}
            </Field>
            <Field label="Moyen de paiement" required>
              {({ id }) => (
                <Select id={id} {...register('payment_method')}>
                  {Object.entries(METHOD_LABEL).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
                </Select>
              )}
            </Field>
          </fieldset>
          {pass && !pass.available && (
            <Alert tone="warning">
              Plus de place compatible pour ce pass. Cochez « Inscrire en liste d’attente » pour enregistrer la demande.
            </Alert>
          )}

          <fieldset className="grid gap-4 sm:grid-cols-2">
            <legend className="mb-2 text-sm font-semibold text-night">Participant principal</legend>
            <Field label="Prénom" required error={errors.p1?.first_name?.message}>{({ id, invalid }) => <Input id={id} invalid={invalid} autoComplete="off" {...register('p1.first_name')} />}</Field>
            <Field label="Nom" required error={errors.p1?.last_name?.message}>{({ id, invalid }) => <Input id={id} invalid={invalid} autoComplete="off" {...register('p1.last_name')} />}</Field>
            <Field label="E-mail" required error={errors.p1?.email?.message}>{({ id, invalid }) => <Input id={id} type="email" invalid={invalid} autoComplete="off" {...register('p1.email')} />}</Field>
            <Field label="Téléphone" required error={errors.p1?.phone?.message}>{({ id, invalid }) => <Input id={id} type="tel" invalid={invalid} autoComplete="off" {...register('p1.phone')} />}</Field>
            <Field label="Établissement" required error={errors.p1?.institution?.message}>{({ id, invalid }) => <Input id={id} invalid={invalid} {...register('p1.institution')} />}</Field>
            <Field label="Campus">{({ id }) => <Input id={id} {...register('p1.campus')} />}</Field>
            <Field label={category === 'student' ? 'Classe ou formation' : 'Fonction ou service'} required>
              {({ id }) => <Input id={id} {...register('p1.detail')} />}
            </Field>
          </fieldset>

          {couple && (
            <fieldset className="grid gap-4 sm:grid-cols-2">
              <legend className="mb-2 text-sm font-semibold text-night">Second participant (pass couple)</legend>
              <Field label="Prénom" required error={errors.p2?.first_name?.message}>{({ id, invalid }) => <Input id={id} invalid={invalid} {...register('p2.first_name')} />}</Field>
              <Field label="Nom" required>{({ id }) => <Input id={id} {...register('p2.last_name')} />}</Field>
              <Field label="Catégorie" required>
                {({ id }) => (
                  <Select id={id} {...register('p2.category')}>
                    {(pub.data?.partner_categories ?? []).map((c) => <option key={c.code} value={c.code}>{c.label}</option>)}
                  </Select>
                )}
              </Field>
              <Field label="E-mail (facultatif)" error={errors.p2?.email?.message}>{({ id, invalid }) => <Input id={id} type="email" invalid={invalid} {...register('p2.email')} />}</Field>
              <Field label="Établissement">{({ id }) => <Input id={id} {...register('p2.institution')} />}</Field>
              {p2cat !== 'guest' && (
                <Field label={p2cat === 'student' ? 'Classe ou formation' : 'Fonction ou service'}>{({ id }) => <Input id={id} {...register('p2.detail')} />}</Field>
              )}
            </fieldset>
          )}

          <fieldset className="space-y-3">
            <legend className="mb-2 text-sm font-semibold text-night">Options</legend>
            {can('payments.validate') && <Checkbox label="Paiement encaissé immédiatement (la réservation sera confirmée et les billets émis)" {...register('mark_paid')} />}
            <Field label="Référence de transaction (facultative)">{({ id }) => <Input id={id} {...register('transaction_reference')} />}</Field>
            {category === 'staff' && <Checkbox label="Appartenance à l’administration vérifiée par moi" {...register('category_verified')} />}
            <Checkbox label="Inscrire en liste d’attente si aucune place n’est disponible" {...register('accept_waitlist')} />
            <Field label="Commentaire (visible dans la fiche)">{({ id }) => <Textarea id={id} rows={2} {...register('comment')} />}</Field>
          </fieldset>
          {error && <Alert tone="error">{error}</Alert>}
        </form>
      )}
    </Dialog>
  );
}
