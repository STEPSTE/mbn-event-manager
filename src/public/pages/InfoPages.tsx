import { useState, type ReactNode } from 'react';
import { Link, useParams } from 'react-router-dom';
import { AlertTriangle, ChevronDown, Download, Mail, MapPin, Phone, Printer } from 'lucide-react';
import { capitalize, formatDateTime, formatTime, placementLabel } from '@shared/format.ts';
import { ticketFileName, ticketQrPayload } from '@shared/ticket-token.ts';
import { QrCode } from '@/components/QrCode';
import { Alert, Badge, Button, Spinner } from '@/components/ui';
import { rpc } from '@/lib/api';
import { env } from '@/lib/env';
import { errorMessage } from '@/lib/errors';
import type { PublicTicket } from '@/lib/types';
import { useAsync } from '@/lib/useAsync';
import { downloadBytes } from '@/lib/download';
import { usePublicEvent } from '../PublicEventContext';
import { publicTicketToDocument } from './TrackingPages';
import { MySeatMap } from '@/components/MySeatMap';

// ---------------------------------------------------------------- Billet ----
export function TicketPage() {
  const { token = '' } = useParams();
  const { data, loading, error } = useAsync(() => rpc<PublicTicket>('get_ticket_by_token', { p_token: token }), [token]);
  const [busy, setBusy] = useState(false);

  if (loading && !data) return <Spinner className="py-32" label="Chargement du billet…" />;
  if (error || !data) {
    return <div className="container-page max-w-xl py-16"><Alert tone="error" title="Billet introuvable">{errorMessage(error)}</Alert></div>;
  }
  const t = data.ticket;
  const s = t.snapshot;
  const e = data.event;
  const valid = t.status === 'active' && Boolean(t.token);

  async function download() {
    setBusy(true);
    try {
      const doc = publicTicketToDocument(data!);
      const { buildTicketsPdf } = await import('@shared/ticket-pdf.ts');
      downloadBytes(await buildTicketsPdf([doc], { siteUrl: env.siteUrl }), ticketFileName(doc), 'application/pdf');
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="container-page max-w-lg py-8 sm:py-12">
      {!valid && (
        <Alert tone="error" className="mb-6" title={t.status === 'revoked' ? 'Ce billet a été révoqué' : 'Ce billet n’est plus valable'}>
          {t.has_newer_version
            ? 'Une version plus récente de ce billet a été émise : utilisez le dernier billet reçu par e-mail.'
            : 'Il ne permet plus d’accéder à l’événement. Contactez l’organisation si besoin.'}
        </Alert>
      )}
      <article className="card overflow-hidden" aria-label={`Billet de ${s.participant_name ?? ''}`}>
        <header className="bg-night px-6 py-5 text-white">
          <p className="eyebrow text-gold">{e.organization_name}</p>
          <h1 className="mt-1 text-2xl font-semibold">{e.name}</h1>
        </header>
        <div className="flex flex-col items-center px-6 pt-6">
          {valid ? (
            <QrCode value={ticketQrPayload(t.token!)} size={248} label={`QR code du billet ${t.reference}`} className="rounded-lg ring-1 ring-line" />
          ) : (
            <div className="flex size-62 items-center justify-center rounded-lg bg-ivory text-center text-sm text-muted ring-1 ring-line">
              <span><AlertTriangle className="mx-auto mb-2 size-6 text-red-700" aria-hidden />QR code désactivé</span>
            </div>
          )}
          <p className="mt-3 font-mono text-lg font-bold">{t.reference}</p>
          <p className="text-xs text-muted">Version {t.version} · Réservation {data.booking.reference}</p>
          <Badge tone={valid ? 'success' : 'danger'} className="mt-2">{valid ? 'Billet valable' : 'Billet invalide'}</Badge>
        </div>
        <dl className="mt-6 divide-y divide-line border-t border-line px-6">
          <Row k="Participant" v={<span className="font-display text-lg">{s.participant_name}</span>} />
          <Row k="Catégorie" v={[s.category_label, s.pass_name].filter(Boolean).join(' · ')} />
          <Row k="Placement" v={placementLabel(s) ?? 'À confirmer'} strong />
          {s.seat_code && <Row k="Siège" v={<span className="font-mono">{s.seat_code}</span>} />}
          <Row k="Date" v={capitalize(formatDateTime(e.starts_at, e.timezone)) || 'À confirmer'} />
          {e.doors_open_at && <Row k="Ouverture des portes" v={formatTime(e.doors_open_at, e.timezone)} />}
          <Row k="Lieu" v={[e.venue_name, e.address].filter(Boolean).join(' — ') || 'À confirmer'} />
          {e.dress_code && <Row k="Tenue" v={e.dress_code} />}
        </dl>
        <p className="bg-burgundy px-6 py-3 text-center text-sm text-white">Valable pour une seule entrée — présentez ce QR code à l’accueil.</p>
      </article>
      {valid && <MySeatMap source={{ kind: 'ticket', token: t.token! }} className="mt-6" />}
      <div className="no-print mt-6 flex flex-col gap-3 sm:flex-row">
        <Button onClick={() => void download()} loading={busy} disabled={!valid} icon={<Download className="size-4" aria-hidden />} className="flex-1">
          Télécharger le PDF
        </Button>
        <Button variant="secondary" onClick={() => window.print()} disabled={!valid} icon={<Printer className="size-4" aria-hidden />} className="flex-1">
          Imprimer
        </Button>
      </div>
      {e.access_conditions && <p className="mt-6 text-sm whitespace-pre-line text-muted">{e.access_conditions}</p>}
    </div>
  );
}

function Row({ k, v, strong }: { k: string; v: ReactNode; strong?: boolean }) {
  return (
    <div className="flex items-start justify-between gap-4 py-3">
      <dt className="text-sm text-muted">{k}</dt>
      <dd className={strong ? 'text-right font-semibold text-forest' : 'text-right text-sm font-medium'}>{v}</dd>
    </div>
  );
}

// ------------------------------------------------------------------- FAQ ----
export function FaqPage() {
  const { data, loading } = usePublicEvent();
  if (loading && !data) return <Spinner className="py-32" />;
  const items = data?.faq ?? [];
  return (
    <div className="container-page max-w-3xl py-12 sm:py-16">
      <h1 className="text-3xl font-semibold sm:text-4xl">Questions fréquentes</h1>
      {items.length === 0 ? (
        <p className="mt-6 text-muted">Les questions fréquentes seront publiées prochainement.</p>
      ) : (
        <div className="mt-8 space-y-3">
          {items.map((it, i) => (
            <details key={i} className="group card p-0 [&_summary::-webkit-details-marker]:hidden">
              <summary className="flex cursor-pointer list-none items-center justify-between gap-4 px-5 py-4 font-semibold">
                <h2 className="font-sans text-base">{it.question}</h2>
                <ChevronDown className="size-5 shrink-0 text-muted transition-transform group-open:rotate-180" aria-hidden />
              </summary>
              <p className="px-5 pb-5 text-sm leading-relaxed whitespace-pre-line text-night-600">{it.answer}</p>
            </details>
          ))}
        </div>
      )}
      <p className="mt-10 text-sm text-muted">Une autre question ? <Link className="font-semibold text-burgundy underline" to="/contact">Contactez l’organisation</Link>.</p>
    </div>
  );
}

// --------------------------------------------------------------- Contact ----
export function ContactPage() {
  const { data } = usePublicEvent();
  const e = data?.event;
  return (
    <div className="container-page max-w-3xl py-12 sm:py-16">
      <h1 className="text-3xl font-semibold sm:text-4xl">Contact</h1>
      <p className="mt-3 text-muted">Pour toute question sur votre réservation, indiquez votre référence (GALA-XXXXXX) dans votre message.</p>
      <div className="mt-8 grid gap-4 sm:grid-cols-2">
        <div className="card p-6">
          <h2 className="font-sans text-base font-semibold">{e?.organization_name ?? 'MBN Global Education'}</h2>
          <ul className="mt-3 space-y-3 text-sm">
            {e?.contact_email ? (
              <li className="flex items-center gap-2"><Mail className="size-4 text-burgundy" aria-hidden /><a className="underline" href={`mailto:${e.contact_email}`}>{e.contact_email}</a></li>
            ) : <li className="text-muted">Adresse de contact communiquée prochainement.</li>}
            {e?.contact_phone && <li className="flex items-center gap-2"><Phone className="size-4 text-burgundy" aria-hidden /><a className="underline" href={`tel:${e.contact_phone.replace(/\s/g, '')}`}>{e.contact_phone}</a></li>}
          </ul>
        </div>
        <div className="card p-6">
          <h2 className="font-sans text-base font-semibold">Lieu de l’événement</h2>
          <p className="mt-3 flex items-start gap-2 text-sm"><MapPin className="mt-0.5 size-4 shrink-0 text-burgundy" aria-hidden />{[e?.venue_name, e?.address].filter(Boolean).join(' — ') || 'À confirmer'}</p>
        </div>
      </div>
      <p className="mt-8 text-sm"><Link className="font-semibold text-burgundy underline" to="/suivi">Vous avez perdu votre lien de suivi ?</Link></p>
    </div>
  );
}

// ---------------------------------------------------------- Pages légales ---
const TODO = <span className="rounded bg-amber-100 px-1 text-amber-900">[à compléter par l’organisation]</span>;
const val = (v?: string | null) => (v && v.trim() ? v : TODO);

function LegalShell({ title, children }: { title: string; children: ReactNode }) {
  return (
    <div className="container-page max-w-3xl py-12 sm:py-16">
      <h1 className="text-3xl font-semibold sm:text-4xl">{title}</h1>
      <div className="mt-8 space-y-6 text-[15px] leading-relaxed text-night-600 [&_h2]:mt-8 [&_h2]:font-sans [&_h2]:text-lg [&_h2]:font-semibold [&_h2]:text-night">
        {children}
      </div>
    </div>
  );
}

export function LegalNoticePage() {
  const { data } = usePublicEvent();
  const l = data?.legal ?? {};
  return (
    <LegalShell title="Mentions légales">
      <h2>Éditeur du site</h2>
      <p>{val(l.publisher_name)}<br />{val(l.publisher_address)}<br />{val(l.publisher_registration)}</p>
      <p>Directeur ou directrice de la publication : {val(l.publication_director)}</p>
      <p>Contact : {val(data?.event.contact_email)}</p>
      <h2>Hébergement</h2>
      <p>Site : {val(l.host_frontend)}</p>
      <p>Données : {val(l.host_backend)}</p>
      <h2>Propriété intellectuelle</h2>
      <p>Les contenus de ce site (textes, visuels, logos) sont la propriété de leurs auteurs respectifs et ne peuvent être reproduits sans autorisation.</p>
    </LegalShell>
  );
}

export function PrivacyPage() {
  const { data } = usePublicEvent();
  const l = data?.legal ?? {};
  const days = data?.event.data_retention_days;
  return (
    <LegalShell title="Politique de confidentialité">
      <p>Responsable du traitement : {val(l.publisher_name)}. Contact pour les données personnelles : {val(l.dpo_contact || data?.event.contact_email)}.</p>
      <h2>Données collectées</h2>
      <p>Participant principal : nom, prénom, adresse e-mail, téléphone, établissement, campus, classe ou fonction. Second participant (pass couple) : nom, prénom, profil et, facultativement, adresse e-mail et établissement. Informations de paiement déclarées (moyen, référence de transaction, justificatif éventuel). Aucune donnée bancaire n’est collectée par la plateforme.</p>
      <h2>Finalités et base légale</h2>
      <p>Gestion des réservations, vérification des paiements, attribution des places, émission des billets, contrôle des entrées et communication liée à l’événement. Base légale : exécution de la réservation demandée (article 6.1.b du RGPD).</p>
      <h2>Destinataires</h2>
      <p>Les données sont accessibles uniquement aux membres habilités de l’équipe organisatrice, selon leur rôle. Sous-traitants techniques : hébergement de la base de données (Supabase), hébergement du site (Netlify), envoi des e-mails (Resend).</p>
      <h2>Durée de conservation</h2>
      <p>Les données sont conservées {days ? `${days} jours après l’événement` : 'pendant une durée limitée fixée par l’organisation'}, puis anonymisées. Les justificatifs de paiement sont supprimés à cette échéance. Les traces techniques (sécurité) sont purgées régulièrement.</p>
      <h2>Vos droits</h2>
      <p>Vous disposez d’un droit d’accès, de rectification, d’effacement, de limitation et d’opposition. Pour l’exercer, écrivez à {val(l.dpo_contact || data?.event.contact_email)} en précisant votre référence de réservation. Vous pouvez introduire une réclamation auprès de la CNIL (www.cnil.fr).</p>
      <h2>Sécurité</h2>
      <p>Accès au back-office protégé par authentification et rôles, chiffrement des échanges (HTTPS), liens de suivi et QR codes aléatoires et révocables, journalisation des opérations sensibles.</p>
      <h2>Cookies</h2>
      <p>Le site public n’utilise ni cookie publicitaire ni outil de mesure d’audience. Le back-office utilise uniquement le stockage nécessaire à la session des membres de l’équipe.</p>
      {l.privacy_extra && <p className="whitespace-pre-line">{l.privacy_extra}</p>}
    </LegalShell>
  );
}

export function TermsPage() {
  const { data } = usePublicEvent();
  const e = data?.event;
  return (
    <LegalShell title="Conditions de participation">
      {e?.participation_terms ? <p className="whitespace-pre-line">{e.participation_terms}</p> : (
        <Alert tone="warning">Les conditions de participation détaillées seront publiées par l’organisation.</Alert>
      )}
      <h2>Principes de la réservation</h2>
      <ul className="list-disc space-y-2 pl-5">
        <li>Une réservation n’est confirmée qu’après validation manuelle du paiement par l’équipe{data?.categories.some((c) => c.requires_verification) ? ' et, pour la catégorie Administration, vérification de l’appartenance' : ''}.</li>
        <li>{e?.hold_duration_hours
          ? `Les places sont bloquées pendant ${e.hold_duration_hours} heures ; sans paiement encaissé dans ce délai, la réservation expire.`
          : 'Les places restent bloquées jusqu’au passage d’un encadreur, qui encaisse le paiement sur place.'}</li>
        <li>Le placement (salle, table, place) est attribué par l’organisation. Les participants d’un pass couple sont placés côte à côte.</li>
        <li>Chaque participant reçoit un billet nominatif avec un QR code valable pour une seule entrée. Seule la version la plus récente d’un billet est valable.</li>
      </ul>
      {e?.terms_version && <p className="text-xs text-muted">Version des conditions : {e.terms_version}</p>}
    </LegalShell>
  );
}

export function NotFoundPage() {
  return (
    <div className="container-page max-w-xl py-24 text-center">
      <p className="font-display text-6xl text-gold-dark">404</p>
      <h1 className="mt-4 text-2xl font-semibold">Page introuvable</h1>
      <p className="mt-2 text-muted">La page demandée n’existe pas ou a été déplacée.</p>
      <Link to="/" className="mt-6 inline-block"><Button>Retour à l’accueil</Button></Link>
    </div>
  );
}
