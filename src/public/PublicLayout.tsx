import { useEffect, useState } from 'react';
import { Link, NavLink, Outlet, useLocation } from 'react-router-dom';
import { Menu, Sparkles, X } from 'lucide-react';
import { cn } from '@/lib/cn';
import { usePublicEvent } from './PublicEventContext';

const NAV = [
  { to: '/reserver', label: 'Réserver' },
  { to: '/suivi', label: 'Suivre ma réservation' },
  { to: '/faq', label: 'Questions fréquentes' },
  { to: '/contact', label: 'Contact' },
];

export function PublicLayout() {
  const { data } = usePublicEvent();
  const [open, setOpen] = useState(false);
  const location = useLocation();
  useEffect(() => { setOpen(false); }, [location.pathname]);
  useEffect(() => { window.scrollTo(0, 0); }, [location.pathname]);
  const eventName = data?.event.name ?? 'Gala de Noël MBN';
  const org = data?.event.organization_name ?? 'MBN Global Education';

  return (
    <div className="flex min-h-dvh flex-col">
      <a href="#contenu" className="sr-only-focusable fixed top-2 left-2 z-50 rounded-md bg-gold px-3 py-2 text-sm font-semibold text-night">
        Aller au contenu
      </a>
      {data?.event.is_demo && (
        <div className="bg-amber-100 px-4 py-1.5 text-center text-xs font-medium text-amber-950">
          Environnement de démonstration — aucune réservation réelle.
        </div>
      )}
      <header className="sticky top-0 z-40 border-b border-white/10 bg-night/95 text-white backdrop-blur">
        <div className="container-page flex h-16 items-center justify-between gap-4">
          <Link to="/" className="flex items-center gap-2.5" aria-label={`${eventName} — accueil`}>
            <span className="flex size-9 items-center justify-center rounded-lg bg-gold/15 ring-1 ring-gold/40">
              <Sparkles className="size-4.5 text-gold" aria-hidden />
            </span>
            <span className="leading-tight">
              <span className="block font-display text-[17px] font-semibold">{eventName}</span>
              <span className="block text-[11px] tracking-[0.18em] text-gold uppercase">{org}</span>
            </span>
          </Link>
          <nav aria-label="Navigation principale" className="hidden md:block">
            <ul className="flex items-center gap-1">
              {NAV.map((n) => (
                <li key={n.to}>
                  <NavLink
                    to={n.to}
                    className={({ isActive }) => cn(
                      'rounded-md px-3 py-2 text-sm font-medium transition-colors',
                      n.to === '/reserver'
                        ? 'ml-2 bg-gold text-night hover:bg-gold-300'
                        : isActive ? 'text-gold' : 'text-white/85 hover:text-white',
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
          <nav id="menu-mobile" aria-label="Navigation mobile" className="border-t border-white/10 md:hidden">
            <ul className="container-page flex flex-col py-2">
              {NAV.map((n) => (
                <li key={n.to}>
                  <NavLink to={n.to} className={({ isActive }) => cn('block rounded-md px-3 py-3 text-base', isActive ? 'text-gold' : 'text-white')}>
                    {n.label}
                  </NavLink>
                </li>
              ))}
            </ul>
          </nav>
        )}
      </header>

      <main id="contenu" className="on-light flex-1" tabIndex={-1}>
        <Outlet />
      </main>

      <footer className="bg-night text-white/80">
        <div className="container-page grid gap-8 py-10 sm:grid-cols-3">
          <div>
            <p className="font-display text-lg text-white">{eventName}</p>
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
          © {new Date().getFullYear()} {org}
        </div>
      </footer>
    </div>
  );
}
