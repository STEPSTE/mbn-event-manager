// QR codes d'inscription : un pour les étudiants, un pour l'administration.
// Chacun ouvre le formulaire avec le profil déjà connu (aucun choix de profil
// à faire dans le formulaire). À imprimer ou à projeter.
import { useRef } from 'react';
import { Download, GraduationCap, Building2, Printer } from 'lucide-react';
import { Button, CopyButton } from '@/components/ui';
import { QrCode } from '@/components/QrCode';
import { env } from '@/lib/env';
import { downloadBytes } from '@/lib/download';
import { bookingUrl, type QrProfile } from '@/public/booking/profile';
import { useAdmin } from '../AdminContext';
import { PageHeader } from '../components/common';

const CARDS: Array<{ profile: QrProfile; title: string; audience: string; icon: typeof GraduationCap }> = [
  { profile: 'student', title: 'QR code Étudiants', audience: 'À afficher dans les salles de cours et à partager aux classes.', icon: GraduationCap },
  { profile: 'staff', title: 'QR code Administration', audience: 'Réservé au personnel : le profil reste vérifié par un gestionnaire.', icon: Building2 },
];

export default function QrCodesPage() {
  const { event } = useAdmin();
  return (
    <div>
      <PageHeader eyebrow="Inscriptions" title="QR codes d’inscription"
        description="Chaque QR code ouvre le formulaire avec le bon profil : l’étudiant ou le membre du personnel n’a plus à le choisir."
        actions={<Button variant="secondary" icon={<Printer className="size-4" aria-hidden />} onClick={() => window.print()}>Imprimer</Button>} />
      <div className="grid gap-6 md:grid-cols-2">
        {CARDS.map((c) => <QrCard key={c.profile} {...c} eventName={event?.name ?? ''} />)}
      </div>
    </div>
  );
}

function QrCard({ profile, title, audience, icon: Icon, eventName }: (typeof CARDS)[number] & { eventName: string }) {
  const url = bookingUrl(env.siteUrl, profile);
  const ref = useRef<HTMLDivElement>(null);
  const download = () => {
    const svg = ref.current?.querySelector('svg');
    if (!svg) return;
    const xml = new XMLSerializer().serializeToString(svg);
    const bytes = new TextEncoder().encode(xml.startsWith('<svg') && !xml.includes('xmlns=') ? xml.replace('<svg', '<svg xmlns="http://www.w3.org/2000/svg"') : xml);
    downloadBytes(bytes, `qr-inscription-${profile === 'student' ? 'etudiants' : 'administration'}.svg`, 'image/svg+xml');
  };
  return (
    <section className="flex flex-col items-center rounded-[24px] border border-line bg-white p-6 text-center shadow-sm break-inside-avoid" aria-label={title}>
      <span className="inline-flex items-center gap-2 rounded-full bg-night px-3 py-1 text-xs font-bold text-gold">
        <Icon className="size-4" aria-hidden />{profile === 'student' ? 'Étudiants' : 'Administration'}
      </span>
      <h2 className="mt-3 font-display text-xl font-semibold text-night">{title}</h2>
      <p className="mt-1 text-sm text-muted">{eventName}</p>
      <div ref={ref} className="mt-4 rounded-2xl border-4 border-night p-2">
        <QrCode value={url} size={240} label={`${title} : ${url}`} />
      </div>
      <p className="mt-3 font-mono text-xs break-all text-night">{url}</p>
      <p className="mt-2 text-sm text-muted">{audience}</p>
      <div className="mt-4 flex flex-wrap justify-center gap-2 print:hidden">
        <Button size="sm" variant="secondary" icon={<Download className="size-4" aria-hidden />} onClick={download}>Télécharger (SVG)</Button>
        <CopyButton value={url} label="Copier le lien" />
      </div>
    </section>
  );
}
