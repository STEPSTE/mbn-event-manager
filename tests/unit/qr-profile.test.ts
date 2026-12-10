import { describe, expect, it } from 'vitest';
import { bookingUrl, parseProfile, resolveProfile } from '@/public/booking/profile';

function memoryStorage() {
  const m = new Map<string, string>();
  return { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v) };
}

describe('profil via QR code', () => {
  it('reconnaît les deux QR codes et leurs variantes', () => {
    expect(parseProfile('etudiant')).toBe('student');
    expect(parseProfile('Étudiant')).toBe('student');
    expect(parseProfile('administration')).toBe('staff');
    expect(parseProfile('ADMIN')).toBe('staff');
    expect(parseProfile('invité')).toBeNull();
    expect(parseProfile(null)).toBeNull();
  });

  it('mémorise le profil pour la session et donne la priorité à l’URL', () => {
    const st = memoryStorage();
    expect(resolveProfile(new URLSearchParams('profil=etudiant'), st)).toBe('student');
    expect(resolveProfile(new URLSearchParams(''), st)).toBe('student');
    expect(resolveProfile(new URLSearchParams('profil=administration'), st)).toBe('staff');
    expect(resolveProfile(new URLSearchParams('profil=nimportequoi'), st)).toBe('staff');
    expect(resolveProfile(new URLSearchParams(''), null)).toBeNull();
  });

  it('construit les liens imprimés sur les QR codes', () => {
    expect(bookingUrl('https://gala.example.org/', 'student')).toBe('https://gala.example.org/reserver?profil=etudiant');
    expect(bookingUrl('https://gala.example.org', 'staff')).toBe('https://gala.example.org/reserver?profil=administration');
  });
});
