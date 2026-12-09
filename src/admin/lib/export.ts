// Exports CSV, Excel (XLSX) et PDF des tableaux et rapports.
// Les bibliothèques lourdes (exceljs, pdf-lib) sont chargées à la demande.
import { downloadBytes } from '@/lib/download';

export interface ExportColumn { key: string; label: string }
export type ExportRow = Record<string, unknown>;

function cellText(v: unknown): string {
  if (v === null || v === undefined) return '';
  if (typeof v === 'boolean') return v ? 'Oui' : 'Non';
  if (typeof v === 'number') return String(v).replace('.', ',');
  return String(v);
}

/**
 * Neutralise les formules (injection CSV / DDE) : une cellule commençant par
 * = + - @ ou une tabulation est préfixée d'une apostrophe.
 */
export function safeCell(v: unknown): string {
  const s = cellText(v);
  return /^[=+\-@\t\r]/.test(s) && !/^-?\d+(,\d+)?$/.test(s) ? `'${s}` : s;
}

/** CSV compatible Excel français : séparateur « ; », BOM UTF-8, CRLF. */
export function toCsv(columns: ExportColumn[], rows: ExportRow[]): string {
  const esc = (s: string) => (/[";\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s);
  const lines = [columns.map((c) => esc(c.label)).join(';')];
  for (const r of rows) lines.push(columns.map((c) => esc(safeCell(r[c.key]))).join(';'));
  return '﻿' + lines.join('\r\n') + '\r\n';
}

export function fileStamp(d = new Date()): string {
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}`;
}

export function exportCsv(name: string, columns: ExportColumn[], rows: ExportRow[]): void {
  downloadBytes(toCsv(columns, rows), `${name}-${fileStamp()}.csv`, 'text/csv;charset=utf-8');
}

export async function exportXlsx(name: string, title: string, columns: ExportColumn[], rows: ExportRow[]): Promise<void> {
  const { default: ExcelJS } = await import('exceljs');
  const wb = new ExcelJS.Workbook();
  wb.creator = 'MBN Event Manager';
  wb.created = new Date();
  const ws = wb.addWorksheet(title.slice(0, 31).replace(/[\\/?*[\]:]/g, ' '), {
    views: [{ state: 'frozen', ySplit: 1 }],
  });
  ws.columns = columns.map((c) => ({ header: c.label, key: c.key, width: Math.min(45, Math.max(10, c.label.length + 4)) }));
  for (const r of rows) {
    ws.addRow(Object.fromEntries(columns.map((c) => {
      const v = r[c.key];
      return [c.key, typeof v === 'number' ? v : safeCell(v)];
    })));
  }
  const header = ws.getRow(1);
  header.font = { bold: true, color: { argb: 'FFFFFFFF' } };
  header.fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: 'FF101828' } };
  header.alignment = { vertical: 'middle' };
  ws.autoFilter = { from: { row: 1, column: 1 }, to: { row: 1, column: columns.length } };
  // Largeur ajustée au contenu (bornée)
  columns.forEach((c, i) => {
    const max = rows.reduce((m, r) => Math.max(m, cellText(r[c.key]).length), c.label.length);
    ws.getColumn(i + 1).width = Math.min(50, Math.max(10, max + 2));
  });
  const buffer = await wb.xlsx.writeBuffer();
  downloadBytes(buffer as ArrayBuffer, `${name}-${fileStamp()}.xlsx`, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
}

/** Tableau PDF paginé (A4 paysage), en-tête aux couleurs MBN. */
export async function buildTablePdf(title: string, subtitle: string, columns: ExportColumn[], rows: ExportRow[]): Promise<Uint8Array> {
  const [{ PDFDocument, StandardFonts, rgb }, { toWinAnsi }] = await Promise.all([
    import('pdf-lib'),
    import('@shared/ticket-pdf.ts'),
  ]);
  const doc = await PDFDocument.create();
  doc.setTitle(toWinAnsi(title));
  doc.setCreator('MBN Event Manager');
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const W = 841.89;
  const H = 595.28;
  const M = 32;
  const size = 8;
  const rowH = 15;
  const night = rgb(0x10 / 255, 0x18 / 255, 0x28 / 255);
  const gold = rgb(0xd4 / 255, 0xaf / 255, 0x67 / 255);
  const zebra = rgb(0xfa / 255, 0xf7 / 255, 0xf2 / 255);
  const text = rgb(0.12, 0.14, 0.18);

  // Largeurs : proportionnelles à la longueur moyenne du contenu
  const weights = columns.map((c) => {
    const sample = rows.slice(0, 200);
    const avg = sample.length ? sample.reduce((s, r) => s + Math.min(40, cellText(r[c.key]).length), 0) / sample.length : 0;
    return Math.max(c.label.length * 0.8, avg, 4);
  });
  const total = weights.reduce((a, b) => a + b, 0);
  const widths = weights.map((w) => (w / total) * (W - 2 * M));

  const fit = (value: string, width: number, f = font) => {
    let s = toWinAnsi(value);
    if (f.widthOfTextAtSize(s, size) <= width - 6) return s;
    while (s.length > 1 && f.widthOfTextAtSize(s + '...', size) > width - 6) s = s.slice(0, -1);
    return s + '...';
  };

  let page = doc.addPage([W, H]);
  let y = H;
  const pages: typeof page[] = [];
  const drawHeader = (first: boolean) => {
    pages.push(page);
    page.drawRectangle({ x: 0, y: H - (first ? 64 : 34), width: W, height: first ? 64 : 34, color: night });
    page.drawRectangle({ x: 0, y: H - (first ? 66 : 36), width: W, height: 2, color: gold });
    if (first) {
      page.drawText(toWinAnsi(title), { x: M, y: H - 32, size: 16, font: bold, color: rgb(1, 1, 1) });
      page.drawText(toWinAnsi(subtitle), { x: M, y: H - 50, size: 9, font, color: gold });
      y = H - 86;
    } else {
      page.drawText(toWinAnsi(title), { x: M, y: H - 22, size: 10, font: bold, color: rgb(1, 1, 1) });
      y = H - 54;
    }
    // Ligne d'en-tête du tableau
    let x = M;
    page.drawRectangle({ x: M, y: y - 4, width: W - 2 * M, height: rowH, color: rgb(0.93, 0.9, 0.85) });
    columns.forEach((c, i) => {
      page.drawText(fit(c.label, widths[i], bold), { x: x + 3, y, size, font: bold, color: night });
      x += widths[i];
    });
    y -= rowH;
  };
  drawHeader(true);
  rows.forEach((r, idx) => {
    if (y < M + 20) {
      page = doc.addPage([W, H]);
      drawHeader(false);
    }
    if (idx % 2 === 1) page.drawRectangle({ x: M, y: y - 4, width: W - 2 * M, height: rowH, color: zebra });
    let x = M;
    columns.forEach((c, i) => {
      page.drawText(fit(cellText(r[c.key]), widths[i]), { x: x + 3, y, size, font, color: text });
      x += widths[i];
    });
    y -= rowH;
  });
  if (rows.length === 0) page.drawText('Aucune donnee.', { x: M, y, size: 10, font, color: text });
  pages.forEach((p, i) => {
    const label = `Page ${i + 1} / ${pages.length}  -  ${rows.length} ligne(s)`;
    p.drawText(label, { x: W - M - font.widthOfTextAtSize(label, 7), y: 14, size: 7, font, color: rgb(0.45, 0.45, 0.5) });
    p.drawText('Document confidentiel - donnees personnelles', { x: M, y: 14, size: 7, font, color: rgb(0.45, 0.45, 0.5) });
  });
  return doc.save();
}

export async function exportPdf(name: string, title: string, subtitle: string, columns: ExportColumn[], rows: ExportRow[]): Promise<void> {
  const bytes = await buildTablePdf(title, subtitle, columns, rows);
  downloadBytes(bytes, `${name}-${fileStamp()}.pdf`, 'application/pdf');
}
