// Schéma de validation du formulaire de réservation (miroir des contrôles
// serveur : la base revalide systématiquement chaque champ).
import { z } from 'zod';

export const NAME_RE = /^[\p{L}\s'’.-]+$/u;
export const EMAIL_RE = /^[A-Z0-9._%+'-]+@[A-Z0-9.-]+\.[A-Z]{2,}$/i;
export const PHONE_RE = /^\+?[0-9 ().-]{6,24}$/;

const name = (label: string) => z.string().trim()
  .min(1, `${label} obligatoire.`)
  .max(80, `${label} : 80 caractères maximum.`)
  .regex(NAME_RE, `${label} : lettres, espaces, apostrophes et tirets uniquement.`);

const optionalText = (max: number) => z.string().trim().max(max, `${max} caractères maximum.`).optional().or(z.literal(''));

export const phoneSchema = z.string().trim()
  .min(1, 'Numéro de téléphone obligatoire.')
  .regex(PHONE_RE, 'Numéro de téléphone invalide.')
  .refine((v) => { const n = v.replace(/\D/g, '').length; return n >= 6 && n <= 15; }, 'Numéro de téléphone invalide.');

export const participant1Schema = z.object({
  first_name: name('Prénom'),
  last_name: name('Nom'),
  email: z.string().trim().min(1, 'Adresse e-mail obligatoire.').max(254).regex(EMAIL_RE, 'Adresse e-mail invalide.'),
  email_confirm: z.string().trim(),
  phone: phoneSchema,
  institution: z.string().trim().min(1, 'École ou établissement obligatoire.').max(120),
  campus: optionalText(120),
  class_name: optionalText(120),
  job_title: optionalText(120),
});

export const participant2Schema = z.object({
  first_name: name('Prénom'),
  last_name: name('Nom'),
  category: z.enum(['student', 'staff', 'guest']),
  email: z.string().trim().max(254).regex(EMAIL_RE, 'Adresse e-mail invalide.').optional().or(z.literal('')),
  institution: optionalText(120),
  class_name: optionalText(120),
  job_title: optionalText(120),
});

export const PAYMENT_METHODS = ['wero', 'paypal', 'bank_transfer', 'cash'] as const;

export interface BookingFormValues {
  category: 'student' | 'staff' | '';
  ticket_type_id: string;
  seats_count: 1 | 2;
  accept_waitlist: boolean;
  p1: z.infer<typeof participant1Schema>;
  p2?: z.infer<typeof participant2Schema>;
  payment_method: (typeof PAYMENT_METHODS)[number] | '';
  transaction_reference?: string;
  comment?: string;
  consent: boolean;
  website?: string;
}

const required = (label: string) => z.string().trim().min(1, `${label} obligatoire.`).max(120, '120 caractères maximum.');

/** Participant principal : champs conditionnels selon le profil. */
export function participant1For(category: BookingFormValues['category']) {
  return participant1Schema
    .extend({
      class_name: category === 'student' ? required('Classe ou formation') : optionalText(120),
      job_title: category === 'staff' ? required('Fonction ou service') : optionalText(120),
    })
    .refine((p) => p.email.trim().toLowerCase() === p.email_confirm.trim().toLowerCase(), {
      path: ['email_confirm'],
      message: 'Les deux adresses e-mail ne correspondent pas.',
    });
}

const step1 = z.object({
  category: z.enum(['student', 'staff'], { message: 'Choisissez votre profil.' }),
  ticket_type_id: z.string().min(1, 'Choisissez un pass.'),
  seats_count: z.union([z.literal(1), z.literal(2)]),
  accept_waitlist: z.boolean(),
});

/** Schéma de l'étape courante (les étapes suivantes ne bloquent pas). */
export function bookingStepSchema(step: 1 | 2 | 3, values: Partial<BookingFormValues>) {
  const participants = {
    p1: participant1For(values.category ?? ''),
    p2: values.seats_count === 2 ? participant2Schema : z.any().optional(),
  };
  if (step === 1) return step1;
  if (step === 2) return z.object(participants);
  return step1.extend({
    ...participants,
    payment_method: z.enum(PAYMENT_METHODS, { message: 'Choisissez un moyen de paiement.' }),
    transaction_reference: optionalText(120),
    comment: optionalText(1000),
    consent: z.boolean().refine((v) => v, 'Vous devez accepter les conditions pour continuer.'),
    website: z.string().optional(),
  });
}

/** Charge utile envoyée à create_booking (aucun choix de siège possible). */
export function toBookingPayload(v: BookingFormValues, startedAt: number, eventSlug: string | null) {
  const p1 = {
    first_name: v.p1.first_name.trim(),
    last_name: v.p1.last_name.trim(),
    email: v.p1.email.trim(),
    phone: v.p1.phone.trim(),
    institution: v.p1.institution.trim(),
    campus: v.p1.campus?.trim() || null,
    class_name: v.category === 'student' ? v.p1.class_name?.trim() || null : null,
    job_title: v.category === 'staff' ? v.p1.job_title?.trim() || null : null,
  };
  const participants: Array<Record<string, unknown>> = [p1];
  if (v.seats_count === 2 && v.p2) {
    participants.push({
      first_name: v.p2.first_name.trim(),
      last_name: v.p2.last_name.trim(),
      category: v.p2.category,
      email: v.p2.email?.trim() || null,
      institution: v.p2.institution?.trim() || null,
      class_name: v.p2.category === 'student' ? v.p2.class_name?.trim() || null : null,
      job_title: v.p2.category === 'staff' ? v.p2.job_title?.trim() || null : null,
    });
  }
  return {
    event_slug: eventSlug,
    category: v.category,
    ticket_type_id: v.ticket_type_id,
    payment_method: v.payment_method,
    participants,
    accept_waitlist: v.accept_waitlist,
    transaction_reference: v.transaction_reference?.trim() || null,
    comment: v.comment?.trim() || null,
    consent: v.consent,
    website: v.website ?? '',
    started_at: startedAt,
  };
}
