import { describe, expect, it } from 'vitest';
import { extractTicketToken, ticketQrPayload } from '@shared/ticket-token.ts';
import { safeCell, toCsv } from '@/admin/lib/export';
import { defaultTableSize, seatPositions, type TableShape } from '@/admin/lib/geometry';
import { isoToZonedInput, tzOffsetMinutes, zonedInputToIso } from '@/admin/lib/tz';
import { parseEuros, centsToInput } from '@/admin/components/common';

describe('exports CSV', () => {
  it('neutralise les formules (injection CSV)', () => {
    for (const v of ['=SUM(A1:A2)', '+33612', '-2+3', '@cmd', '\t=1']) expect(safeCell(v).startsWith("'")).toBe(true);
  });
  it('laisse intacts les nombres et le texte ordinaire', () => {
    expect(safeCell(-12.5)).toBe('-12,5');
    expect(safeCell('-12,5')).toBe('-12,5');
    expect(safeCell('Dupont')).toBe('Dupont');
    expect(safeCell(null)).toBe('');
    expect(safeCell(true)).toBe('Oui');
  });
  it('produit un CSV compatible Excel (BOM, « ; », CRLF, guillemets)', () => {
    const csv = toCsv([{ key: 'a', label: 'Nom' }, { key: 'b', label: 'Note' }], [{ a: 'Martin; Paul', b: 'dit "Polo"' }, { a: '=1+1', b: 'ligne\nsuivante' }]);
    expect(csv.charCodeAt(0)).toBe(0xfeff);
    const lines = csv.slice(1).split('\r\n');
    expect(lines[0]).toBe('Nom;Note');
    expect(lines[1]).toBe('"Martin; Paul";"dit ""Polo"""');
    expect(lines[2]).toBe('\'=1+1;"ligne\nsuivante"');
  });
});

describe('montants', () => {
  it('convertit les saisies en centimes', () => {
    expect(parseEuros('8')).toBe(800);
    expect(parseEuros('8,50')).toBe(850);
    expect(parseEuros('10.5 €')).toBe(1050);
    expect(parseEuros('abc')).toBeNull();
    expect(centsToInput(1050)).toBe('10,50');
  });
});

describe('géométrie des plans', () => {
  const dist = (a: { x: number; y: number }, b: { x: number; y: number }) => Math.hypot(a.x - b.x, a.y - b.y);
  it('répartit les sièges d’une table ronde à égale distance du centre', () => {
    const t: TableShape = { kind: 'round', x: 500, y: 400, width: 120, height: 120, rotation: 0, seat_count: 10 };
    const seats = seatPositions(t);
    expect(seats).toHaveLength(10);
    for (const s of seats) expect(dist(s, t)).toBeCloseTo(60 + 22, 0);
    expect(seats[0].y).toBeLessThan(t.y); // siège 1 face à la scène (en haut)
  });
  it('numérote les sièges voisins consécutivement (couples adjacents)', () => {
    for (const kind of ['round', 'rect', 'row'] as const) {
      const size = defaultTableSize(kind, 8);
      const seats = seatPositions({ kind, x: 300, y: 300, ...size, rotation: 0, seat_count: 8 });
      const neighbours = seats.slice(1).map((s, i) => dist(s, seats[i]));
      // la distance entre sièges consécutifs reste inférieure au seuil d'adjacence par défaut (70)
      for (const [i, d] of neighbours.entries()) {
        if (kind === 'rect' && i === 3) continue; // passage d'un côté à l'autre de la table
        expect(d).toBeLessThan(70);
      }
    }
  });
  it('applique la rotation autour du centre sans déformer la table', () => {
    const base: TableShape = { kind: 'row', x: 200, y: 200, width: 400, height: 20, rotation: 0, seat_count: 5 };
    const a = seatPositions(base);
    const b = seatPositions({ ...base, rotation: 90 });
    expect(dist(a[0], a[4])).toBeCloseTo(dist(b[0], b[4]), 1);
    expect(b[0].x).toBeCloseTo(200, 1);
  });
});

describe('fuseau horaire de l’événement', () => {
  it('convertit dans les deux sens en heure d’hiver et d’été', () => {
    expect(zonedInputToIso('2026-12-30T19:00', 'Europe/Paris')).toBe('2026-12-30T18:00:00.000Z');
    expect(zonedInputToIso('2026-07-01T19:00', 'Europe/Paris')).toBe('2026-07-01T17:00:00.000Z');
    expect(isoToZonedInput('2026-12-30T18:00:00Z', 'Europe/Paris')).toBe('2026-12-30T19:00');
    expect(isoToZonedInput('2026-12-30T18:00:00Z', 'America/New_York')).toBe('2026-12-30T13:00');
  });
  it('calcule le décalage du fuseau', () => {
    expect(tzOffsetMinutes(new Date('2026-12-30T18:00:00Z'), 'Europe/Paris')).toBe(60);
    expect(tzOffsetMinutes(new Date('2026-07-01T18:00:00Z'), 'Europe/Paris')).toBe(120);
  });
  it('gère les valeurs vides ou invalides', () => {
    expect(isoToZonedInput(null, 'Europe/Paris')).toBe('');
    expect(zonedInputToIso('', 'Europe/Paris')).toBeNull();
  });
});

describe('lecture des QR codes', () => {
  it('extrait le jeton du contenu du QR code ou d’un lien de billet', () => {
    const token = 'AloqItxtUvwRqpnyzewlFx_II37wdvr_';
    expect(extractTicketToken(ticketQrPayload(token))).toBe(token);
    expect(extractTicketToken(`https://gala.example/billet/${token}`)).toBe(token);
    expect(extractTicketToken(`  ${token}\n`)).toBe(token);
  });
});
