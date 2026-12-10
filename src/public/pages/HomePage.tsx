import { Link } from 'react-router-dom';
import {
  ArrowRight, CalendarDays, Check, Clock, MapPin, QrCode, Shirt, Ticket,
} from 'lucide-react';
import { formatCents, formatTime } from '@shared/format.ts';
import { Alert, Button, Spinner } from '@/components/ui';
import { errorMessage } from '@/lib/errors';
import type { PublicCategory } from '@/lib/types';
import { usePublicEvent } from '../PublicEventContext';
import { bookingWindowText, eventDateLabel, eventTimeLabel } from '../eventText';

export const HERO_SUBTITLE = 'Une soirée d’exception pour célébrer ensemble la fin d’année.';

const RED_CTA = 'inline-flex min-h-12 items-center justify-center gap-2 rounded-2xl bg-burgundy px-5 text-[15px] font-bold text-white transition-colors hover:bg-burgundy-700';

export function HomePage() {
  const { data, loading, error, reload } = usePublicEvent();

  if (loading && !data) return <Spinner label="Chargement de l’événement…" className="py-32 text-night" />;
  if (error) {
    return (
      <div className="container-page py-20">
        <Alert tone="error" title="Impossible de charger l’événement" action={<Button variant="secondary" onClick={() => void reload()}>Réessayer</Button>}>
          {errorMessage(error)}
        </Alert>
      </div>
    );
  }

  const e = data?.event;
  const state = data?.booking_state ?? 'unavailable';
  const open = state === 'open';
  const time = e ? eventTimeLabel(e) : null;
  const doors = e ? formatTime(e.doors_open_at, e.timezone) : null;
  const student = data?.categories.find((c) => c.code === 'student') ?? data?.categories[0];
  const staff = data?.categories.find((c) => c.code === 'staff');
  const total = data?.capacity.total ?? 0;

  return (
    <div className="container-page py-6 sm:py-12">
      <div className="grid items-start gap-6 lg:grid-cols-[1.05fr_1fr] lg:gap-12">
        {/* ------------------------------------------------- Carte-billet héro */}
        <section aria-labelledby="titre-gala" className="tilt3d shadow-deep relative overflow-hidden rounded-[24px]">
          <div className="bite-b relative flex min-h-[330px] flex-col justify-end bg-[#121216] text-white sm:min-h-[400px]">
            <img
              src="/brand/gala-hero.jpg" alt="" width={900} height={1353}
              className="absolute inset-0 size-full object-cover object-[center_40%]"
            />
            <div aria-hidden className="absolute inset-0 bg-[linear-gradient(180deg,rgb(18_18_22/0)_30%,rgb(18_18_22/0.78)_62%,#121216_100%)]" />
            <div className="relative flex flex-col gap-2 p-5 sm:p-7">
              <span className="self-start rounded-full bg-gold px-2.5 py-1 text-[11px] font-bold tracking-[0.08em] text-night uppercase">
                {total > 0 ? `Soirée de Noël · ${total} places` : 'Soirée de Noël'}
              </span>
              <h1 id="titre-gala" className="txt3d text-[26px] leading-[1.1] font-extrabold sm:text-4xl">
                {e?.name ?? 'Gala de Noël MBN'}
              </h1>
              <p className="text-sm text-white/90">
                {e ? [eventDateLabel(e), e.venue_name || 'Lieu à confirmer', e.dress_code].filter(Boolean).join(' · ') : HERO_SUBTITLE}
              </p>
            </div>
          </div>
          <div className="bite-t flex items-center justify-between gap-3 border-t-2 border-dashed border-[#3b3b46] bg-[#121216] px-5 py-3.5 sm:px-7">
            <span className="text-[13px] text-[#c9cce0]">
              {open ? 'Réservation en 3 étapes' : e ? bookingWindowText(state, e) : 'La billetterie ouvrira prochainement.'}
            </span>
            {open && <Link to="/reserver" className={RED_CTA}>Réserver ma place</Link>}
          </div>
        </section>

        <div className="flex flex-col gap-5 rounded-[24px] bg-white/80 p-5 shadow-deep backdrop-blur-sm sm:p-6">
          <div className="hidden lg:block">
            <p className="eyebrow text-night">{e?.organization_name ?? 'MBN Global Education'}</p>
            <p className="mt-3 max-w-xl font-display text-3xl leading-tight font-bold text-night">{HERO_SUBTITLE}</p>
          </div>

          {/* --------------------------------------------------------- Pass */}
          {student && <PassCards category={student} currency={e?.currency} />}
          {staff && student && staff.code !== student.code && (
            <p className="-mt-2 text-xs font-semibold text-night">
              {`Tarifs étudiants · ${staff.label} : ${staff.passes.map((p) => formatCents(p.price_cents, e?.currency)).join(' / ')}`}
            </p>
          )}

          <ul className="flex flex-col gap-2 text-[15px] font-semibold text-night">
            {[
              'Votre place est attribuée automatiquement',
              'Billet QR sur votre téléphone, sans compte',
              'Rien à payer en ligne : un encadreur passe encaisser',
            ].map((t) => (
              <li key={t} className="flex items-center gap-2.5"><Check className="size-5 shrink-0 text-forest" strokeWidth={2.6} aria-hidden />{t}</li>
            ))}
          </ul>

          {open && data && total > 0 && (
            <p className="text-sm font-semibold text-night" aria-live="polite">
              {data.capacity.available > 0
                ? `${data.capacity.available} place${data.capacity.available > 1 ? 's' : ''} encore disponible${data.capacity.available > 1 ? 's' : ''} sur ${total}.`
                : 'Toutes les places sont attribuées : inscription possible sur liste d’attente.'}
            </p>
          )}

          <div className="flex flex-wrap items-center gap-3">
            <Link to="/suivi" className="inline-flex min-h-11 items-center gap-1.5 rounded-2xl bg-night px-4 text-sm font-bold text-white hover:bg-night-700">
              Suivre ma réservation <ArrowRight className="size-4" aria-hidden />
            </Link>
          </div>
        </div>
      </div>

      {/* ------------------------------------------------------ Mode d’emploi */}
      <section className="mt-12 rounded-[24px] bg-white/92 p-5 shadow-deep sm:p-8" aria-labelledby="titre-etapes">
        <h2 id="titre-etapes" className="text-xl font-bold sm:text-2xl">Comment ça marche</h2>
        <ol className="mt-6 grid gap-4 md:grid-cols-4">
          {[
            { icon: QrCode, title: 'Je scanne', text: 'Je scanne le QR code de mon profil (Étudiant ou Administration).' },
            { icon: Ticket, title: 'Je m’inscris', text: 'Je choisis mon pass, je renseigne les participants et mon mode de paiement.' },
            { icon: Check, title: 'Je paie sur place', text: 'Un encadreur passe avec la liste des inscrits et encaisse devant moi.' },
            { icon: QrCode, title: 'Je reçois mon billet', text: 'Billet nominatif avec QR code et placement (salle, table, place) par e-mail.' },
          ].map((s, i) => (
            <li key={s.title} className="relative rounded-2xl bg-ivory p-5">
              <span className="absolute top-3 right-4 font-display text-2xl font-extrabold text-night/15" aria-hidden>{i + 1}</span>
              <s.icon className="size-6 text-burgundy" aria-hidden />
              <h3 className="mt-3 font-sans text-base font-bold">{s.title}</h3>
              <p className="mt-1 text-sm text-muted">{s.text}</p>
            </li>
          ))}
        </ol>
        <p className="mt-5 text-sm text-muted">Les places sont attribuées par l’organisation : aucun choix de siège n’est demandé.</p>
      </section>

      {/* ----------------------------------------------------- Infos pratiques */}
      {e && (
        <section className="mt-6 rounded-[24px] bg-white/92 p-5 shadow-deep sm:p-8" aria-labelledby="titre-infos">
          <h2 id="titre-infos" className="text-xl font-bold sm:text-2xl">Le jour J</h2>
          <dl className="mt-6 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
            {[
              { icon: CalendarDays, k: 'Date', v: eventDateLabel(e) },
              { icon: Clock, k: 'Horaires', v: [time, doors && `Ouverture des portes : ${doors}`].filter(Boolean).join(' · ') || 'À confirmer' },
              { icon: MapPin, k: 'Lieu', v: [e.venue_name, e.address].filter(Boolean).join(' — ') || 'À confirmer' },
              { icon: Shirt, k: 'Tenue', v: e.dress_code || 'Précisée prochainement' },
            ].map((x) => (
              <div key={x.k} className="rounded-2xl bg-ivory p-5">
                <dt className="flex items-center gap-2 text-sm text-muted"><x.icon className="size-4 text-burgundy" aria-hidden />{x.k}</dt>
                <dd className="mt-2 font-semibold">{x.v}</dd>
              </div>
            ))}
          </dl>
          {e.access_conditions && <p className="mt-6 max-w-3xl text-sm whitespace-pre-line text-muted">{e.access_conditions}</p>}
          {open && <Link to="/reserver" className={`${RED_CTA} mt-6`}><Ticket className="size-5" aria-hidden />Réserver ma place</Link>}
        </section>
      )}
    </div>
  );
}

function PassCards({ category, currency }: { category: PublicCategory; currency?: string }) {
  return (
    <section aria-label={`Les pass — ${category.label}`} className="grid grid-cols-2 gap-3">
      {category.passes.map((p, i) => (
        <div
          key={p.id}
          className={i % 2 === 0
            ? 'rounded-[18px] border-2 border-gold bg-[#121216] p-4 text-white shadow-[0_16px_26px_rgb(10_15_44/0.38),0_4px_0_rgb(10_15_44/0.35)]'
            : 'rounded-[18px] bg-gold p-4 text-[#121216] shadow-[0_16px_26px_rgb(10_15_44/0.38),0_4px_0_rgb(10_15_44/0.35)]'}
        >
          <p className={i % 2 === 0 ? 'text-[11px] font-bold tracking-[0.08em] text-gold-300 uppercase' : 'text-[11px] font-bold tracking-[0.08em] uppercase'}>{p.name}</p>
          <p className="mt-1 font-display text-[28px] font-extrabold">{formatCents(p.price_cents, currency).replace(',00', '')}</p>
          <p className={i % 2 === 0 ? 'text-xs text-[#c9cce0]' : 'text-xs'}>{p.seats_count === 2 ? '2 places côte à côte' : '1 personne · 1 billet'}</p>
        </div>
      ))}
    </section>
  );
}
