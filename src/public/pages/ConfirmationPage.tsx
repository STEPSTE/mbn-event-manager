import { Link, Navigate, useLocation } from 'react-router-dom';
import { CheckCircle2, Hourglass, Mail, Search } from 'lucide-react';
import { formatCents, formatDateTime } from '@shared/format.ts';
import { PaymentInstructionsPanel } from '@/components/PaymentInstructionsPanel';
import { Alert, Button, CopyButton } from '@/components/ui';
import { env } from '@/lib/env';
import { usePublicEvent } from '../PublicEventContext';
import type { ConfirmationState } from './BookingPage';

export function trackingPath(reference: string, token: string): string {
  return `/suivi/${encodeURIComponent(reference)}#t=${encodeURIComponent(token)}`;
}

export function ConfirmationPage() {
  const location = useLocation();
  const state = location.state as ConfirmationState | null;
  const { data } = usePublicEvent();
  if (!state?.result) return <Navigate to="/suivi" replace />;

  const { result } = state;
  const waitlisted = result.status === 'waitlisted';
  const confirmed = result.status === 'confirmed';
  const instructions = data?.payment_methods.find((m) => m.code === result.payment_method);
  const link = trackingPath(result.reference, result.tracking_token);
  const tz = data?.event.timezone ?? 'Europe/Paris';

  return (
    <div className="container-page max-w-3xl py-12 sm:py-16">
      <div className="flex flex-col items-center text-center">
        <span className={waitlisted ? 'rounded-full bg-amber-100 p-4' : 'rounded-full bg-forest-50 p-4'}>
          {waitlisted ? <Hourglass className="size-10 text-amber-700" aria-hidden /> : <CheckCircle2 className="size-10 text-forest" aria-hidden />}
        </span>
        <h1 className="mt-5 text-3xl font-semibold sm:text-4xl">
          {waitlisted ? 'Vous êtes sur liste d’attente' : confirmed ? 'Réservation confirmée' : 'Réservation enregistrée'}
        </h1>
        <p className="mt-3 max-w-xl text-muted">
          {waitlisted
            ? 'Aucune place compatible n’est disponible pour le moment. Nous vous écrirons dès qu’une place se libère : n’effectuez aucun paiement d’ici là.'
            : confirmed
              ? 'Votre réservation est confirmée. Vos billets vous sont envoyés par e-mail.'
              : 'Vos places sont réservées temporairement. Votre réservation sera confirmée après vérification de votre paiement par notre équipe.'}
        </p>
      </div>

      <section className="card mt-10 overflow-hidden" aria-label="Votre référence">
        <div className="bg-night px-6 py-6 text-center text-white">
          <p className="eyebrow text-gold">Référence de réservation</p>
          <p className="mt-2 font-mono text-3xl font-bold tracking-wider" data-testid="booking-reference">{result.reference}</p>
          <CopyButton value={result.reference} className="mt-2 text-gold hover:bg-white/10" />
        </div>
        <dl className="divide-y divide-line px-6">
          <div className="flex justify-between gap-4 py-3"><dt className="text-sm text-muted">Pass</dt><dd className="text-sm font-medium">{state.passName} — {state.categoryLabel}</dd></div>
          <div className="flex justify-between gap-4 py-3"><dt className="text-sm text-muted">Participant(s)</dt><dd className="text-right text-sm font-medium">{state.participants.join(' · ')}</dd></div>
          <div className="flex justify-between gap-4 py-3"><dt className="text-sm text-muted">Montant</dt><dd className="text-sm font-semibold">{formatCents(result.total_cents, result.currency)}</dd></div>
          {result.expires_at && !confirmed && (
            <div className="flex justify-between gap-4 py-3"><dt className="text-sm text-muted">Paiement attendu avant le</dt><dd className="text-right text-sm font-semibold text-burgundy">{formatDateTime(result.expires_at, tz)}</dd></div>
          )}
        </dl>
      </section>

      {state.proof === 'uploaded' && <Alert tone="success" className="mt-6">Votre justificatif a bien été transmis. Il sera vérifié par notre équipe.</Alert>}
      {state.proof === 'failed' && (
        <Alert tone="warning" className="mt-6" title="Le justificatif n’a pas pu être transmis">
          {state.proofError} Vous pouvez le déposer à nouveau depuis votre espace de suivi.
        </Alert>
      )}

      {!waitlisted && !confirmed && instructions && (
        <section className="mt-8" aria-labelledby="titre-paiement">
          <h2 id="titre-paiement" className="text-2xl font-semibold">Paiement — {instructions.label}</h2>
          <div className="mt-4">
            <PaymentInstructionsPanel instructions={instructions} reference={result.reference} />
          </div>
        </section>
      )}

      <section className="mt-8 rounded-2xl border border-line bg-white p-6">
        <h2 className="flex items-center gap-2 font-sans text-lg font-semibold"><Mail className="size-5 text-burgundy" aria-hidden />Et maintenant ?</h2>
        <ul className="mt-3 list-disc space-y-1.5 pl-5 text-sm text-night-600">
          <li>Un e-mail récapitulatif va être envoyé à <strong>{state.email}</strong> avec votre lien de suivi personnel.</li>
          <li>Conservez votre référence : elle permet de retrouver votre réservation.</li>
          {!waitlisted && <li>Vos billets (un par participant, avec QR code) et votre placement vous seront envoyés après validation du paiement.</li>}
        </ul>
        <div className="mt-5 flex flex-col gap-3 sm:flex-row">
          <Link to={link}><Button icon={<Search className="size-4" aria-hidden />} className="w-full sm:w-auto">Suivre ma réservation</Button></Link>
          <CopyButton value={`${env.siteUrl}${link}`} label="Copier le lien de suivi" className="self-center" />
        </div>
        <p className="mt-3 text-xs text-muted">Ce lien est personnel : ne le partagez pas.</p>
      </section>
    </div>
  );
}
