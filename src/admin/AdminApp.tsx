// Back-office MBN Event Manager (chargé à la demande depuis /admin).
import { lazy, Suspense, type ReactNode } from 'react';
import { Navigate, Route, Routes } from 'react-router-dom';
import { ShieldAlert } from 'lucide-react';
import { Alert, Button, EmptyState, Spinner } from '@/components/ui';
import { AdminProvider, useAdmin } from './AdminContext';
import { AdminLayout } from './AdminLayout';
import { firstAllowedPath } from './nav';
import { LoginPage, SetPasswordPage } from './pages/AuthPages';

const DashboardPage = lazy(() => import('./pages/DashboardPage'));
const BookingsPage = lazy(() => import('./pages/BookingsPage'));
const BookingDetailPage = lazy(() => import('./pages/BookingDetailPage'));
const PaymentsPage = lazy(() => import('./pages/PaymentsPage'));
const CollectionPage = lazy(() => import('./pages/CollectionPage'));
const QrCodesPage = lazy(() => import('./pages/QrCodesPage'));
const ParticipantsPage = lazy(() => import('./pages/ParticipantsPage'));
const TicketsPage = lazy(() => import('./pages/TicketsPage'));
const PlacementPage = lazy(() => import('./pages/PlacementPage'));
const RoomsPage = lazy(() => import('./pages/RoomsPage'));
const RoomEditorPage = lazy(() => import('./pages/RoomEditorPage'));
const CheckinPage = lazy(() => import('./pages/CheckinPage'));
const CommunicationsPage = lazy(() => import('./pages/CommunicationsPage'));
const ReportsPage = lazy(() => import('./pages/ReportsPage'));
const UsersPage = lazy(() => import('./pages/UsersPage'));
const AuditPage = lazy(() => import('./pages/AuditPage'));
const SettingsPage = lazy(() => import('./pages/SettingsPage'));
const DataPage = lazy(() => import('./pages/DataPage'));
const AccountPage = lazy(() => import('./pages/AccountPage'));

function Guard({ any, children }: { any: string[]; children: ReactNode }) {
  const { canAny } = useAdmin();
  if (!canAny(...any)) {
    return (
      <EmptyState icon={<ShieldAlert className="size-8" aria-hidden />} title="Accès non autorisé">
        Votre rôle ne permet pas d’accéder à cette section. Contactez un super administrateur si nécessaire.
      </EmptyState>
    );
  }
  return <Suspense fallback={<Spinner />}>{children}</Suspense>;
}

function RequireSession() {
  const { status, eventId, signOut, reloadMe, passwordRecovery } = useAdmin();
  if (passwordRecovery) return <Navigate to="/admin/mot-de-passe" replace />;
  if (status === 'loading') return <Spinner className="min-h-dvh" label="Vérification de la session…" />;
  if (status === 'signed_out' || status === 'forbidden') return <Navigate to="/admin/connexion" replace />;
  if (status === 'error') {
    return (
      <div className="flex min-h-dvh items-center justify-center p-6">
        <Alert tone="error" title="Connexion au serveur impossible" action={
          <div className="flex gap-2">
            <Button size="sm" onClick={() => void reloadMe()}>Réessayer</Button>
            <Button size="sm" variant="secondary" onClick={() => void signOut()}>Se déconnecter</Button>
          </div>
        }>
          Le back-office n’a pas pu charger votre profil.
        </Alert>
      </div>
    );
  }
  if (!eventId) {
    return (
      <div className="flex min-h-dvh items-center justify-center p-6">
        <Alert tone="warning" title="Aucun événement">Aucun événement n’est encore configuré dans la base de données.</Alert>
      </div>
    );
  }
  return <AdminLayout />;
}

function Home() {
  const { canAny } = useAdmin();
  return <Navigate to={`/admin/${firstAllowedPath(canAny)}`} replace />;
}

export default function AdminApp() {
  return (
    <AdminProvider>
      <Routes>
        <Route path="connexion" element={<LoginPage />} />
        <Route path="mot-de-passe" element={<SetPasswordPage />} />
        <Route element={<RequireSession />}>
          <Route index element={<Home />} />
          <Route path="tableau-de-bord" element={<Guard any={['dashboard.read']}><DashboardPage /></Guard>} />
          <Route path="reservations" element={<Guard any={['bookings.read']}><BookingsPage /></Guard>} />
          <Route path="reservations/:id" element={<Guard any={['bookings.read']}><BookingDetailPage /></Guard>} />
          <Route path="encaissement" element={<Guard any={['payments.validate']}><CollectionPage /></Guard>} />
          <Route path="qr-codes" element={<Guard any={['event.manage', 'communications.send']}><QrCodesPage /></Guard>} />
          <Route path="paiements" element={<Guard any={['payments.read']}><PaymentsPage /></Guard>} />
          <Route path="participants" element={<Guard any={['participants.read']}><ParticipantsPage /></Guard>} />
          <Route path="billets" element={<Guard any={['tickets.read']}><TicketsPage /></Guard>} />
          <Route path="placement" element={<Guard any={['placement.read']}><PlacementPage /></Guard>} />
          <Route path="salles" element={<Guard any={['rooms.manage']}><RoomsPage /></Guard>} />
          <Route path="salles/:roomId/editeur" element={<Guard any={['rooms.manage']}><RoomEditorPage /></Guard>} />
          <Route path="controle" element={<Guard any={['checkin.scan']}><CheckinPage /></Guard>} />
          <Route path="communications" element={<Guard any={['communications.send', 'communications.templates']}><CommunicationsPage /></Guard>} />
          <Route path="rapports" element={<Guard any={['reports.read', 'reports.financial']}><ReportsPage /></Guard>} />
          <Route path="utilisateurs" element={<Guard any={['users.manage']}><UsersPage /></Guard>} />
          <Route path="journal" element={<Guard any={['audit.read']}><AuditPage /></Guard>} />
          <Route path="parametres" element={<Guard any={['event.manage']}><SettingsPage /></Guard>} />
          <Route path="donnees" element={<Guard any={['data.manage']}><DataPage /></Guard>} />
          <Route path="compte" element={<Suspense fallback={<Spinner />}><AccountPage /></Suspense>} />
          <Route path="*" element={<Home />} />
        </Route>
      </Routes>
    </AdminProvider>
  );
}
