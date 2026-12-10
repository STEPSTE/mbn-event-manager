// Navigation du back-office : chaque entrée n'est visible qu'avec l'une des
// permissions indiquées (le serveur revérifie chaque action).
import {
  BarChart3, ClipboardList, CreditCard, Database, FileSpreadsheet, HandCoins, LayoutDashboard, LayoutGrid, Mail,
  QrCode, ScanLine, Settings, ShieldCheck, Ticket, UserCog, Users, type LucideIcon,
} from 'lucide-react';

export interface NavItem {
  to: string;
  label: string;
  icon: LucideIcon;
  any: string[];
}

export interface NavGroup {
  label: string;
  items: NavItem[];
}

export const NAV: NavGroup[] = [
  {
    label: 'Pilotage',
    items: [
      { to: 'tableau-de-bord', label: 'Tableau de bord', icon: LayoutDashboard, any: ['dashboard.read'] },
      { to: 'rapports', label: 'Rapports et exports', icon: FileSpreadsheet, any: ['reports.read', 'reports.financial'] },
    ],
  },
  {
    label: 'Billetterie',
    items: [
      { to: 'encaissement', label: 'Encaissement sur place', icon: HandCoins, any: ['payments.validate'] },
      { to: 'reservations', label: 'Réservations', icon: ClipboardList, any: ['bookings.read'] },
      { to: 'paiements', label: 'Paiements', icon: CreditCard, any: ['payments.read'] },
      { to: 'participants', label: 'Participants', icon: Users, any: ['participants.read'] },
      { to: 'billets', label: 'Billets', icon: Ticket, any: ['tickets.read'] },
    ],
  },
  {
    label: 'Placement',
    items: [
      { to: 'placement', label: 'Plan de placement', icon: LayoutGrid, any: ['placement.read'] },
      { to: 'salles', label: 'Salles et plans', icon: BarChart3, any: ['rooms.manage'] },
    ],
  },
  {
    label: 'Accueil',
    items: [
      { to: 'controle', label: 'Contrôle des entrées', icon: ScanLine, any: ['checkin.scan'] },
    ],
  },
  {
    label: 'Communication',
    items: [
      { to: 'communications', label: 'E-mails', icon: Mail, any: ['communications.send', 'communications.templates'] },
      { to: 'qr-codes', label: 'QR codes d’inscription', icon: QrCode, any: ['event.manage', 'communications.send'] },
    ],
  },
  {
    label: 'Administration',
    items: [
      { to: 'utilisateurs', label: 'Utilisateurs et rôles', icon: UserCog, any: ['users.manage'] },
      { to: 'journal', label: "Journal d'audit", icon: ShieldCheck, any: ['audit.read'] },
      { to: 'parametres', label: 'Paramètres', icon: Settings, any: ['event.manage'] },
      { to: 'donnees', label: 'Données personnelles', icon: Database, any: ['data.manage'] },
    ],
  },
];

export function visibleNav(canAny: (...p: string[]) => boolean): NavGroup[] {
  return NAV.map((g) => ({ ...g, items: g.items.filter((i) => canAny(...i.any)) })).filter((g) => g.items.length > 0);
}

export function firstAllowedPath(canAny: (...p: string[]) => boolean): string {
  for (const g of NAV) for (const i of g.items) if (canAny(...i.any)) return i.to;
  return 'compte';
}
