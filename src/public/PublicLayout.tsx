import { useEffect, useState } from 'react';
import { Link, NavLink, Outlet, useLocation } from 'react-router-dom';
import { CircleHelp, Home, ListChecks, Menu, Ticket, X } from 'lucide-react';
import { cn } from '@/lib/cn';
import { usePublicEvent } from './PublicEventContext';

const NAV = [
  { to: '/reserver', label: 'Réserver' },
  { to: '/suivi', label: 'Suivre ma réservation' },
  { to: '/faq', label: 'Questions fréquentes' },
  { to: '/contact', label: 'Contact' },
];

/** Barre de navigation flottante (mobile), détachée du fond animé. */
const BOTTOM_NAV = [
  { to: '/', label: 'Accueil', icon: Home, end: true },
  { to: '/reserver', label: 'Réserver', icon: Ticket, end: false },
  { to: '/suivi', label: 'Suivi', icon: ListChecks, end: false },
  { to: '/faq', label: 'Aide', icon: CircleHelp, end: false },
];

/** Pages qui composent elles-mêmes leur mise en page sur le fond animé. */
const FULL_BLEED = new Set(['/', '/reserver']);

export function Logo({ className }: { className?: string }) {
  return <img src="/brand/logo-mbn.png" alt="MBN Global Education" width={347} height={222} className={cn('h-11 w-auto', className)} />;
}

export function PublicLayout() {
  const { data } = usePublicEvent();
  const [open, setOpen] = useState(false);
  const location = useLocation();
  useEffect(() => { setOpen(false); }, [location.pathname]);
  useEffect(() => { window.scrollTo(0, 0); }, [location.pathname]);
  const eventName = data?.event.name ?? 'Gala de Noël MBN';
  const org = data?.event.organization_name ?? 'MBN Global Education';
  const fullBleed = FULL_BLEED.has(location.pathname);

  return (
    <div className="public-bg flex min-h-dvh flex-col">
      <a href="#contenu" className="sr-only-focusable fixed top-2 left-2 z-50 rounded-md bg-gold px-3 py-2 text-sm font-semibold text-night">
        Aller au contenu
      </a>
      {data?.event.is_demo && (
        <div className="bg-amber-100 px-4 py-1.5 text-center text-xs font-medium text-amber-950">
          Environnement de démonstration — aucune réservation réelle.
        </div>
      )}
      <header className="sticky top-0 z-40 bg-white text-night shadow-[0_6px_18px_rgb(6_10_40/0.25)]">
        <div className="container-page flex h-16 items-center justify-between gap-4">
          <Link to="/" className="flex items-center gap-2.5" aria-label={`${eventName} — accueil`}>
            <Logo />
            <span className="leading-tight">
              <span className="block font-display text-[15px] font-bold">{eventName}</span>
              <span className="block text-[11px] font-semibold tracking-[0.14em] text-mbn uppercase">{org}</span>
            </span>
          </Link>
          <nav aria-label="Navigation principale" className="hidden md:block">
            <ul className="flex items-center gap-1">
              {NAV.map((n) => (
                <li key={n.to}>
                  <NavLink
                    to={n.to}
                    className={({ isActive }) => cn(
                      'rounded-lg px-3 py-2 text-sm font-semibold transition-colors',
                      n.to === '/reserver'
                        ? 'ml-2 bg-burgundy text-white hover:bg-burgundy-700'
                        : isActive ? 'text-burgundy' : 'text-night hover:text-burgundy',
                    )}
                  >
                    {n.label}
                  </NavLink>
                </li>
              ))}
            </ul>
          </nav>
          <button
            type="button"
            className="cursor-pointer rounded-md p-2 md:hidden"
            aria-expanded={open}
            aria-controls="menu-mobile"
            onClick={() => setOpen((o) => !o)}
          >
            {open ? <X className="size-6" aria-hidden /> : <Menu className="size-6" aria-hidden />}
            <span className="sr-only">{open ? 'Fermer le menu' : 'Ouvrir le menu'}</span>
          </button>
        </div>
        {open && (
          <nav id="menu-mobile" aria-label="Navigation mobile" className="border-t border-line md:hidden">
            <ul className="container-page flex flex-col py-2">
              {[...NAV, { to: '/mentions-legales', label: 'Mentions légales' }].map((n) => (
                <li key={n.to}>
                  <NavLink to={n.to} className={({ isActive }) => cn('block rounded-md px-3 py-3 text-base font-medium', isActive ? 'text-burgundy' : 'text-night')}>
                    {n.label}
                  </NavLink>
                </li>
              ))}
            </ul>
          </nav>
        )}
      </header>

      <main id="contenu" className="on-light flex-1 pb-24 md:pb-0" tabIndex={-1}>
        {fullBleed ? <Outlet /> : (
          <div className="mx-auto w-full max-w-6xl px-3 py-6 sm:px-6 sm:py-10">
            <div className="rounded-[28px] bg-ivory/95 shadow-deep backdrop-blur-sm">
              <Outlet />
            </div>
          </div>
        )}
      </main>

      <footer className="bg-night text-white/80">
        <div className="container-page grid gap-8 py-10 sm:grid-cols-3">
          <div>
            <span className="inline-flex rounded-xl bg-white p-1.5"><Logo className="h-12" /></span>
            <p className="mt-3 font-display text-base text-white">{eventName}</p>
            <p className="mt-1 text-sm">{org}</p>
            {data?.event.contact_email && (
              <p className="mt-3 text-sm">
                <a className="underline underline-offset-2 hover:text-gold" href={`mailto:${data.event.contact_email}`}>{data.event.contact_email}</a>
              </p>
            )}
          </div>
          <nav aria-label="Informations">
            <ul className="space-y-2 text-sm">
              <li><Link className="hover:text-gold" to="/faq">Questions fréquentes</Link></li>
              <li><Link className="hover:text-gold" to="/suivi">Suivre ma réservation</Link></li>
              <li><Link className="hover:text-gold" to="/contact">Contact</Link></li>
            </ul>
          </nav>
          <nav aria-label="Mentions légales">
            <ul className="space-y-2 text-sm">
              <li><Link className="hover:text-gold" to="/mentions-legales">Mentions légales</Link></li>
              <li><Link className="hover:text-gold" to="/confidentialite">Politique de confidentialité</Link></li>
              <li><Link className="hover:text-gold" to="/conditions">Conditions de participation</Link></li>
            </ul>
          </nav>
        </div>
        <div className="border-t border-white/10 py-4 text-center text-xs text-white/60">
          © {new Date().getFullYear()} {org} · Photo : Mai Sakura / Unsplash
        </div>
      </footer>

      <nav aria-label="Raccourcis" className="fixed inset-x-3.5 bottom-4 z-40 md:hidden">
        <ul className="flex justify-between gap-1.5 rounded-3xl bg-night p-2 shadow-[0_10px_28px_rgb(5_10_40/0.45)]">
          {BOTTOM_NAV.map((n) => (
            <li key={n.to} className="flex-1">
              <NavLink
                to={n.to}
                end={n.end}
                className={({ isActive }) => cn(
                  'flex min-h-12 items-center justify-center gap-1.5 rounded-2xl text-xs font-bold',
                  isActive ? 'bg-gold text-night' : 'flex-col gap-0.5 text-[11px] font-semibold text-white/80',
                )}
              >
                <n.icon className="size-5" aria-hidden />
                {n.label}
              </NavLink>
            </li>
          ))}
        </ul>
      </nav>
    </div>
  );
}
