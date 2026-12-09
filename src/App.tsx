import { lazy, Suspense } from 'react';
import { createBrowserRouter, RouterProvider } from 'react-router-dom';
import { Spinner } from '@/components/ui';
import { ToastProvider } from '@/components/Toaster';
import { isConfigured } from '@/lib/env';
import { PublicEventProvider } from '@/public/PublicEventContext';
import { PublicLayout } from '@/public/PublicLayout';
import { HomePage } from '@/public/pages/HomePage';
import { BookingPage } from '@/public/pages/BookingPage';
import { ConfirmationPage } from '@/public/pages/ConfirmationPage';
import { TrackingPage, TrackingRequestPage } from '@/public/pages/TrackingPages';
import {
  ContactPage, FaqPage, LegalNoticePage, NotFoundPage, PrivacyPage, TermsPage, TicketPage,
} from '@/public/pages/InfoPages';

// Le back-office est chargé à la demande (code séparé du site public)
const AdminApp = lazy(() => import('@/admin/AdminApp'));

const router = createBrowserRouter([
  {
    path: '/admin/*',
    element: (
      <Suspense fallback={<Spinner className="min-h-dvh" label="Chargement de l’administration…" />}>
        <AdminApp />
      </Suspense>
    ),
  },
  {
    element: <PublicEventProvider><PublicLayout /></PublicEventProvider>,
    children: [
      { index: true, element: <HomePage /> },
      { path: 'reserver', element: <BookingPage /> },
      { path: 'reservation/confirmee', element: <ConfirmationPage /> },
      { path: 'suivi', element: <TrackingRequestPage /> },
      { path: 'suivi/:reference', element: <TrackingPage /> },
      { path: 'billet/:token', element: <TicketPage /> },
      { path: 'faq', element: <FaqPage /> },
      { path: 'contact', element: <ContactPage /> },
      { path: 'mentions-legales', element: <LegalNoticePage /> },
      { path: 'confidentialite', element: <PrivacyPage /> },
      { path: 'conditions', element: <TermsPage /> },
      { path: '*', element: <NotFoundPage /> },
    ],
  },
]);

function ConfigurationMissing() {
  return (
    <div className="flex min-h-dvh items-center justify-center bg-night p-6 text-white">
      <div className="max-w-lg">
        <h1 className="font-display text-3xl">Configuration requise</h1>
        <p className="mt-4 text-white/80">
          Les variables <code className="text-gold">VITE_SUPABASE_URL</code> et <code className="text-gold">VITE_SUPABASE_ANON_KEY</code> ne sont pas définies.
          Consultez le guide d’installation (docs/INSTALLATION.md).
        </p>
      </div>
    </div>
  );
}

export function App() {
  if (!isConfigured) return <ConfigurationMissing />;
  return (
    <ToastProvider>
      <RouterProvider router={router} />
    </ToastProvider>
  );
}
