// Mise en page du back-office : barre latérale (bureau), tiroir (mobile),
// sélecteur d'événement et menu du compte.
import { useEffect, useState } from 'react';
import { Link, NavLink, Outlet, useLocation } from 'react-router-dom';
import { ExternalLink, LogOut, Menu, UserCircle2, X } from 'lucide-react';
import { cn } from '@/lib/cn';
import { useAdmin } from './AdminContext';
import { visibleNav } from './nav';

function Brand() {
  return (
    <Link to="/admin" className="flex items-center gap-3 px-2">
      <span className="flex h-10 w-14 items-center justify-center overflow-hidden rounded-lg bg-white p-1"><img src="/brand/logo-mbn.png" alt="MBN" className="max-h-full max-w-full object-contain" /></span>
      <span className="leading-tight">
        <span className="block font-display text-sm font-semibold text-white">MBN Event Manager</span>
        <span className="block text-[11px] tracking-wider text-gold uppercase">Back-office</span>
      </span>
    </Link>
  );
}

function NavContent({ onNavigate }: { onNavigate?: () => void }) {
  const { canAny } = useAdmin();
  const groups = visibleNav(canAny);
  return (
    <nav aria-label="Navigation du back-office" className="flex-1 space-y-6 overflow-y-auto px-3 py-6">
      {groups.map((g) => (
        <div key={g.label}>
          <p className="px-3 text-[11px] font-semibold tracking-widest text-white/45 uppercase">{g.label}</p>
          <ul className="mt-2 space-y-0.5">
            {g.items.map((item) => (
              <li key={item.to}>
                <NavLink
                  to={`/admin/${item.to}`}
                  onClick={onNavigate}
                  className={({ isActive }) => cn(
                    'flex items-center gap-3 rounded-lg px-3 py-2 text-sm font-medium transition-colors',
                    isActive ? 'bg-white/10 text-gold' : 'text-white/80 hover:bg-white/5 hover:text-white',
                  )}
                >
                  <item.icon className="size-4.5 shrink-0" aria-hidden />
                  {item.label}
                </NavLink>
              </li>
            ))}
          </ul>
        </div>
      ))}
    </nav>
  );
}

function AccountBlock({ onNavigate }: { onNavigate?: () => void }) {
  const { me, signOut } = useAdmin();
  return (
    <div className="border-t border-white/10 p-3">
      <NavLink to="/admin/compte" onClick={onNavigate}
        className="flex items-center gap-3 rounded-lg px-3 py-2 text-sm text-white/85 hover:bg-white/5">
        <UserCircle2 className="size-5 shrink-0 text-gold" aria-hidden />
        <span className="min-w-0">
          <span className="block truncate font-medium">{me?.full_name || me?.email}</span>
          <span className="block truncate text-xs text-white/50">{me?.roles.map((r) => r.name).join(', ') || 'Aucun rôle'}</span>
        </span>
      </NavLink>
      <button type="button" onClick={() => void signOut()}
        className="mt-1 flex w-full cursor-pointer items-center gap-3 rounded-lg px-3 py-2 text-sm text-white/70 hover:bg-white/5 hover:text-white">
        <LogOut className="size-4.5" aria-hidden /> Se déconnecter
      </button>
    </div>
  );
}

function EventSwitcher() {
  const { me, event, setEventId } = useAdmin();
  if (!me || me.events.length === 0) return null;
  if (me.events.length === 1) {
    return <p className="truncate text-sm font-semibold text-night">{event?.name}</p>;
  }
  return (
    <label className="flex items-center gap-2 text-sm">
      <span className="sr-only">Événement géré</span>
      <select value={event?.id} onChange={(e) => setEventId(e.target.value)}
        className="h-9 max-w-[260px] rounded-lg border border-night/15 bg-white px-2 text-sm font-semibold">
        {me.events.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
      </select>
    </label>
  );
}

export function AdminLayout() {
  const [open, setOpen] = useState(false);
  const { event } = useAdmin();
  const location = useLocation();
  useEffect(() => {
    setOpen(false);
  }, [location.pathname]);

  return (
    <div className="on-light min-h-dvh bg-ivory text-night lg:grid lg:grid-cols-[260px_1fr]">
      <a href="#admin-main" className="sr-only-focusable">Aller au contenu</a>
      {/* Barre latérale (bureau) */}
      <aside className="sticky top-0 hidden h-dvh flex-col bg-night lg:flex">
        <div className="border-b border-white/10 py-5"><Brand /></div>
        <NavContent />
        <AccountBlock />
      </aside>

      {/* Tiroir (mobile) */}
      {open && (
        <div className="fixed inset-0 z-40 lg:hidden" role="dialog" aria-modal="true" aria-label="Menu">
          <button type="button" className="absolute inset-0 bg-night/60" aria-label="Fermer le menu" onClick={() => setOpen(false)} />
          <div className="relative flex h-full w-[82%] max-w-xs flex-col bg-night shadow-2xl">
            <div className="flex items-center justify-between border-b border-white/10 py-4 pr-3">
              <Brand />
              <button type="button" onClick={() => setOpen(false)} className="cursor-pointer rounded-md p-2 text-white/80 hover:bg-white/10" aria-label="Fermer le menu">
                <X className="size-5" aria-hidden />
              </button>
            </div>
            <NavContent onNavigate={() => setOpen(false)} />
            <AccountBlock onNavigate={() => setOpen(false)} />
          </div>
        </div>
      )}

      <div className="flex min-w-0 flex-col">
        <header className="sticky top-0 z-30 flex h-14 items-center gap-3 border-b border-line bg-white/95 px-4 backdrop-blur sm:px-6">
          <button type="button" onClick={() => setOpen(true)} className="cursor-pointer rounded-md p-2 hover:bg-night/5 lg:hidden" aria-label="Ouvrir le menu">
            <Menu className="size-5" aria-hidden />
          </button>
          <div className="min-w-0 flex-1"><EventSwitcher /></div>
          {event?.is_demo && (
            <span className="hidden rounded-full bg-amber-100 px-3 py-1 text-xs font-semibold text-amber-900 sm:inline">Données de démonstration</span>
          )}
          <a href="/" target="_blank" rel="noopener noreferrer" className="inline-flex items-center gap-1.5 rounded-lg px-2 py-1.5 text-sm font-medium text-burgundy hover:bg-burgundy-50">
            <ExternalLink className="size-4" aria-hidden /><span className="hidden sm:inline">Site public</span>
          </a>
        </header>
        <main id="admin-main" className="mx-auto w-full max-w-[1400px] flex-1 px-4 py-6 sm:px-6 lg:py-8">
          <Outlet />
        </main>
      </div>
    </div>
  );
}
