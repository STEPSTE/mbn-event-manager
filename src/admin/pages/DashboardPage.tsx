// Tableau de bord : indicateurs clés, actions à traiter et graphiques.
import { Link } from 'react-router-dom';
import { AlertTriangle, ArrowRight, BadgeCheck, CreditCard, MailWarning, RefreshCw, Users, HandCoins } from 'lucide-react';
import { Button, Spinner } from '@/components/ui';
import { rpc } from '@/lib/api';
import { useAsync } from '@/lib/useAsync';
import { formatCents, formatShortDate } from '@shared/format.ts';
import { useAdmin } from '../AdminContext';
import { LoadError, PageHeader, StatCard } from '../components/common';
import { ChartCard, ColumnChart, HBarChart, RoomFillChart, SERIES } from '../components/charts';
import { useLive } from '../lib/useLive';
import type { DashboardData } from '../lib/types';

const dayLabel = (d: string) => new Intl.DateTimeFormat('fr-FR', { day: '2-digit', month: '2-digit', timeZone: 'UTC' }).format(new Date(`${d}T00:00:00Z`));
const timeLabel = (t: string) => new Intl.DateTimeFormat('fr-FR', { hour: '2-digit', minute: '2-digit', timeZone: 'Europe/Paris' }).format(new Date(t));
const pct = (v: number) => `${String(v).replace('.', ',')} %`;

function TodoItem({ count, label, to, icon }: { count: number; label: string; to: string; icon: React.ReactNode }) {
  return (
    <li>
      <Link to={to} className="flex items-center gap-3 rounded-xl border border-line bg-white px-4 py-3 text-sm shadow-sm hover:border-burgundy/40">
        <span className={count > 0 ? 'text-amber-700' : 'text-forest'}>{icon}</span>
        <span className="flex-1"><strong className="text-night">{count}</strong> <span className="text-muted">{label}</span></span>
        <ArrowRight className="size-4 text-muted" aria-hidden />
      </Link>
    </li>
  );
}

export default function DashboardPage() {
  const { eventId, event, can } = useAdmin();
  const { data, error, loading, reload } = useAsync(() => rpc<DashboardData>('admin_dashboard', { p_event_id: eventId }), [eventId]);
  useLive(reload, { eventId, tables: ['checkins', 'payments', 'seat_assignments'], intervalMs: 30_000 });

  if (error && !data) return <LoadError error={error} onRetry={reload} />;
  if (!data) return <Spinner />;
  const k = data.kpi;
  const s = k.bookings_by_status ?? {};

  return (
    <div className="space-y-6">
      <PageHeader
        title="Tableau de bord"
        eyebrow={event?.name}
        description="Vue d’ensemble en temps réel des réservations, du remplissage, des paiements et des entrées."
        actions={<Button variant="secondary" size="sm" loading={loading} onClick={() => void reload()} icon={<RefreshCw className="size-4" aria-hidden />}>Actualiser</Button>}
      />

      <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Remplissage" value={pct(k.fill_rate)} tone="gold"
          hint={`${k.seats_confirmed} confirmées · ${k.seats_temporary} provisoires · ${k.seats_available} libres / ${k.capacity_total}`} />
        <StatCard label="Réservations actives" value={k.bookings_active}
          hint={`${s.confirmed ?? 0} confirmées · ${s.pending ?? 0} en attente · ${s.waitlisted ?? 0} en liste d’attente`} />
        <StatCard label="Participants confirmés" value={k.participants_confirmed}
          hint={`${k.participants_registered} inscrits · ${k.tickets_active} billets actifs`} />
        {data.financial_visible ? (
          <StatCard label="Encaissé" value={formatCents(k.revenue_confirmed_cents)} tone="success"
            hint={`Attendu ${formatCents(k.expected_revenue_cents)} · reste ${formatCents(k.remaining_due_cents)}`} />
        ) : (
          <StatCard label="Présents" value={`${k.present} / ${k.participants_confirmed}`} hint={`Taux de présence ${pct(k.attendance_rate)}`} />
        )}
      </div>

      <section aria-labelledby="todo-title">
        <h2 id="todo-title" className="mb-3 text-base font-semibold text-night">À traiter</h2>
        <ul className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
          {can('payments.validate') && <TodoItem count={s.pending ?? 0} label="réservation(s) à encaisser sur place" to="/admin/encaissement" icon={<HandCoins className="size-5" aria-hidden />} />}
          {can('payments.read') && k.payments_declared > 0 && <TodoItem count={k.payments_declared} label="paiement(s) déclaré(s) à vérifier" to="/admin/paiements" icon={<CreditCard className="size-5" aria-hidden />} />}
          {can('bookings.read') && <TodoItem count={k.category_to_verify} label="catégorie(s) Administration à vérifier" to="/admin/reservations?verification=pending" icon={<BadgeCheck className="size-5" aria-hidden />} />}
          {can('bookings.read') && <TodoItem count={k.needs_attention} label="réservation(s) nécessitant une intervention" to="/admin/reservations?needs_attention=1" icon={<AlertTriangle className="size-5" aria-hidden />} />}
          {can('communications.send') && <TodoItem count={k.emails_failed} label="e-mail(s) en échec" to="/admin/communications?onglet=file&status=failed" icon={<MailWarning className="size-5" aria-hidden />} />}
        </ul>
      </section>

      <div className="grid gap-4 xl:grid-cols-2">
        <ChartCard title="Remplissage par salle" description="Places confirmées (payées) et provisoires (en attente de paiement) par rapport à la capacité."
          table={{ columns: ['Salle', 'Capacité', 'Confirmées', 'Provisoires', 'Présents'], rows: data.room_fill.map((r) => [r.name, r.capacity, r.confirmed, r.temporary, r.present]) }}>
          <RoomFillChart data={data.room_fill} />
        </ChartCard>
        <ChartCard title="Réservations par jour" description="Nouvelles réservations enregistrées (toutes sources)."
          table={{ columns: ['Jour', 'Réservations', 'Participants'], rows: data.bookings_per_day.map((d) => [formatShortDate(d.day) ?? d.day, d.bookings, d.participants]) }}>
          {data.bookings_per_day.length ? (
            <ColumnChart data={data.bookings_per_day} xKey="day" yKey="bookings" name="Réservations" xFormat={dayLabel} />
          ) : <p className="py-10 text-center text-sm text-muted">Aucune réservation pour l’instant.</p>}
        </ChartCard>
        <ChartCard title="Moyens de paiement choisis" description="Réservations actives par moyen de paiement."
          table={{ columns: ['Moyen', 'Réservations'], rows: data.method_split.map((m) => [m.label, m.bookings]) }}>
          <HBarChart data={data.method_split} labelKey="label" valueKey="bookings" name="Réservations" color={SERIES[3]} />
        </ChartCard>
        <ChartCard title="Participants par catégorie" description="Participants des réservations actives."
          table={{ columns: ['Catégorie', 'Participants'], rows: data.category_split.map((c) => [c.label, c.participants]) }}>
          <HBarChart data={data.category_split} labelKey="label" valueKey="participants" name="Participants" color={SERIES[2]} />
        </ChartCard>
        <ChartCard title="Pass vendus" description="Réservations actives par type de pass."
          table={{ columns: ['Pass', 'Réservations'], rows: data.pass_split.map((p) => [p.name, p.bookings]) }}>
          <HBarChart data={data.pass_split} labelKey="name" valueKey="bookings" name="Réservations" color={SERIES[1]} />
        </ChartCard>
        {data.financial_visible && (
          <ChartCard title="Encaissements validés par jour" description="Paiements validés par l’équipe (remboursements déduits)."
            table={{ columns: ['Jour', 'Montant'], rows: data.payments_per_day.map((d) => [formatShortDate(d.day) ?? d.day, formatCents(d.amount_cents)]) }}>
            {data.payments_per_day.length ? (
              <ColumnChart data={data.payments_per_day} xKey="day" yKey="amount_cents" name="Encaissé" xFormat={dayLabel}
                format={(v) => formatCents(v)} axisFormat={(v) => `${Math.round(v / 100)} €`} />
            ) : <p className="py-10 text-center text-sm text-muted">Aucun paiement validé.</p>}
          </ChartCard>
        )}
        <ChartCard title="Arrivées le soir de l’événement" description={`Entrées validées par tranche de 15 minutes — ${k.present} présent(s), taux ${pct(k.attendance_rate)}.`}
          table={{ columns: ['Heure', 'Entrées'], rows: data.checkins_timeline.map((c) => [timeLabel(c.t), c.count]) }}>
          {data.checkins_timeline.length ? (
            <ColumnChart data={data.checkins_timeline} xKey="t" yKey="count" name="Entrées" xFormat={timeLabel} color={SERIES[2]} />
          ) : (
            <p className="flex items-center justify-center gap-2 py-10 text-sm text-muted"><Users className="size-4" aria-hidden />Aucune entrée enregistrée.</p>
          )}
        </ChartCard>
      </div>
    </div>
  );
}
