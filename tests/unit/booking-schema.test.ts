import { describe, expect, it } from 'vitest';
import { bookingStepSchema, participant1For, phoneSchema, toBookingPayload, type BookingFormValues } from '@/public/booking/schema';

const p1 = {
  first_name: 'Léa', last_name: 'Dupont-Martin', email: 'lea@example.org', email_confirm: 'LEA@example.org',
  phone: '+33 6 12 34 56 78', institution: 'MBN Business School', campus: 'Lyon', class_name: 'Bachelor 3', job_title: '',
};

function values(over: Partial<BookingFormValues> = {}): BookingFormValues {
  return {
    category: 'student', ticket_type_id: 'tt-1', seats_count: 1, accept_waitlist: false, p1: { ...p1 },
    payment_method: 'wero', transaction_reference: '', comment: '', consent: true, website: '', ...over,
  };
}

describe('formulaire de réservation — étape 1', () => {
  it('exige un profil et un pass', () => {
    const r = bookingStepSchema(1, {}).safeParse({ category: '', ticket_type_id: '', seats_count: 1, accept_waitlist: false });
    expect(r.success).toBe(false);
    const paths = r.error!.issues.map((i) => i.path[0]);
    expect(paths).toEqual(expect.arrayContaining(['category', 'ticket_type_id']));
  });
  it('n’accepte que les profils Étudiant et Administration à la réservation publique', () => {
    expect(bookingStepSchema(1, {}).safeParse({ category: 'guest', ticket_type_id: 'x', seats_count: 1, accept_waitlist: false }).success).toBe(false);
    expect(bookingStepSchema(1, {}).safeParse({ category: 'staff', ticket_type_id: 'x', seats_count: 2, accept_waitlist: false }).success).toBe(true);
  });
});

describe('formulaire de réservation — participants', () => {
  it('accepte un participant valide (confirmation d’e-mail insensible à la casse)', () => {
    expect(participant1For('student').safeParse(p1).success).toBe(true);
  });
  it('signale des adresses e-mail différentes', () => {
    const r = participant1For('student').safeParse({ ...p1, email_confirm: 'autre@example.org' });
    expect(r.success).toBe(false);
    expect(r.error!.issues[0].path).toEqual(['email_confirm']);
  });
  it('exige la classe pour un étudiant et la fonction pour l’administration', () => {
    expect(participant1For('student').safeParse({ ...p1, class_name: '' }).success).toBe(false);
    expect(participant1For('staff').safeParse({ ...p1, job_title: '' }).success).toBe(false);
    expect(participant1For('staff').safeParse({ ...p1, class_name: '', job_title: 'Scolarité' }).success).toBe(true);
  });
  it('refuse les caractères non autorisés dans les noms', () => {
    expect(participant1For('student').safeParse({ ...p1, last_name: '<script>' }).success).toBe(false);
    expect(participant1For('student').safeParse({ ...p1, first_name: 'Zoë-Anaïs' }).success).toBe(true);
  });
  it('valide les numéros de téléphone', () => {
    expect(phoneSchema.safeParse('06 12 34 56 78').success).toBe(true);
    expect(phoneSchema.safeParse('+33 (0)6 12-34-56-78').success).toBe(true);
    expect(phoneSchema.safeParse('12').success).toBe(false);
    expect(phoneSchema.safeParse('appelez-moi').success).toBe(false);
  });
  it('exige le second participant uniquement pour un pass Couple', () => {
    const solo = bookingStepSchema(2, { category: 'student', seats_count: 1 }).safeParse({ p1 });
    expect(solo.success).toBe(true);
    const couple = bookingStepSchema(2, { category: 'student', seats_count: 2 }).safeParse({ p1 });
    expect(couple.success).toBe(false);
  });
});

describe('formulaire de réservation — récapitulatif', () => {
  it('exige le consentement et un moyen de paiement', () => {
    const v = values({ consent: false, payment_method: '' });
    const r = bookingStepSchema(3, v).safeParse(v);
    expect(r.success).toBe(false);
    expect(r.error!.issues.map((i) => i.path[0])).toEqual(expect.arrayContaining(['consent', 'payment_method']));
  });
});

describe('charge utile de réservation', () => {
  it('ne contient aucun choix de siège', () => {
    const payload = toBookingPayload(values(), 123, 'gala');
    const keys = JSON.stringify(payload);
    expect(keys).not.toMatch(/seat_id|seat_code|table|room/);
  });
  it('n’envoie que les champs propres à la catégorie', () => {
    const student = toBookingPayload(values({ p1: { ...p1, job_title: 'ignoré' } }), 0, null);
    expect(student.participants[0]).toMatchObject({ class_name: 'Bachelor 3', job_title: null });
    const staff = toBookingPayload(values({ category: 'staff', p1: { ...p1, job_title: 'Scolarité' } }), 0, null);
    expect(staff.participants[0]).toMatchObject({ class_name: null, job_title: 'Scolarité' });
  });
  it('ajoute le second participant pour un pass Couple seulement', () => {
    const p2 = { first_name: 'Hugo', last_name: 'Petit', category: 'student' as const, email: '', institution: '', class_name: 'M1', job_title: '' };
    expect(toBookingPayload(values({ seats_count: 1, p2 }), 0, null).participants).toHaveLength(1);
    const couple = toBookingPayload(values({ seats_count: 2, p2 }), 0, null);
    expect(couple.participants).toHaveLength(2);
    expect(couple.participants[1]).toMatchObject({ first_name: 'Hugo', email: null, class_name: 'M1' });
  });
  it('nettoie les espaces superflus', () => {
    const payload = toBookingPayload(values({ p1: { ...p1, first_name: '  Léa ', email: ' lea@example.org ' } }), 0, null);
    expect(payload.participants[0]).toMatchObject({ first_name: 'Léa', email: 'lea@example.org' });
  });
});
