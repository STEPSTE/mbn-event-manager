import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { useForm, useWatch, type Resolver, type UseFormReturn } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import {
  ArrowLeft, ArrowRight, BadgeCheck, Banknote, Building2, Check, CreditCard, FileUp, GraduationCap, Hourglass,
  Info, Landmark, Smartphone, Users,
} from 'lucide-react';
import { formatCents } from '@shared/format.ts';
import { MAX_PROOF_BYTES } from '@shared/proof-file.ts';
import { PaymentInstructionsPanel } from '@/components/PaymentInstructionsPanel';
import { Alert, Badge, Button, Checkbox, Field, Input, Select, Spinner, Textarea } from '@/components/ui';
import { callFunction, rpc } from '@/lib/api';
import { cn } from '@/lib/cn';
import { env } from '@/lib/env';
import { AppError, errorCode, errorMessage } from '@/lib/errors';
import type { CreateBookingResult, PaymentMethod, PublicCategory, PublicEvent, PublicPass } from '@/lib/types';
import { usePublicEvent } from '../PublicEventContext';
import { bookingWindowText } from '../eventText';
import { bookingStepSchema, toBookingPayload, type BookingFormValues } from '../booking/schema';

const STEPS = ['Profil et pass', 'Participants', 'Récapitulatif et paiement'] as const;
type Step = 1 | 2 | 3;

const METHOD_ICONS: Record<PaymentMethod, typeof CreditCard> = {
  wero: Smartphone,
  paypal: CreditCard,
  bank_transfer: Landmark,
  cash: Banknote,
};

export interface ConfirmationState {
  result: CreateBookingResult;
  email: string;
  passName: string;
  categoryLabel: string;
  participants: string[];
  proof: 'uploaded' | 'failed' | null;
  proofError?: string;
}

export function BookingPage() {
  const { data, loading, error, reload } = usePublicEvent();
  if (loading && !data) return <Spinner className="py-32" />;
  if (error) {
    return (
      <div className="container-page py-16">
        <Alert tone="error" title="Chargement impossible" action={<Button variant="secondary" onClick={() => void reload()}>Réessayer</Button>}>
          {errorMessage(error)}
        </Alert>
      </div>
    );
  }
  if (!data || data.booking_state !== 'open') {
    return (
      <div className="container-page max-w-2xl py-16">
        <h1 className="text-3xl font-semibold">Réservation</h1>
        <Alert tone="info" className="mt-6">
          {data ? bookingWindowText(data.booking_state, data.event) : 'La billetterie ouvrira prochainement.'}
        </Alert>
      </div>
    );
  }
  return <BookingWizard pub={data} onBooked={() => void reload()} />;
}

function BookingWizard({ pub, onBooked }: { pub: PublicEvent; onBooked: () => void }) {
  const navigate = useNavigate();
  const [step, setStep] = useState<Step>(1);
  const stepRef = useRef<Step>(1);
  const startedAt = useRef(Date.now());
  const headingRef = useRef<HTMLHeadingElement>(null);
  const [submitError, setSubmitError] = useState<AppError | null>(null);
  const [proofFile, setProofFile] = useState<File | null>(null);
  const [proofError, setProofError] = useState<string | null>(null);

  // Validation de l'étape courante uniquement (schéma dynamique selon profil et pass)
  const resolver: Resolver<BookingFormValues> = (values, context, options) => {
    const stepResolver = zodResolver(bookingStepSchema(stepRef.current, values) as never) as unknown as Resolver<BookingFormValues>;
    return stepResolver(values, context, options);
  };

  const form = useForm<BookingFormValues>({
    resolver,
    mode: 'onTouched',
    defaultValues: {
      category: '',
      ticket_type_id: '',
      seats_count: 1,
      accept_waitlist: false,
      p1: { first_name: '', last_name: '', email: '', email_confirm: '', phone: '', institution: '', campus: '', class_name: '', job_title: '' },
      p2: { first_name: '', last_name: '', category: 'guest', email: '', institution: '', class_name: '', job_title: '' },
      payment_method: '',
      transaction_reference: '',
      comment: '',
      consent: false,
      website: '',
    },
  });

  const values = useWatch({ control: form.control }) as BookingFormValues;
  const category = pub.categories.find((c) => c.code === values.category);
  const pass = category?.passes.find((p) => p.id === values.ticket_type_id);

  useEffect(() => {
    stepRef.current = step;
    headingRef.current?.focus();
  }, [step]);

  async function next() {
    const ok = await form.trigger();
    if (ok) setStep((s) => Math.min(3, s + 1) as Step);
  }

  const submit = form.handleSubmit(async (v) => {
    setSubmitError(null);
    setProofError(null);
    try {
      const result = await rpc<CreateBookingResult>('create_booking', {
        p_payload: toBookingPayload(v, startedAt.current, env.eventSlug),
      });
      let proof: ConfirmationState['proof'] = null;
      let proofMsg: string | undefined;
      if (proofFile && result.status === 'pending') {
        try {
          const fd = new FormData();
          fd.set('reference', result.reference);
          fd.set('token', result.tracking_token);
          fd.set('file', proofFile);
          if (v.transaction_reference) fd.set('transaction_reference', v.transaction_reference);
          await callFunction('submit-payment-proof', fd);
          proof = 'uploaded';
        } catch (e) {
          proof = 'failed';
          proofMsg = errorMessage(e);
        }
      }
      const state: ConfirmationState = {
        result,
        email: v.p1.email.trim(),
        passName: pass?.name ?? '',
        categoryLabel: category?.label ?? '',
        participants: [
          `${v.p1.first_name} ${v.p1.last_name}`,
          ...(v.seats_count === 2 && v.p2 ? [`${v.p2.first_name} ${v.p2.last_name}`] : []),
        ],
        proof,
        proofError: proofMsg,
      };
      onBooked();
      navigate('/reservation/confirmee', { state, replace: true });
    } catch (e) {
      setSubmitError(e instanceof AppError ? e : new AppError('UNKNOWN'));
      if (errorCode(e) === 'NO_SEATS_AVAILABLE') onBooked();
    }
  });

  return (
    <div className="container-page max-w-3xl py-10 sm:py-14">
      <p className="eyebrow text-gold-dark">{pub.event.name}</p>
      <h1 className="mt-2 text-3xl font-semibold sm:text-4xl">Réserver ma place</h1>

      <ol className="mt-8 grid grid-cols-3 gap-2" aria-label="Étapes de la réservation">
        {STEPS.map((label, i) => {
          const n = (i + 1) as Step;
          const state = n < step ? 'done' : n === step ? 'current' : 'todo';
          return (
            <li key={label} aria-current={state === 'current' ? 'step' : undefined} className="flex flex-col gap-2">
              <span className={cn('h-1.5 rounded-full', state === 'todo' ? 'bg-night/10' : state === 'done' ? 'bg-forest' : 'bg-burgundy')} />
              <span className={cn('flex items-center gap-1.5 text-xs font-semibold sm:text-sm', state === 'todo' ? 'text-muted' : 'text-night')}>
                {state === 'done' ? <Check className="size-4 text-forest" aria-hidden /> : <span aria-hidden>{n}.</span>}
                <span className="truncate">{label}</span>
                {state === 'done' && <span className="sr-only">(terminée)</span>}
              </span>
            </li>
          );
        })}
      </ol>

      <form onSubmit={(e) => { e.preventDefault(); if (step < 3) void next(); else void submit(); }} noValidate className="mt-8">
        {/* Champ piège anti-robots (invisible pour les utilisateurs) */}
        <div aria-hidden="true" className="absolute -left-[9999px] h-0 w-0 overflow-hidden">
          <label>Site web<input type="text" tabIndex={-1} autoComplete="off" {...form.register('website')} /></label>
        </div>

        <h2 ref={headingRef} tabIndex={-1} className="text-2xl font-semibold outline-none">
          {step}. {STEPS[step - 1]}
        </h2>

        {step === 1 && <StepProfile pub={pub} form={form} />}
        {step === 2 && <StepParticipants pub={pub} form={form} />}
        {step === 3 && (
          <StepRecap
            pub={pub} form={form} pass={pass} category={category}
            proofFile={proofFile} setProofFile={setProofFile} proofError={proofError} setProofError={setProofError}
          />
        )}

        {submitError && (
          <Alert tone="error" className="mt-6" title="La réservation n’a pas pu être enregistrée"
            action={errorCode(submitError) === 'NO_SEATS_AVAILABLE' && !values.accept_waitlist ? (
              <Button variant="secondary" onClick={() => { form.setValue('accept_waitlist', true); void submit(); }}>
                M’inscrire sur la liste d’attente
              </Button>
            ) : undefined}>
            {submitError.message}
          </Alert>
        )}

        <div className="mt-8 flex flex-col-reverse gap-3 border-t border-line pt-6 sm:flex-row sm:justify-between">
          {step > 1 ? (
            <Button variant="secondary" onClick={() => setStep((s) => (s - 1) as Step)} icon={<ArrowLeft className="size-4" aria-hidden />}>
              Étape précédente
            </Button>
          ) : <span />}
          {step < 3 ? (
            <Button type="submit" icon={<ArrowRight className="size-4" aria-hidden />} className="flex-row-reverse">
              Continuer
            </Button>
          ) : (
            <Button type="submit" size="lg" loading={form.formState.isSubmitting}>
              {values.accept_waitlist ? 'M’inscrire sur la liste d’attente' : 'Confirmer ma réservation'}
            </Button>
          )}
        </div>
      </form>
    </div>
  );
}

// ------------------------------------------------------------- Étape 1 ----
function ChoiceCard({ selected, disabled, onSelect, children, name, value, label }: {
  selected: boolean; disabled?: boolean; onSelect: () => void; children: ReactNode; name: string; value: string; label: string;
}) {
  return (
    <label
      className={cn(
        'relative flex cursor-pointer flex-col rounded-2xl border-2 bg-white p-5 transition-colors focus-within:ring-2 focus-within:ring-burgundy/40',
        selected ? 'border-burgundy shadow-[var(--shadow-card)]' : 'border-line hover:border-night/25',
        disabled && 'cursor-not-allowed opacity-60 hover:border-line',
      )}
    >
      <input type="radio" name={name} value={value} checked={selected} disabled={disabled} onChange={onSelect} className="sr-only" aria-label={label} />
      {selected && <span className="absolute top-4 right-4 flex size-6 items-center justify-center rounded-full bg-burgundy text-white"><Check className="size-4" aria-hidden /></span>}
      {children}
    </label>
  );
}

function StepProfile({ pub, form }: { pub: PublicEvent; form: UseFormReturn<BookingFormValues> }) {
  const values = useWatch({ control: form.control });
  const errors = form.formState.errors;
  const category = pub.categories.find((c) => c.code === values.category);

  function selectPass(p: PublicPass, waitlist: boolean) {
    form.setValue('ticket_type_id', p.id, { shouldValidate: true });
    form.setValue('seats_count', p.seats_count);
    form.setValue('accept_waitlist', waitlist);
  }

  return (
    <div className="mt-6 space-y-8">
      <fieldset>
        <legend className="text-base font-semibold">Je suis…</legend>
        <div className="mt-3 grid gap-4 sm:grid-cols-2" role="radiogroup">
          {pub.categories.map((c) => (
            <ChoiceCard
              key={c.code} name="category" value={c.code} label={c.label} selected={values.category === c.code}
              onSelect={() => {
                form.setValue('category', c.code as 'student' | 'staff', { shouldValidate: true });
                form.setValue('ticket_type_id', '');
                form.setValue('accept_waitlist', false);
                form.setValue('p2.category', c.code === 'staff' ? 'staff' : 'student');
              }}
            >
              {c.code === 'staff' ? <Building2 className="size-7 text-burgundy" aria-hidden /> : <GraduationCap className="size-7 text-burgundy" aria-hidden />}
              <span className="mt-3 text-lg font-semibold">{c.label}</span>
              {c.description && <span className="mt-1 text-sm text-muted">{c.description}</span>}
              {c.requires_verification && (
                <span className="mt-3 inline-flex items-center gap-1.5 text-xs font-medium text-gold-dark">
                  <BadgeCheck className="size-4" aria-hidden /> Appartenance vérifiée par un gestionnaire
                </span>
              )}
            </ChoiceCard>
          ))}
        </div>
        {errors.category && <p className="mt-2 text-sm text-red-700" role="alert">{errors.category.message}</p>}
      </fieldset>

      {category && <PassChoice category={category} values={values as BookingFormValues} onSelect={selectPass} currency={pub.event.currency} />}
      {errors.ticket_type_id && <p className="text-sm text-red-700" role="alert">{errors.ticket_type_id.message}</p>}

      <Alert tone="info">
        Les places sont attribuées automatiquement par l’organisation (salle, table et place). Elles vous seront communiquées avec vos billets, après validation du paiement.
      </Alert>
    </div>
  );
}

function PassChoice({ category, values, onSelect, currency }: {
  category: PublicCategory; values: BookingFormValues; onSelect: (p: PublicPass, waitlist: boolean) => void; currency: string;
}) {
  return (
    <fieldset>
      <legend className="text-base font-semibold">Mon pass</legend>
      <div className="mt-3 grid gap-4 sm:grid-cols-2" role="radiogroup">
        {category.passes.map((p) => {
          const selected = values.ticket_type_id === p.id;
          return (
            <div key={p.id} className="flex flex-col gap-2">
              <ChoiceCard name="pass" value={p.id} label={`${p.name} — ${formatCents(p.price_cents, currency)}`}
                selected={selected} disabled={!p.available && !(selected && values.accept_waitlist)} onSelect={() => onSelect(p, false)}>
                <span className="flex items-center gap-2">
                  {p.seats_count === 2 ? <Users className="size-5 text-burgundy" aria-hidden /> : <GraduationCap className="size-5 text-burgundy" aria-hidden />}
                  <span className="text-lg font-semibold">{p.name}</span>
                </span>
                <span className="mt-2 font-display text-3xl font-semibold text-burgundy">{formatCents(p.price_cents, currency)}</span>
                <span className="mt-2 text-sm text-muted">
                  {p.seats_count === 2
                    ? 'Pour 2 personnes placées côte à côte, à la même table. 2 billets nominatifs.'
                    : 'Pour 1 personne. 1 billet nominatif.'}
                </span>
                {!p.available && (
                  <span className="mt-3"><Badge tone="warning">{p.seats_count === 2 ? 'Plus de places adjacentes' : 'Complet'}</Badge></span>
                )}
                {selected && values.accept_waitlist && <span className="mt-3"><Badge tone="info" icon={<Hourglass className="size-3" aria-hidden />}>Liste d’attente</Badge></span>}
              </ChoiceCard>
              {!p.available && !(selected && values.accept_waitlist) && (
                <Button variant="ghost" size="sm" onClick={() => onSelect(p, true)} className="self-start text-burgundy">
                  M’inscrire sur liste d’attente pour ce pass
                </Button>
              )}
            </div>
          );
        })}
      </div>
      {values.accept_waitlist && (
        <Alert tone="warning" className="mt-4" title="Inscription sur liste d’attente">
          Aucune place compatible n’est disponible pour le moment. Si une place se libère, vous recevrez un e-mail avec les instructions de paiement. N’effectuez aucun paiement avant cette confirmation.
        </Alert>
      )}
    </fieldset>
  );
}

// ------------------------------------------------------------- Étape 2 ----
function StepParticipants({ pub, form }: { pub: PublicEvent; form: UseFormReturn<BookingFormValues> }) {
  const { register, formState: { errors } } = form;
  const values = useWatch({ control: form.control });
  const isStudent = values.category === 'student';
  const e1 = errors.p1;
  const e2 = errors.p2;

  return (
    <div className="mt-6 space-y-8">
      <fieldset className="card p-5 sm:p-6">
        <legend className="sr-only">Participant principal</legend>
        <h3 className="font-sans text-lg font-semibold" aria-hidden>Participant principal</h3>
        <p className="text-sm text-muted">Il reçoit les e-mails de la réservation et le lien de suivi.</p>
        <div className="mt-5 grid gap-4 sm:grid-cols-2">
          <Field label="Prénom" required error={e1?.first_name?.message}>
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} autoComplete="given-name" {...register('p1.first_name')} />}
          </Field>
          <Field label="Nom" required error={e1?.last_name?.message}>
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} autoComplete="family-name" {...register('p1.last_name')} />}
          </Field>
          <Field label="Adresse e-mail" required error={e1?.email?.message}>
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} type="email" inputMode="email" autoComplete="email" {...register('p1.email')} />}
          </Field>
          <Field label="Confirmation de l’adresse e-mail" required error={e1?.email_confirm?.message}>
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} type="email" inputMode="email" autoComplete="off" onPaste={(ev) => ev.preventDefault()} {...register('p1.email_confirm')} />}
          </Field>
          <Field label="Téléphone" required error={e1?.phone?.message} hint="Utilisé uniquement en cas de besoin le jour de l’événement.">
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} type="tel" inputMode="tel" autoComplete="tel" {...register('p1.phone')} />}
          </Field>
          <Field label="École ou établissement" required error={e1?.institution?.message}>
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} autoComplete="organization" {...register('p1.institution')} />}
          </Field>
          <Field label="Campus" error={e1?.campus?.message}>
            {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('p1.campus')} />}
          </Field>
          {isStudent ? (
            <Field label="Classe ou formation" required error={e1?.class_name?.message}>
              {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('p1.class_name')} />}
            </Field>
          ) : (
            <Field label="Fonction ou service" required error={e1?.job_title?.message}>
              {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} autoComplete="organization-title" {...register('p1.job_title')} />}
            </Field>
          )}
        </div>
      </fieldset>

      {values.seats_count === 2 && (
        <fieldset className="card p-5 sm:p-6">
          <legend className="sr-only">Second participant</legend>
          <h3 className="font-sans text-lg font-semibold" aria-hidden>Second participant</h3>
          <p className="text-sm text-muted">Il recevra son propre billet. Vous serez placés côte à côte.</p>
          <div className="mt-5 grid gap-4 sm:grid-cols-2">
            <Field label="Prénom" required error={e2?.first_name?.message}>
              {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('p2.first_name')} />}
            </Field>
            <Field label="Nom" required error={e2?.last_name?.message}>
              {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('p2.last_name')} />}
            </Field>
            <Field label="Profil" required error={e2?.category?.message}>
              {(a) => (
                <Select id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('p2.category')}>
                  {pub.partner_categories.map((c) => <option key={c.code} value={c.code}>{c.label}</option>)}
                </Select>
              )}
            </Field>
            <Field label="Adresse e-mail" error={e2?.email?.message} hint="Facultatif : pour lui envoyer directement son billet.">
              {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} type="email" inputMode="email" {...register('p2.email')} />}
            </Field>
            {values.p2?.category !== 'guest' && (
              <Field label="École ou établissement" error={e2?.institution?.message}>
                {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('p2.institution')} />}
              </Field>
            )}
            {values.p2?.category === 'student' && (
              <Field label="Classe ou formation" error={e2?.class_name?.message}>
                {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('p2.class_name')} />}
              </Field>
            )}
            {values.p2?.category === 'staff' && (
              <Field label="Fonction ou service" error={e2?.job_title?.message}>
                {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('p2.job_title')} />}
              </Field>
            )}
          </div>
        </fieldset>
      )}
      <p className="flex items-start gap-2 text-sm text-muted">
        <Info className="mt-0.5 size-4 shrink-0" aria-hidden />
        Les informations demandées servent uniquement à l’organisation de l’événement (billets, placement, contrôle des entrées).
      </p>
    </div>
  );
}

// ------------------------------------------------------------- Étape 3 ----
function StepRecap({ pub, form, pass, category, proofFile, setProofFile, proofError, setProofError }: {
  pub: PublicEvent; form: UseFormReturn<BookingFormValues>; pass?: PublicPass; category?: PublicCategory;
  proofFile: File | null; setProofFile: (f: File | null) => void; proofError: string | null; setProofError: (s: string | null) => void;
}) {
  const { register, formState: { errors } } = form;
  const values = useWatch({ control: form.control }) as BookingFormValues;
  const method = pub.payment_methods.find((m) => m.code === values.payment_method);
  const [paidAlready, setPaidAlready] = useState(false);
  const participants = useMemo(() => [
    `${values.p1.first_name} ${values.p1.last_name}`,
    ...(values.seats_count === 2 && values.p2 ? [`${values.p2.first_name} ${values.p2.last_name}`] : []),
  ], [values]);

  return (
    <div className="mt-6 space-y-8">
      <section className="card overflow-hidden" aria-label="Récapitulatif">
        <div className="bg-night px-5 py-4 text-white">
          <p className="text-sm text-gold">{category?.label}</p>
          <p className="font-display text-xl">{pass?.name}</p>
        </div>
        <dl className="divide-y divide-line px-5">
          <div className="flex justify-between gap-4 py-3"><dt className="text-sm text-muted">Participant(s)</dt><dd className="text-right text-sm font-medium">{participants.join(' · ')}</dd></div>
          <div className="flex justify-between gap-4 py-3"><dt className="text-sm text-muted">E-mail</dt><dd className="text-sm font-medium break-all">{values.p1.email}</dd></div>
          <div className="flex justify-between gap-4 py-3"><dt className="text-sm text-muted">Placement</dt><dd className="text-right text-sm font-medium">Attribué par l’organisation</dd></div>
          <div className="flex items-center justify-between gap-4 py-4">
            <dt className="font-semibold">Total</dt>
            <dd className="font-display text-2xl font-semibold text-burgundy">{pass ? formatCents(pass.price_cents, pub.event.currency) : '—'}</dd>
          </div>
        </dl>
      </section>

      <fieldset>
        <legend className="text-base font-semibold">{values.accept_waitlist ? 'Moyen de paiement envisagé' : 'Moyen de paiement'}</legend>
        {pub.payment_methods.length === 0 && <Alert tone="warning" className="mt-3">Aucun moyen de paiement n’est encore configuré. Merci de réessayer plus tard.</Alert>}
        <div className="mt-3 grid gap-3 sm:grid-cols-2" role="radiogroup">
          {pub.payment_methods.map((m) => {
            const Icon = METHOD_ICONS[m.code];
            const selected = values.payment_method === m.code;
            return (
              <ChoiceCard key={m.code} name="payment_method" value={m.code} label={m.label} selected={selected}
                onSelect={() => form.setValue('payment_method', m.code, { shouldValidate: true })}>
                <span className="flex items-center gap-3">
                  <Icon className="size-6 text-burgundy" aria-hidden />
                  <span className="font-semibold">{m.label}</span>
                </span>
              </ChoiceCard>
            );
          })}
        </div>
        {errors.payment_method && <p className="mt-2 text-sm text-red-700" role="alert">{errors.payment_method.message}</p>}
      </fieldset>

      {method && !values.accept_waitlist && (
        <section aria-label="Instructions de paiement" className="space-y-3">
          <h3 className="font-sans text-base font-semibold">Instructions — {method.label}</h3>
          <PaymentInstructionsPanel instructions={method} />
          <p className="text-sm text-muted">
            Votre référence de réservation s’affichera à l’étape suivante et vous sera envoyée par e-mail : indiquez-la avec votre paiement.
            Vos places sont bloquées pendant {pub.event.hold_duration_hours} heures. Chaque paiement est vérifié manuellement par l’équipe.
          </p>
        </section>
      )}

      {!values.accept_waitlist && (
        <section className="rounded-2xl border border-line bg-white p-5">
          <Checkbox label="J’ai déjà effectué mon paiement" checked={paidAlready} onChange={(e) => setPaidAlready(e.target.checked)} />
          {paidAlready && (
            <div className="mt-4 grid gap-4">
              <Field label="Référence de la transaction" hint="Facultatif : numéro ou libellé de l’opération." error={errors.transaction_reference?.message}>
                {(a) => <Input id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} {...register('transaction_reference')} />}
              </Field>
              <Field label="Justificatif de paiement" hint="Facultatif — PDF, JPEG, PNG, WebP ou HEIC, 5 Mo maximum." error={proofError ?? undefined}>
                {(a) => (
                  <div className="flex flex-wrap items-center gap-3">
                    <input
                      id={a.id} aria-describedby={a.describedBy} type="file"
                      accept="application/pdf,image/jpeg,image/png,image/webp,image/heic,.heic"
                      className="block w-full cursor-pointer text-sm file:mr-3 file:cursor-pointer file:rounded-lg file:border-0 file:bg-burgundy-50 file:px-4 file:py-2.5 file:font-semibold file:text-burgundy"
                      onChange={(ev) => {
                        const f = ev.target.files?.[0] ?? null;
                        if (f && f.size > MAX_PROOF_BYTES) {
                          setProofError('Le fichier dépasse la taille maximale de 5 Mo.');
                          setProofFile(null);
                          ev.target.value = '';
                          return;
                        }
                        setProofError(null);
                        setProofFile(f);
                      }}
                    />
                    {proofFile && <span className="flex items-center gap-1 text-sm text-forest"><FileUp className="size-4" aria-hidden />{proofFile.name}</span>}
                  </div>
                )}
              </Field>
              <p className="text-xs text-muted">Un justificatif ne valide pas automatiquement le paiement : il est vérifié par l’équipe.</p>
            </div>
          )}
        </section>
      )}

      <Field label="Commentaire" hint="Facultatif — information utile à l’organisation." error={errors.comment?.message}>
        {(a) => <Textarea id={a.id} aria-describedby={a.describedBy} invalid={a.invalid} maxLength={1000} {...register('comment')} />}
      </Field>

      <div className="rounded-2xl bg-ivory-200/60 p-5">
        <Checkbox
          {...register('consent')}
          aria-invalid={Boolean(errors.consent) || undefined}
          label={<>
            J’accepte les <Link to="/conditions" target="_blank" className="font-semibold text-burgundy underline underline-offset-2">conditions de participation</Link> et
            la <Link to="/confidentialite" target="_blank" className="font-semibold text-burgundy underline underline-offset-2">politique de confidentialité</Link>,
            et je certifie l’exactitude des informations fournies.
          </>}
        />
        {errors.consent && <p className="mt-2 text-sm text-red-700" role="alert">{errors.consent.message}</p>}
      </div>
    </div>
  );
}
