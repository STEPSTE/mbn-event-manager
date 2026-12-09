// Rendu des e-mails transactionnels à partir des modèles modifiables.
//   {{variable}}   → valeur échappée (texte)
//   {{{bloc}}}     → bloc HTML généré par ce module (liste blanche)
// Utilisé par l'Edge Function d'envoi (Deno) et par l'aperçu du back-office.
import { escapeHtml, formatCents, formatDate, formatDateTime, formatTime, placementLabel } from './format.ts';
import { MISSING_DETAILS_MESSAGE, paymentInstructionLines, referenceReminder } from './payment.ts';
import type { EmailContext, EmailParticipant } from './types.ts';

export const BRAND = {
  night: '#101828',
  burgundy: '#701D35',
  gold: '#D4AF67',
  ivory: '#FAF7F2',
  green: '#164B3C',
  muted: '#5B6472',
  border: '#EADFCD',
};

export interface RenderOptions {
  /** URL publique du site (ex. https://gala.mbn.example) — sans barre finale */
  siteUrl: string;
}

export interface RenderedEmail {
  subject: string;
  html: string;
  text: string;
}

/** Blocs autorisés en triple accolade. Tout autre nom est ignoré. */
export const EMAIL_BLOCKS = [
  'participants_block',
  'payment_instructions_block',
  'tracking_button',
  'placement_block',
  'tickets_block',
  'custom_message_block',
] as const;

/** Variables disponibles dans les modèles (documentées dans l'éditeur). */
export const EMAIL_VARIABLES: Record<string, string> = {
  first_name: 'Prénom du destinataire',
  last_name: 'Nom du destinataire',
  full_name: 'Prénom et nom du destinataire',
  reference: 'Référence de la réservation',
  event_name: "Nom de l'événement",
  organization_name: "Nom de l'organisation",
  event_date: "Date de l'événement",
  event_time: "Heure de début",
  doors_time: 'Heure d’ouverture des portes',
  venue: 'Nom du lieu',
  address: 'Adresse',
  dress_code: 'Tenue',
  access_conditions: "Conditions d'accès",
  contact_email: 'E-mail de contact',
  pass_name: 'Nom du pass',
  category_label: 'Catégorie',
  total: 'Montant total',
  amount_due: 'Reste à payer',
  amount_paid: 'Montant encaissé',
  payment_method: 'Moyen de paiement',
  expires_at: 'Date limite de paiement',
  reason: 'Motif (annulation, correction)',
  custom_subject: 'Objet du message libre',
};

const REQUIRES_CONFIRMED = new Set(['payment_validated', 'tickets_resend', 'event_reminder', 'thank_you']);
const REQUIRES_PENDING = new Set(['payment_reminder', 'payment_correction', 'waitlist_offer']);

export interface SkipDecision {
  /** Message enregistré dans l'historique */
  reason: string;
  /** true : simple saut (pas une erreur) ; false : échec à examiner */
  skipped: boolean;
}

/**
 * Garde-fous avant envoi : un message devenu sans objet (réservation annulée
 * entre-temps, modèle désactivé…) n'est pas envoyé.
 */
export function shouldSkip(ctx: EmailContext): SkipDecision | null {
  const code = ctx.job?.template_code ?? '';
  if (!ctx.template) return { reason: 'Modèle introuvable', skipped: false };
  if (!ctx.template.is_active) return { reason: 'SKIPPED: modèle désactivé', skipped: true };
  const b = ctx.booking;
  if (b?.anonymized) return { reason: 'SKIPPED: réservation anonymisée', skipped: true };
  if (b && REQUIRES_CONFIRMED.has(code) && b.status !== 'confirmed') {
    return { reason: `SKIPPED: réservation ${b.status}`, skipped: true };
  }
  if (b && REQUIRES_PENDING.has(code) && b.status !== 'pending') {
    return { reason: `SKIPPED: réservation ${b.status}`, skipped: true };
  }
  if (b && code === 'payment_reminder' && b.amount_due_cents <= 0) {
    return { reason: 'SKIPPED: réservation déjà réglée', skipped: true };
  }
  if (ctx.template.attach_tickets && b?.status === 'confirmed' && REQUIRES_CONFIRMED.has(code) && code !== 'thank_you'
      && ctx.tickets.length === 0) {
    return { reason: 'Aucun billet actif à joindre : vérifier les billets de la réservation', skipped: false };
  }
  if (code === 'custom_message' && !String(ctx.job?.payload?.subject ?? '').trim()) {
    return { reason: 'Message libre sans objet', skipped: false };
  }
  return null;
}

function recipient(ctx: EmailContext): EmailParticipant | undefined {
  const to = ctx.job?.to_email?.toLowerCase();
  return ctx.participants.find((p) => p.email && p.email.toLowerCase() === to) ?? ctx.participants[0];
}

/** Participants visibles pour ce destinataire (un second participant ne voit que lui-même). */
function scopedParticipants(ctx: EmailContext): EmailParticipant[] {
  const ids = ctx.job?.payload?.participant_ids;
  if (Array.isArray(ids) && ids.length > 0) {
    return ctx.participants.filter((p) => ids.includes(p.participant_id));
  }
  return ctx.participants;
}

function isParticipantScope(ctx: EmailContext): boolean {
  return ctx.job?.payload?.scope === 'participant';
}

export function buildVariables(ctx: EmailContext): Record<string, string> {
  const tz = ctx.event.timezone || 'Europe/Paris';
  const b = ctx.booking;
  const r = recipient(ctx);
  const payload = ctx.job?.payload ?? {};
  const currency = b?.currency || ctx.event.currency || 'EUR';
  return {
    first_name: r?.first_name ?? (ctx.job?.to_name?.split(' ')[0] || ''),
    last_name: r?.last_name ?? '',
    full_name: r ? `${r.first_name} ${r.last_name}` : (ctx.job?.to_name ?? ''),
    reference: b?.reference ?? '',
    event_name: ctx.event.name,
    organization_name: ctx.event.organization_name || '',
    event_date: formatDate(ctx.event.starts_at, tz) ?? 'date à confirmer',
    event_time: formatTime(ctx.event.starts_at, tz) ?? 'heure à confirmer',
    doors_time: formatTime(ctx.event.doors_open_at, tz) ?? 'à confirmer',
    venue: ctx.event.venue_name || 'lieu à confirmer',
    address: ctx.event.address || '',
    dress_code: ctx.event.dress_code || 'non précisée',
    access_conditions: ctx.event.access_conditions || '',
    contact_email: ctx.event.contact_email || '',
    pass_name: b?.pass_name ?? '',
    category_label: b?.category_label ?? '',
    total: b ? formatCents(b.total_cents, currency) : '',
    amount_due: b ? formatCents(b.amount_due_cents, currency) : '',
    amount_paid: b ? formatCents(b.amount_paid_cents, currency) : '',
    payment_method: b?.payment_method_label ?? '',
    expires_at: formatDateTime(b?.expires_at, tz) ?? 'date à confirmer',
    reason: String(payload.reason ?? '').trim() || b?.cancel_reason || 'Aucun motif précisé.',
    custom_subject: String(payload.subject ?? '').trim(),
  };
}

// ------------------------------------------------------------- Blocs HTML --

function button(href: string, label: string): string {
  return `<table role="presentation" cellspacing="0" cellpadding="0" style="margin:24px 0"><tr><td style="border-radius:8px;background:${BRAND.burgundy}">`
    + `<a href="${escapeHtml(href)}" style="display:inline-block;padding:13px 26px;font-family:Inter,Arial,sans-serif;font-size:15px;font-weight:600;color:#ffffff;text-decoration:none;border-radius:8px">${escapeHtml(label)}</a>`
    + `</td></tr></table>`;
}

function panel(inner: string, accent: string = BRAND.gold): string {
  return `<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="margin:18px 0;border-collapse:separate;background:${BRAND.ivory};border-left:4px solid ${accent};border-radius:6px">`
    + `<tr><td style="padding:14px 18px;font-family:Inter,Arial,sans-serif;font-size:14px;line-height:1.6;color:${BRAND.night}">${inner}</td></tr></table>`;
}

export function buildBlocks(ctx: EmailContext, opts: RenderOptions): Record<string, string> {
  const b = ctx.booking;
  const site = opts.siteUrl.replace(/\/+$/, '');
  const blocks: Record<string, string> = {};
  const participants = scopedParticipants(ctx);

  // Participants de la réservation
  if (b) {
    const list = participants.map((p) => `&bull; ${escapeHtml(p.first_name)} ${escapeHtml(p.last_name)}`
      + (p.category_label ? ` <span style="color:${BRAND.muted}">(${escapeHtml(p.category_label)})</span>` : '')).join('<br>');
    blocks.participants_block = panel(
      `<strong>${escapeHtml(b.pass_name ?? 'Pass')}</strong> — ${escapeHtml(b.category_label ?? '')}<br>${list}`,
    );
  }

  // Coordonnées de paiement
  if (b) {
    const instr = ctx.payment_instructions;
    const lines = paymentInstructionLines(instr);
    let inner = `<strong>Paiement par ${escapeHtml(b.payment_method_label)}</strong><br>`;
    if (lines.length === 0) {
      inner += escapeHtml(MISSING_DETAILS_MESSAGE);
    } else {
      inner += lines.map((l) => l.href
        ? `${escapeHtml(l.label)} : <a href="${escapeHtml(l.href)}" style="color:${BRAND.burgundy}">${escapeHtml(l.value)}</a>`
        : `${escapeHtml(l.label)} : <strong style="font-family:Consolas,Menlo,monospace">${escapeHtml(l.value)}</strong>`).join('<br>');
      if (instr?.instructions?.trim()) inner += `<br><br>${escapeHtml(instr.instructions.trim()).replace(/\n/g, '<br>')}`;
      inner += `<br><br><em>${escapeHtml(referenceReminder(b.payment_method, b.reference))}</em>`;
    }
    inner += `<br><span style="color:${BRAND.muted};font-size:13px">Votre paiement sera vérifié manuellement par notre équipe avant l'envoi des billets.</span>`;
    blocks.payment_instructions_block = panel(inner, BRAND.burgundy);
  }

  // Lien de suivi : uniquement pour le titulaire de la réservation
  if (b?.tracking_token && !isParticipantScope(ctx)) {
    const href = `${site}/suivi/${encodeURIComponent(b.reference)}#t=${encodeURIComponent(b.tracking_token)}`;
    blocks.tracking_button = button(href, 'Suivre ma réservation')
      + `<p style="font-size:12px;color:${BRAND.muted}">Ce lien est personnel : ne le partagez pas.</p>`;
  }

  // Placement (communiqué uniquement une fois la réservation confirmée ou lors d'un changement)
  const placed = participants
    .map((p) => ({ p, label: placementLabel(p) }))
    .filter((x) => x.label);
  if (placed.length > 0 && b && (b.status === 'confirmed' || ctx.job?.template_code === 'placement_changed')) {
    blocks.placement_block = panel(
      `<strong>Votre placement</strong><br>` + placed.map((x) =>
        `${escapeHtml(x.p.first_name)} ${escapeHtml(x.p.last_name)} : <strong>${escapeHtml(x.label)}</strong>`
        + (x.p.seat_code ? ` <span style="color:${BRAND.muted};font-size:12px">(${escapeHtml(x.p.seat_code)})</span>` : '')).join('<br>'),
      BRAND.green,
    );
  }

  // Billets électroniques
  if (ctx.tickets.length > 0) {
    blocks.tickets_block = ctx.tickets.map((t) => {
      const name = t.snapshot.participant_name ?? '';
      const href = t.token ? `${site}/billet/${encodeURIComponent(t.token)}` : null;
      return panel(
        `<strong>Billet de ${escapeHtml(name)}</strong><br>`
        + `<span style="color:${BRAND.muted};font-size:13px">Référence ${escapeHtml(t.reference)} — version ${t.version}</span>`
        + (href ? button(href, 'Afficher le billet et son QR code') : ''),
      );
    }).join('')
      + (ctx.template?.attach_tickets
        ? `<p style="font-size:13px;color:${BRAND.muted}">Les billets sont également joints à cet e-mail au format PDF.</p>`
        : '');
  }

  // Message libre (texte saisi par l'équipe, échappé)
  const message = String(ctx.job?.payload?.message ?? '').trim();
  if (message) {
    blocks.custom_message_block = message.split(/\n{2,}/)
      .map((para) => `<p>${escapeHtml(para).replace(/\n/g, '<br>')}</p>`).join('');
  }
  return blocks;
}

// ----------------------------------------------------------------- Moteur --

const TOKEN_RE = /\{\{\{\s*([a-z0-9_]+)\s*\}\}\}|\{\{\s*([a-z0-9_]+)\s*\}\}/gi;
const ALLOWED_BLOCKS = new Set<string>(EMAIL_BLOCKS);

export function renderTemplateString(
  template: string, vars: Record<string, string>, blocks: Record<string, string>, mode: 'html' | 'text',
): string {
  return template.replace(TOKEN_RE, (_m, raw: string | undefined, name: string | undefined) => {
    if (raw) {
      if (mode === 'text' || !ALLOWED_BLOCKS.has(raw)) return '';
      return blocks[raw] ?? '';
    }
    const value = vars[name ?? ''] ?? '';
    return mode === 'html' ? escapeHtml(value) : value;
  });
}

const TAG_STYLES: Record<string, string> = {
  h1: `font-family:Georgia,'Playfair Display',serif;font-size:26px;line-height:1.25;font-weight:700;color:${BRAND.night};margin:0 0 18px`,
  h2: `font-family:Georgia,'Playfair Display',serif;font-size:20px;line-height:1.3;color:${BRAND.night};margin:24px 0 12px`,
  p: `margin:0 0 14px`,
  blockquote: `margin:16px 0;padding:12px 16px;border-left:4px solid ${BRAND.burgundy};background:${BRAND.ivory};color:${BRAND.night}`,
  a: `color:${BRAND.burgundy}`,
};

/** Ajoute des styles en ligne aux balises nues (compatibilité Outlook / Gmail). */
function inlineStyles(html: string): string {
  return html.replace(/<(h1|h2|p|blockquote|a)(\s[^>]*)?>/gi, (m, tag: string, attrs: string | undefined) => {
    const style = TAG_STYLES[tag.toLowerCase()];
    if (!style || (attrs && /\sstyle\s*=/.test(attrs))) return m;
    return `<${tag}${attrs ?? ''} style="${style}">`;
  });
}

export function wrapLayout(ctx: EmailContext, subject: string, bodyHtml: string): string {
  const e = ctx.event;
  const demo = e.is_demo
    ? `<tr><td style="background:#FFF4D6;color:#7A5300;padding:10px 32px;font-family:Inter,Arial,sans-serif;font-size:13px;text-align:center">Message de démonstration — aucune réservation réelle.</td></tr>`
    : '';
  const contact = e.contact_email
    ? `Une question ? Écrivez-nous : <a href="mailto:${escapeHtml(e.contact_email)}" style="color:${BRAND.burgundy}">${escapeHtml(e.contact_email)}</a>`
    : '';
  return `<!DOCTYPE html>
<html lang="fr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light">
<title>${escapeHtml(subject)}</title>
</head>
<body style="margin:0;padding:0;background:${BRAND.ivory}">
<div style="display:none;max-height:0;overflow:hidden;opacity:0">${escapeHtml(subject)}</div>
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:${BRAND.ivory}">
<tr><td align="center" style="padding:24px 12px">
<table role="presentation" width="600" cellspacing="0" cellpadding="0" style="width:100%;max-width:600px;background:#ffffff;border:1px solid ${BRAND.border};border-radius:12px;overflow:hidden">
<tr><td style="background:${BRAND.night};padding:28px 32px;text-align:center">
<div style="font-family:Inter,Arial,sans-serif;color:${BRAND.gold};font-size:12px;letter-spacing:3px;text-transform:uppercase">${escapeHtml(e.organization_name ?? '')}</div>
<div style="font-family:Georgia,'Playfair Display',serif;color:#ffffff;font-size:26px;margin-top:8px">${escapeHtml(e.name)}</div>
<div style="width:48px;height:2px;background:${BRAND.gold};margin:14px auto 0"></div>
</td></tr>
${demo}
<tr><td style="padding:32px;font-family:Inter,Arial,sans-serif;color:${BRAND.night};font-size:15px;line-height:1.6">
${bodyHtml}
</td></tr>
<tr><td style="padding:20px 32px;background:${BRAND.ivory};font-family:Inter,Arial,sans-serif;font-size:12px;line-height:1.6;color:${BRAND.muted};text-align:center">
${contact}<br>
Vous recevez ce message dans le cadre de votre réservation pour le ${escapeHtml(e.name)}.<br>
${escapeHtml(e.organization_name ?? '')}
</td></tr>
</table>
</td></tr>
</table>
</body>
</html>`;
}

const ENTITIES: Record<string, string> = { '&amp;': '&', '&lt;': '<', '&gt;': '>', '&quot;': '"', '&#39;': "'", '&nbsp;': ' ', '&bull;': '•' };

/** Version texte (clients sans HTML, filtres anti-spam). */
export function htmlToText(html: string): string {
  return html
    .replace(/<(script|style|title)[^>]*>[\s\S]*?<\/\1>/gi, '')
    .replace(/<a\s[^>]*href="([^"]*)"[^>]*>([\s\S]*?)<\/a>/gi, (_m, href: string, label: string) => {
      const text = label.replace(/<[^>]+>/g, '').trim();
      return text && text !== href ? `${text} : ${href}` : href;
    })
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<\/(p|h1|h2|h3|tr|blockquote|div|table)>/gi, '\n\n')
    .replace(/<[^>]+>/g, '')
    .replace(/&(amp|lt|gt|quot|#39|nbsp|bull);/g, (m) => ENTITIES[m] ?? m)
    .replace(/[ \t]+/g, ' ')
    .replace(/ *\n */g, '\n')
    .replace(/\n{3,}/g, '\n\n')
    .trim();
}

export function renderEmail(ctx: EmailContext, opts: RenderOptions): RenderedEmail {
  if (!ctx.template) throw new Error('TEMPLATE_NOT_FOUND');
  const vars = buildVariables(ctx);
  const blocks = buildBlocks(ctx, opts);
  const subject = renderTemplateString(ctx.template.subject, vars, {}, 'text').replace(/\s+/g, ' ').trim().slice(0, 200);
  const body = inlineStyles(renderTemplateString(ctx.template.body_html, vars, blocks, 'html'));
  const html = wrapLayout(ctx, subject, body);
  return { subject, html, text: htmlToText(body) + (ctx.event.contact_email ? `\n\nContact : ${ctx.event.contact_email}` : '') };
}

/** Champs inconnus utilisés dans un modèle (aide à la saisie dans l'éditeur). */
export function unknownPlaceholders(template: string): string[] {
  const unknown = new Set<string>();
  for (const m of template.matchAll(TOKEN_RE)) {
    if (m[1] && !ALLOWED_BLOCKS.has(m[1])) unknown.add(`{{{${m[1]}}}}`);
    if (m[2] && !(m[2] in EMAIL_VARIABLES)) unknown.add(`{{${m[2]}}}`);
  }
  return [...unknown];
}

