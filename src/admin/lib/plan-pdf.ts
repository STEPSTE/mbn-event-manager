// Export PDF d'un plan de salle : plan dessiné (A4 paysage) + liste des
// occupants par table. Utilisable pour l'impression le jour de l'événement.
import type { RoomPlan } from './types';
import { buildTablePdf } from './export';
import { SEAT_STYLES, seatVisual } from '../components/SeatMap';

function hex(c: string): [number, number, number] {
  const h = c.replace('#', '');
  return [parseInt(h.slice(0, 2), 16) / 255, parseInt(h.slice(2, 4), 16) / 255, parseInt(h.slice(4, 6), 16) / 255];
}

export async function buildRoomPlanPdf(plan: RoomPlan, eventName: string, withNames: boolean): Promise<Uint8Array> {
  const [{ PDFDocument, StandardFonts, rgb, degrees }, { toWinAnsi }] = await Promise.all([
    import('pdf-lib'),
    import('@shared/ticket-pdf.ts'),
  ]);
  const doc = await PDFDocument.create();
  doc.setTitle(toWinAnsi(`Plan ${plan.room.name}`));
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const W = 841.89;
  const H = 595.28;
  const M = 28;
  const page = doc.addPage([W, H]);
  const color = (c: string) => rgb(...hex(c));

  page.drawRectangle({ x: 0, y: H - 50, width: W, height: 50, color: color('#101828') });
  page.drawText(toWinAnsi(`${plan.room.name} — plan de placement`), { x: M, y: H - 30, size: 15, font: bold, color: rgb(1, 1, 1) });
  page.drawText(toWinAnsi(`${eventName} · ${new Date().toLocaleString('fr-FR')}`), { x: M, y: H - 44, size: 8, font, color: color('#D4AF67') });

  // Mise à l'échelle du plan dans la zone disponible
  const areaW = W - 2 * M;
  const areaH = H - 50 - 2 * M - 40;
  const scale = Math.min(areaW / plan.room.plan_width, areaH / plan.room.plan_height);
  const ox = M + (areaW - plan.room.plan_width * scale) / 2;
  const oy = M + 40;
  const X = (x: number) => ox + x * scale;
  const Y = (y: number) => oy + (plan.room.plan_height - y) * scale;
  page.drawRectangle({ x: X(0), y: Y(plan.room.plan_height), width: plan.room.plan_width * scale, height: plan.room.plan_height * scale, borderColor: color('#d6cfc2'), borderWidth: 1 });

  for (const e of plan.layout?.elements ?? []) {
    page.drawRectangle({
      x: X(e.x - e.width / 2), y: Y(e.y + e.height / 2), width: e.width * scale, height: e.height * scale,
      color: color(e.type === 'stage' ? '#101828' : e.type === 'entrance' ? '#164B3C' : '#e7e1d6'),
    });
    if (e.label) {
      const size = Math.max(6, Math.min(12, e.height * scale * 0.5));
      const label = toWinAnsi(e.label);
      page.drawText(label, { x: X(e.x) - font.widthOfTextAtSize(label, size) / 2, y: Y(e.y) - size / 3, size, font: bold, color: e.type === 'stage' ? color('#D4AF67') : rgb(1, 1, 1) });
    }
  }
  for (const t of plan.tables) {
    if (t.kind === 'round') {
      page.drawCircle({ x: X(t.x), y: Y(t.y), size: (t.width / 2) * scale, color: color(t.is_blocked ? '#d9d9d9' : '#efe9de'), borderColor: color('#b9b1a3'), borderWidth: 0.8 });
    } else if (t.kind === 'rect') {
      page.drawRectangle({ x: X(t.x - t.width / 2), y: Y(t.y + t.height / 2), width: t.width * scale, height: t.height * scale,
        color: color('#efe9de'), borderColor: color('#b9b1a3'), borderWidth: 0.8, rotate: degrees(-(t.rotation || 0)) });
    }
    if (t.kind !== 'chair') {
      const size = Math.max(6, 11 * scale * 1.2);
      const lx = t.kind === 'row' ? X(t.x - t.width / 2) - 18 * scale - 6 : X(t.x);
      page.drawText(t.label, { x: lx - bold.widthOfTextAtSize(t.label, size) / 2, y: Y(t.y) - size / 3, size, font: bold, color: color('#101828') });
    }
  }
  const r = Math.max(4, 14 * scale);
  for (const s of plan.seats) {
    const st = SEAT_STYLES[seatVisual(s)];
    page.drawCircle({ x: X(s.x), y: Y(s.y), size: r, color: color(st.fill.startsWith('#') ? st.fill : '#e5e7eb'), borderColor: color(st.stroke), borderWidth: 0.8 });
    const n = String(s.seat_number);
    const size = Math.max(4, r * 0.9);
    page.drawText(n, { x: X(s.x) - font.widthOfTextAtSize(n, size) / 2, y: Y(s.y) - size / 3, size, font: bold, color: color(st.text) });
  }
  // Légende
  let lx = M;
  for (const k of ['free', 'free_admin', 'temporary', 'confirmed', 'present', 'blocked'] as const) {
    const st = SEAT_STYLES[k];
    page.drawCircle({ x: lx + 5, y: M + 8, size: 5, color: color(st.fill), borderColor: color(st.stroke), borderWidth: 0.8 });
    const label = toWinAnsi(st.label);
    page.drawText(label, { x: lx + 14, y: M + 5, size: 7.5, font, color: color('#101828') });
    lx += 24 + font.widthOfTextAtSize(label, 7.5);
  }

  if (withNames) {
    const tableLabel = new Map(plan.tables.map((t) => [t.id, t.label]));
    const rows = [...plan.seats]
      .sort((a, b) => (tableLabel.get(a.table_id) ?? '').localeCompare(tableLabel.get(b.table_id) ?? '') || a.seat_number - b.seat_number)
      .filter((s) => s.occupant)
      .map((s) => ({
        table: tableLabel.get(s.table_id), seat: s.seat_number, code: s.code, name: s.occupant!.name,
        category: s.occupant!.category_label, pass: s.occupant!.pass_name, reference: s.occupant!.reference,
        status: SEAT_STYLES[seatVisual(s)].label,
      }));
    const listBytes = await buildTablePdf(`${plan.room.name} — occupants`, `${eventName} · ${rows.length} participant(s)`, [
      { key: 'table', label: 'Table' }, { key: 'seat', label: 'Place' }, { key: 'code', label: 'Siège' }, { key: 'name', label: 'Participant' },
      { key: 'category', label: 'Catégorie' }, { key: 'pass', label: 'Pass' }, { key: 'reference', label: 'Réservation' }, { key: 'status', label: 'Statut' },
    ], rows);
    const listDoc = await PDFDocument.load(listBytes);
    const pages = await doc.copyPages(listDoc, listDoc.getPageIndices());
    pages.forEach((p) => doc.addPage(p));
  }
  return doc.save();
}
