// Génération des billets PDF (une page A4 par billet, QR code vectoriel).
// Fonctionne dans Deno (Edge Function d'envoi) et dans le navigateur
// (téléchargement depuis la page billet). Le QR code ne contient qu'un jeton
// opaque et révocable : « MBNT1.<jeton> ». Aucune donnée personnelle.
import { PDFDocument, StandardFonts, rgb, degrees } from 'pdf-lib';
import type { PDFFont, PDFPage, RGB } from 'pdf-lib';
import { create as createQr } from 'qrcode';
import { formatDate, formatTime } from './format.ts';
import type { TicketDocument } from './types.ts';

export const QR_PREFIX = 'MBNT1.';

export function ticketQrPayload(token: string): string {
  return QR_PREFIX + token;
}

export function ticketFileName(ticket: Pick<TicketDocument, 'reference'>): string {
  return `billet-${ticket.reference}.pdf`;
}

function hex(color: string): RGB {
  const n = parseInt(color.replace('#', ''), 16);
  return rgb(((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255);
}

const C = {
  night: hex('#101828'),
  burgundy: hex('#701D35'),
  gold: hex('#D4AF67'),
  ivory: hex('#FAF7F2'),
  green: hex('#164B3C'),
  muted: hex('#5B6472'),
  border: hex('#EADFCD'),
  white: rgb(1, 1, 1),
};

// Les polices standard PDF utilisent l'encodage WinAnsi : les caractères
// absents sont translittérés (ex. « ł » → « l ») pour ne jamais échouer.
const WIN_ANSI_EXTRA = new Set('€‚ƒ„…†‡ˆ‰Š‹ŒŽ‘’“”•–—˜™š›œžŸ');
const TRANSLIT: Record<string, string> = {
  'ł': 'l', 'Ł': 'L', 'đ': 'd', 'Đ': 'D', 'ı': 'i', 'ħ': 'h', 'Ħ': 'H', 'ŀ': 'l', 'Ŀ': 'L',
  ' ': ' ', ' ': ' ', ' ': ' ', '‑': '-', '−': '-', '…': '…',
};

export function toWinAnsi(input: string | null | undefined): string {
  let out = '';
  for (const ch of String(input ?? '')) {
    const code = ch.codePointAt(0) ?? 0;
    if ((code >= 0x20 && code <= 0x7e) || (code >= 0xa0 && code <= 0xff) || WIN_ANSI_EXTRA.has(ch)) {
      out += ch;
      continue;
    }
    if (ch === '\n' || ch === '\t') {
      out += ' ';
      continue;
    }
    if (TRANSLIT[ch]) {
      out += TRANSLIT[ch];
      continue;
    }
    const base = ch.normalize('NFD').replace(/[̀-ͯ]/g, '');
    out += base && [...base].every((c) => (c.codePointAt(0) ?? 0) < 0x100) ? base : '?';
  }
  return out;
}

function wrap(text: string, font: PDFFont, size: number, maxWidth: number, maxLines = 6): string[] {
  const words = toWinAnsi(text).split(/\s+/).filter(Boolean);
  const lines: string[] = [];
  let line = '';
  for (const w of words) {
    const candidate = line ? `${line} ${w}` : w;
    if (font.widthOfTextAtSize(candidate, size) <= maxWidth) {
      line = candidate;
    } else {
      if (line) lines.push(line);
      line = w;
      while (font.widthOfTextAtSize(line, size) > maxWidth && line.length > 1) {
        // mot trop long (ex. adresse e-mail) : coupure forcée
        let cut = line.length - 1;
        while (cut > 1 && font.widthOfTextAtSize(line.slice(0, cut), size) > maxWidth) cut--;
        lines.push(line.slice(0, cut));
        line = line.slice(cut);
      }
    }
    if (lines.length >= maxLines) break;
  }
  if (line && lines.length < maxLines) lines.push(line);
  return lines;
}

function fit(text: string, font: PDFFont, maxSize: number, minSize: number, maxWidth: number): number {
  let size = maxSize;
  while (size > minSize && font.widthOfTextAtSize(text, size) > maxWidth) size -= 0.5;
  return size;
}

/** Dessine un QR code vectoriel (modules fusionnés par lignes). */
function drawQr(page: PDFPage, payload: string, x: number, y: number, size: number) {
  const qr = createQr(payload, { errorCorrectionLevel: 'M' });
  const n = qr.modules.size;
  const quiet = 4;
  const cell = size / (n + quiet * 2);
  page.drawRectangle({ x, y, width: size, height: size, color: C.white });
  for (let row = 0; row < n; row++) {
    let col = 0;
    while (col < n) {
      if (!qr.modules.get(row, col)) {
        col++;
        continue;
      }
      const start = col;
      while (col < n && qr.modules.get(row, col)) col++;
      page.drawRectangle({
        x: x + (quiet + start) * cell,
        y: y + size - (quiet + row + 1) * cell,
        width: (col - start) * cell + 0.05,
        height: cell + 0.05,
        color: C.night,
      });
    }
  }
}

interface Fonts {
  regular: PDFFont;
  bold: PDFFont;
  serif: PDFFont;
  serifBold: PDFFont;
}

function label(page: PDFPage, fonts: Fonts, text: string, x: number, y: number) {
  page.drawText(toWinAnsi(text.toUpperCase()), { x, y, size: 7.5, font: fonts.bold, color: C.burgundy });
}

function drawTicketPage(pdf: PDFDocument, fonts: Fonts, t: TicketDocument, opts: TicketPdfOptions) {
  const page = pdf.addPage([595.28, 841.89]);
  const { width } = page.getSize();
  const tz = t.event.timezone || 'Europe/Paris';
  const s = t.snapshot ?? {};
  const margin = 40;
  const cardW = width - margin * 2;
  const cardTop = 800;
  const cardH = 420;
  const cardY = cardTop - cardH;

  // Carte
  page.drawRectangle({ x: margin, y: cardY, width: cardW, height: cardH, color: C.white, borderColor: C.border, borderWidth: 1 });

  // Bandeau
  const bandH = 88;
  page.drawRectangle({ x: margin, y: cardTop - bandH, width: cardW, height: bandH, color: C.night });
  page.drawText(toWinAnsi((t.event.organization_name ?? '').toUpperCase()), {
    x: margin + 24, y: cardTop - 30, size: 9, font: fonts.bold, color: C.gold,
  });
  const title = toWinAnsi(t.event.name);
  page.drawText(title, {
    x: margin + 24, y: cardTop - 62, size: fit(title, fonts.serifBold, 26, 14, cardW - 200), font: fonts.serifBold, color: C.white,
  });
  page.drawText('BILLET NOMINATIF', { x: margin + cardW - 140, y: cardTop - 30, size: 9, font: fonts.bold, color: C.gold });
  page.drawRectangle({ x: margin + 24, y: cardTop - bandH + 12, width: 56, height: 2, color: C.gold });

  // Colonne gauche : participant, événement, placement
  const leftX = margin + 24;
  const leftW = cardW - 24 - 210;
  let y = cardTop - bandH - 34;

  label(page, fonts, 'Participant', leftX, y);
  y -= 22;
  const name = toWinAnsi(s.participant_name ?? '');
  page.drawText(name, { x: leftX, y, size: fit(name, fonts.serifBold, 22, 12, leftW), font: fonts.serifBold, color: C.night });
  y -= 18;
  const cat = [s.category_label, s.pass_name].filter(Boolean).join(' · ');
  page.drawText(toWinAnsi(cat), { x: leftX, y, size: 11, font: fonts.regular, color: C.muted });

  y -= 32;
  label(page, fonts, 'Date et heure', leftX, y);
  y -= 16;
  const date = formatDate(t.event.starts_at, tz);
  const time = formatTime(t.event.starts_at, tz);
  const doors = formatTime(t.event.doors_open_at, tz);
  page.drawText(toWinAnsi(date ? `${date.charAt(0).toUpperCase()}${date.slice(1)}${time ? ` à ${time}` : ''}` : 'Date à confirmer'), {
    x: leftX, y, size: 11.5, font: fonts.bold, color: C.night,
  });
  if (doors) {
    y -= 15;
    page.drawText(toWinAnsi(`Ouverture des portes : ${doors}`), { x: leftX, y, size: 10, font: fonts.regular, color: C.muted });
  }

  y -= 28;
  label(page, fonts, 'Lieu', leftX, y);
  y -= 16;
  page.drawText(toWinAnsi(t.event.venue_name || 'Lieu à confirmer'), { x: leftX, y, size: 11.5, font: fonts.bold, color: C.night });
  if (t.event.address) {
    for (const line of wrap(t.event.address, fonts.regular, 10, leftW, 2)) {
      y -= 14;
      page.drawText(line, { x: leftX, y, size: 10, font: fonts.regular, color: C.muted });
    }
  }

  // Placement mis en valeur
  y -= 30;
  const boxH = 58;
  page.drawRectangle({ x: leftX, y: y - boxH + 14, width: leftW, height: boxH, color: C.ivory, borderColor: C.gold, borderWidth: 1 });
  const cols: Array<[string, string]> = [
    ['Salle', s.room_name ?? 'À confirmer'],
    [s.table_kind === 'row' ? 'Rang' : 'Table', s.table_label ?? '-'],
    ['Place', s.seat_number != null ? String(s.seat_number) : '-'],
  ];
  const colW = leftW / 3;
  cols.forEach(([k, v], i) => {
    label(page, fonts, k, leftX + 12 + i * colW, y);
    const val = toWinAnsi(v);
    page.drawText(val, {
      x: leftX + 12 + i * colW, y: y - 26, size: fit(val, fonts.serifBold, 18, 9, colW - 18), font: fonts.serifBold, color: C.night,
    });
  });
  if (s.seat_code) {
    page.drawText(toWinAnsi(`Siège ${s.seat_code}`), { x: leftX, y: y - boxH + 2, size: 8, font: fonts.regular, color: C.muted });
  }

  // Colonne droite : QR code
  const qrSize = 176;
  const qrX = margin + cardW - qrSize - 20;
  const qrY = cardTop - bandH - 24 - qrSize;
  if (t.token && t.status === 'active') {
    drawQr(page, ticketQrPayload(t.token), qrX, qrY, qrSize);
  } else {
    page.drawRectangle({ x: qrX, y: qrY, width: qrSize, height: qrSize, color: C.ivory, borderColor: C.border, borderWidth: 1 });
    page.drawText('QR code indisponible', { x: qrX + 30, y: qrY + qrSize / 2, size: 10, font: fonts.regular, color: C.muted });
  }
  const ref = toWinAnsi(t.reference);
  page.drawText(ref, {
    x: qrX + (qrSize - fonts.bold.widthOfTextAtSize(ref, 11)) / 2, y: qrY - 18, size: 11, font: fonts.bold, color: C.night,
  });
  const ver = toWinAnsi(`Version ${t.version}${t.booking_reference ? ` · Réservation ${t.booking_reference}` : ''}`);
  page.drawText(ver, {
    x: qrX + (qrSize - fonts.regular.widthOfTextAtSize(ver, 8)) / 2, y: qrY - 31, size: 8, font: fonts.regular, color: C.muted,
  });

  // Pied de carte
  const footH = 34;
  page.drawRectangle({ x: margin, y: cardY, width: cardW, height: footH, color: C.burgundy });
  page.drawText(toWinAnsi('Valable pour une seule entrée — présentez ce QR code à l’accueil, sur téléphone ou imprimé.'), {
    x: margin + 24, y: cardY + 13, size: 9, font: fonts.regular, color: C.white,
  });

  // Statut non valide : filigrane
  if (t.status !== 'active') {
    page.drawText(t.status === 'revoked' ? 'BILLET RÉVOQUÉ' : 'BILLET ANNULÉ', {
      x: margin + 60, y: cardY + 120, size: 46, font: fonts.bold, color: C.burgundy, opacity: 0.25, rotate: degrees(20),
    });
  }

  // Informations pratiques sous la carte
  let iy = cardY - 36;
  const infoW = cardW;
  const info: string[] = [
    'Ce billet est personnel et nominatif. Une pièce d’identité peut être demandée à l’entrée.',
    'Toute nouvelle version de ce billet annule automatiquement les versions précédentes : seule la plus récente est acceptée.',
  ];
  if (t.event.dress_code) info.push(`Tenue : ${t.event.dress_code}`);
  if (t.event.access_conditions) info.push(`Conditions d’accès : ${t.event.access_conditions}`);
  if (t.event.contact_email) info.push(`Contact : ${t.event.contact_email}`);
  if (opts.siteUrl && t.token && t.status === 'active') {
    info.push(`Billet en ligne : ${opts.siteUrl.replace(/\/+$/, '')}/billet/${t.token}`);
  }
  page.drawText('INFORMATIONS PRATIQUES', { x: margin, y: iy, size: 9, font: fonts.bold, color: C.burgundy });
  iy -= 18;
  for (const para of info) {
    for (const line of wrap(para, fonts.regular, 9.5, infoW, 4)) {
      page.drawText(line, { x: margin, y: iy, size: 9.5, font: fonts.regular, color: C.night });
      iy -= 13.5;
    }
    iy -= 4;
  }

  // Ligne de découpe
  page.drawLine({ start: { x: margin, y: 60 }, end: { x: width - margin, y: 60 }, thickness: 0.5, color: C.border, dashArray: [4, 4] });
  page.drawText(toWinAnsi(`${t.event.organization_name ?? ''} — ${t.event.name}`), {
    x: margin, y: 44, size: 8, font: fonts.regular, color: C.muted,
  });
}

export interface TicketPdfOptions {
  siteUrl?: string;
  title?: string;
}

/** Un PDF contenant un billet par page. */
export async function buildTicketsPdf(tickets: TicketDocument[], opts: TicketPdfOptions = {}): Promise<Uint8Array> {
  const pdf = await PDFDocument.create();
  pdf.setTitle(toWinAnsi(opts.title ?? (tickets.length === 1 ? `Billet ${tickets[0].reference}` : 'Billets')));
  pdf.setAuthor(toWinAnsi(tickets[0]?.event.organization_name ?? 'MBN Event Manager'));
  pdf.setCreator('MBN Event Manager');
  pdf.setProducer('MBN Event Manager');
  pdf.setCreationDate(new Date());
  const fonts: Fonts = {
    regular: await pdf.embedFont(StandardFonts.Helvetica),
    bold: await pdf.embedFont(StandardFonts.HelveticaBold),
    serif: await pdf.embedFont(StandardFonts.TimesRoman),
    serifBold: await pdf.embedFont(StandardFonts.TimesRomanBold),
  };
  for (const t of tickets) drawTicketPage(pdf, fonts, t, opts);
  return await pdf.save();
}
