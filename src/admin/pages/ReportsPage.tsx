// Rapports : listes de participants, placement, présence, finances, synthèse.
// Chaque rapport est calculé par la base (droits vérifiés côté serveur) puis
// prévisualisé et exportable en CSV, Excel ou PDF.
import { useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { FileSpreadsheet, Lock } from 'lucide-react';
import { Alert, Spinner } from '@/components/ui';
import { rpc } from '@/lib/api';
import { useAsync } from '@/lib/useAsync';
import { cn } from '@/lib/cn';
import { useAdmin } from '../AdminContext';
import { ExportButtons, LoadError, PageHeader } from '../components/common';
import { exportCsv, exportPdf, exportXlsx } from '../lib/export';
import type { ReportResult } from '../lib/types';

interface ReportDef { kind: string; label: string; description: string; financial?: boolean }
const GROUPS: Array<{ title: string; reports: ReportDef[] }> = [
  { title: 'Participants', reports: [
    { kind: 'participants_all', label: 'Liste générale', description: 'Tous les participants des réservations actives.' },
    { kind: 'participants_students', label: 'Étudiants', description: 'Participants de la catégorie Étudiant.' },
    { kind: 'participants_staff', label: 'Administration', description: 'Membres de l’administration.' },
    { kind: 'by_institution', label: 'Par établissement', description: 'Effectifs regroupés par établissement / service.' },
  ] },
  { title: 'Placement', reports: [
    { kind: 'by_room', label: 'Par salle', description: 'Participants triés par salle.' },
    { kind: 'by_table', label: 'Par table', description: 'Participants triés par salle, table et place.' },
    { kind: 'seating_plan', label: 'Plan de placement', description: 'Liste à afficher ou imprimer pour l’accueil.' },
  ] },
  { title: 'Présence', reports: [
    { kind: 'attendance', label: 'Présences', description: 'Entrées enregistrées (heure, méthode, agent).' },
    { kind: 'absent', label: 'Absents', description: 'Participants confirmés sans entrée enregistrée.' },
  ] },
  { title: 'Finances', reports: [
    { kind: 'payments_validated', label: 'Paiements validés', description: 'Encaissements validés et remboursements.', financial: true },
    { kind: 'payments_pending', label: 'Paiements en attente', description: 'Réservations en attente de règlement.', financial: true },
    { kind: 'financial', label: 'Rapport financier', description: 'Montants attendus, encaissés, par moyen de paiement.', financial: true },
  ] },
  { title: 'Synthèse', reports: [
    { kind: 'final_summary', label: 'Rapport final', description: 'Indicateurs clés de l’événement.' },
  ] },
];
const ALL = GROUPS.flatMap((g) => g.reports);
const PREVIEW_ROWS = 200;

export default function ReportsPage() {
  const { eventId, event, can } = useAdmin();
  const [params, setParams] = useSearchParams();
  const canFinancial = can('reports.financial');
  const kind = ALL.some((r) => r.kind === params.get('rapport') && (!r.financial || canFinancial)) ? params.get('rapport')! : 'participants_all';
  const def = ALL.find((r) => r.kind === kind)!;
  const report = useAsync(() => rpc<ReportResult>('admin_report', { p_event_id: eventId, p_kind: kind }), [eventId, kind]);
  const [showAll, setShowAll] = useState(false);

  const onExport = async (format: 'csv' | 'xlsx' | 'pdf') => {
    const r = report.data;
    if (!r) return;
    const name = `rapport-${r.kind.replace(/_/g, '-')}`;
    const stamp = `${event?.name ?? ''} — généré le ${new Date(r.generated_at).toLocaleString('fr-FR')} — ${r.rows.length} ligne(s)`;
    if (format === 'csv') exportCsv(name, r.columns, r.rows);
    else if (format === 'xlsx') await exportXlsx(name, r.title, r.columns, r.rows);
    else await exportPdf(name, r.title, stamp, r.columns, r.rows);
  };

  const rows = report.data ? (showAll ? report.data.rows : report.data.rows.slice(0, PREVIEW_ROWS)) : [];
  return (
    <div className="space-y-5">
      <PageHeader title="Rapports et exports" description="Rapports calculés en temps réel à partir des données de la billetterie. Les exports CSV sont protégés contre l’injection de formules." />
      <div className="grid gap-5 lg:grid-cols-[260px_1fr]">
        <nav aria-label="Rapports disponibles" className="space-y-4 rounded-2xl border border-line bg-white p-3 shadow-sm">
          {GROUPS.map((g) => (
            <div key={g.title}>
              <p className="px-2 pb-1 text-xs font-semibold tracking-wide text-muted uppercase">{g.title}</p>
              <ul className="space-y-0.5">
                {g.reports.map((r) => {
                  const locked = r.financial && !canFinancial;
                  return (
                    <li key={r.kind}>
                      <button type="button" disabled={locked} aria-current={r.kind === kind ? 'page' : undefined}
                        onClick={() => { setShowAll(false); setParams({ rapport: r.kind }); }}
                        title={locked ? 'Réservé aux profils autorisés à consulter les données financières' : undefined}
                        className={cn('flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm',
                          r.kind === kind ? 'bg-burgundy-50 font-semibold text-burgundy' : 'hover:bg-ivory', locked && 'cursor-not-allowed text-muted hover:bg-transparent')}>
                        {r.label}
                        {locked && <Lock className="size-3.5" aria-label="Accès restreint" />}
                      </button>
                    </li>
                  );
                })}
              </ul>
            </div>
          ))}
        </nav>

        <section className="min-w-0 space-y-4 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="report-title">
          <div className="flex flex-wrap items-start justify-between gap-3">
            <div>
              <h2 id="report-title" className="font-display text-xl font-semibold">{report.data?.title ?? def.label}</h2>
              <p className="text-sm text-muted">{def.description}</p>
              {report.data && <p className="mt-1 text-xs text-muted">{report.data.rows.length} ligne(s) · généré le {new Date(report.data.generated_at).toLocaleString('fr-FR')}</p>}
            </div>
            <ExportButtons onExport={onExport} disabled={!report.data || report.data.rows.length === 0} />
          </div>
          {report.error ? <LoadError error={report.error} onRetry={report.reload} /> : !report.data ? <Spinner /> : report.data.rows.length === 0 ? (
            <div className="flex flex-col items-center gap-2 py-12 text-center text-muted">
              <FileSpreadsheet className="size-8" aria-hidden />
              <p>Aucune donnée pour ce rapport pour le moment.</p>
            </div>
          ) : (
            <>
              <div className="overflow-x-auto rounded-xl border border-line">
                <table className="w-full text-sm">
                  <caption className="sr-only">{report.data.title}</caption>
                  <thead className="bg-ivory text-left text-xs tracking-wide text-muted uppercase">
                    <tr>{report.data.columns.map((c) => <th key={c.key} scope="col" className="px-3 py-2.5 font-semibold whitespace-nowrap">{c.label}</th>)}</tr>
                  </thead>
                  <tbody className="divide-y divide-line">
                    {rows.map((row, i) => (
                      <tr key={i} className="hover:bg-ivory/60">
                        {report.data!.columns.map((c, j) => (
                          <td key={c.key} className={cn('px-3 py-2 align-top whitespace-nowrap', j === 0 && 'font-medium', typeof row[c.key] === 'number' && 'text-right tabular-nums')}>
                            {row[c.key] ?? '—'}
                          </td>
                        ))}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              {report.data.rows.length > PREVIEW_ROWS && !showAll && (
                <Alert tone="info" action={<button type="button" className="font-semibold underline" onClick={() => setShowAll(true)}>Tout afficher</button>}>
                  Aperçu limité aux {PREVIEW_ROWS} premières lignes ; les exports contiennent les {report.data.rows.length} lignes.
                </Alert>
              )}
            </>
          )}
        </section>
      </div>
    </div>
  );
}
