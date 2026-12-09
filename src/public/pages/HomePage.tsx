import { Link } from 'react-router-dom';
import {
  ArrowRight, CalendarDays, CheckCircle2, Clock, CreditCard, Gem, MapPin, Shirt, Ticket, Users,
} from 'lucide-react';
import { formatCents, formatTime } from '@shared/format.ts';
import { Alert, Button, Spinner } from '@/components/ui';
import { errorMessage } from '@/lib/errors';
import { usePublicEvent } from '../PublicEventContext';
import { bookingWindowText, eventDateLabel, eventTimeLabel } from '../eventText';

export const HERO_SUBTITLE = 'Une soirée d’exception pour célébrer ensemble la fin d’année.';

export function HomePage() {
  const { data, loading, error, reload } = usePublicEvent();

  if (loading && !data) return <Spinner label="Chargement de l’événement…" className="py-32" />;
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

  return (
    <>
      {/* ---------------------------------------------------------------- Hero */}
      <section className="relative overflow-hidden bg-night text-white" aria-labelledby="titre-gala">
        <div aria-hidden className="pointer-events-none absolute inset-0 opacity-60"
          style={{ background: 'radial-gradient(60% 50% at 80% 0%, rgba(212,175,103,0.22) 0%, transparent 70%), radial-gradient(50% 60% at 0% 100%, rgba(112,29,53,0.55) 0%, transparent 70%)' }} />
        <div className="container-page relative py-16 sm:py-24 lg:py-28">
          <p className="eyebrow text-gold">{e?.organization_name ?? 'MBN Global Education'}</p>
          <h1 id="titre-gala" className="mt-4 max-w-3xl text-4xl leading-[1.1] font-semibold sm:text-6xl">
            {e?.name ?? 'Gala de Noël MBN'}
          </h1>
          <div className="gold-rule mt-6" />
          <p className="mt-6 max-w-2xl text-lg text-white/85 sm:text-xl">{HERO_SUBTITLE}</p>

          {e && (
            <ul className="mt-8 flex flex-col gap-3 text-sm text-white/90 sm:flex-row sm:flex-wrap sm:gap-6">
              <li className="flex items-center gap-2"><CalendarDays className="size-4 text-gold" aria-hidden />{eventDateLabel(e)}</li>
              {time && <li className="flex items-center gap-2"><Clock className="size-4 text-gold" aria-hidden />{time}</li>}
              <li className="flex items-center gap-2"><MapPin className="size-4 text-gold" aria-hidden />{e.venue_name || 'Lieu à confirmer'}</li>
            </ul>
          )}

          <div className="mt-10 flex flex-col gap-3 sm:flex-row sm:items-center">
            {open ? (
              <Link to="/reserver">
                <Button variant="gold" size="lg" className="w-full sm:w-auto" icon={<Ticket className="size-5" aria-hidden />}>
                  Réserver ma place
                </Button>
              </Link>
            ) : (
              <p className="rounded-lg bg-white/10 px-4 py-3 text-sm">{e ? bookingWindowText(state, e) : 'La billetterie ouvrira prochainement.'}</p>
            )}
            <Link to="/suivi" className="inline-flex items-center gap-1.5 px-2 py-2 text-sm font-semibold text-white/90 hover:text-gold">
              Suivre ma réservation <ArrowRight className="size-4" aria-hidden />
            </Link>
          </div>

          {open && data && data.capacity.total > 0 && (
            <p className="mt-6 text-sm text-white/75" aria-live="polite">
              {data.capacity.available > 0
                ? `${data.capacity.available} place${data.capacity.available > 1 ? 's' : ''} encore disponible${data.capacity.available > 1 ? 's' : ''} sur ${data.capacity.total}.`
                : 'Toutes les places sont attribuées : inscription possible sur liste d’attente.'}
            </p>
          )}
        </div>
      </section>

      {/* -------------------------------------------------------------- Tarifs */}
      {data && data.categories.length > 0 && (
        <section className="container-page py-16" aria-labelledby="titre-tarifs">
          <p className="eyebrow text-gold-dark">Billetterie</p>
          <h2 id="titre-tarifs" className="mt-2 text-3xl font-semibold">Les pass</h2>
          <p className="mt-3 max-w-2xl text-muted">
            Le pass couple réunit deux personnes placées côte à côte, à la même table. Chaque participant reçoit son propre billet nominatif.
          </p>
          <div className="mt-8 grid gap-6 md:grid-cols-2">
            {data.categories.map((c) => (
              <article key={c.code} className="card p-6">
                <div className="flex items-start justify-between gap-3">
                  <div>
                    <h3 className="text-xl font-semibold">{c.label}</h3>
                    {c.description && <p className="mt-1 text-sm text-muted">{c.description}</p>}
                  </div>
                  {c.code === 'staff' ? <Gem className="size-6 text-gold-dark" aria-hidden /> : <Users className="size-6 text-gold-dark" aria-hidden />}
                </div>
                <ul className="mt-5 divide-y divide-line">
                  {c.passes.map((p) => (
                    <li key={p.id} className="flex items-center justify-between gap-4 py-3">
                      <div>
                        <p className="font-semibold">{p.name}</p>
                        <p className="text-sm text-muted">
                          {p.seats_count === 2 ? '2 participants · 2 places côte à côte · 2 billets' : '1 participant · 1 billet'}
                        </p>
                      </div>
                      <p className="font-display text-2xl font-semibold text-burgundy">{formatCents(p.price_cents, e?.currency)}</p>
                    </li>
                  ))}
                </ul>
                {c.requires_verification && (
                  <p className="mt-3 text-xs text-muted">L’appartenance à cette catégorie est vérifiée par un gestionnaire avant confirmation.</p>
                )}
              </article>
            ))}
          </div>
        </section>
      )}

      {/* ---------------------------------------------------- Comment ça marche */}
      <section className="border-y border-line bg-white" aria-labelledby="titre-etapes">
        <div className="container-page py-16">
          <p className="eyebrow text-gold-dark">Mode d’emploi</p>
          <h2 id="titre-etapes" className="mt-2 text-3xl font-semibold">Comment ça marche</h2>
          <ol className="mt-8 grid gap-6 md:grid-cols-4">
            {[
              { icon: Ticket, title: 'Je réserve', text: 'Je choisis mon profil et mon pass, puis je renseigne les participants.' },
              { icon: CreditCard, title: 'Je paie', text: 'Je règle avec le moyen choisi en indiquant ma référence de réservation.' },
              { icon: CheckCircle2, title: 'L’équipe valide', text: 'Chaque paiement est vérifié manuellement. Mes places sont bloquées en attendant.' },
              { icon: Gem, title: 'Je reçois mes billets', text: 'Billets nominatifs avec QR code et placement (salle, table, place) par e-mail.' },
            ].map((s, i) => (
              <li key={s.title} className="relative rounded-2xl bg-ivory p-5">
                <span className="absolute top-4 right-4 font-display text-3xl text-gold-dark/30" aria-hidden>{i + 1}</span>
                <s.icon className="size-6 text-burgundy" aria-hidden />
                <h3 className="mt-3 font-sans text-base font-semibold">{s.title}</h3>
                <p className="mt-1 text-sm text-muted">{s.text}</p>
              </li>
            ))}
          </ol>
          <p className="mt-6 text-sm text-muted">Les places sont attribuées par l’organisation : aucun choix de siège n’est demandé lors de la réservation.</p>
        </div>
      </section>

      {/* ----------------------------------------------------- Infos pratiques */}
      {e && (
        <section className="container-page py-16" aria-labelledby="titre-infos">
          <p className="eyebrow text-gold-dark">Infos pratiques</p>
          <h2 id="titre-infos" className="mt-2 text-3xl font-semibold">Le jour J</h2>
          <dl className="mt-8 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
            {[
              { icon: CalendarDays, k: 'Date', v: eventDateLabel(e) },
              { icon: Clock, k: 'Horaires', v: [time, doors && `Ouverture des portes : ${doors}`].filter(Boolean).join(' · ') || 'À confirmer' },
              { icon: MapPin, k: 'Lieu', v: [e.venue_name, e.address].filter(Boolean).join(' — ') || 'À confirmer' },
              { icon: Shirt, k: 'Tenue', v: e.dress_code || 'Précisée prochainement' },
            ].map((x) => (
              <div key={x.k} className="card p-5">
                <dt className="flex items-center gap-2 text-sm text-muted"><x.icon className="size-4 text-burgundy" aria-hidden />{x.k}</dt>
                <dd className="mt-2 font-medium">{x.v}</dd>
              </div>
            ))}
          </dl>
          {e.access_conditions && <p className="mt-6 max-w-3xl text-sm whitespace-pre-line text-muted">{e.access_conditions}</p>}
          {open && (
            <div className="mt-10">
              <Link to="/reserver"><Button size="lg" icon={<Ticket className="size-5" aria-hidden />}>Réserver ma place</Button></Link>
            </div>
          )}
        </section>
      )}
    </>
  );
}
