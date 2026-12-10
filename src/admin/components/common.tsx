// Composants partagés du back-office : en-têtes, tableaux, filtres, dialogues.
import { useEffect, useId, useState, type ReactNode } from 'react';
import { ChevronDown, ChevronLeft, ChevronRight, ChevronUp, RefreshCw, Search } from 'lucide-react';
import { Alert, Badge, Button, Checkbox, Dialog, Field, Input, Spinner, Textarea, type BadgeTone } from '@/components/ui';
import { cn } from '@/lib/cn';
import { errorMessage } from '@/lib/errors';
import { labelOf } from '../lib/labels';

// ---------------------------------------------------------------- En-tête --
export function PageHeader({ title, description, actions, eyebrow }: {
  title: string; description?: ReactNode; actions?: ReactNode; eyebrow?: string;
}) {
  return (
    <div className="mb-6 flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between">
      <div className="min-w-0">
        {eyebrow && <p className="text-xs font-semibold tracking-wider text-burgundy uppercase">{eyebrow}</p>}
        <h1 className="font-display text-2xl font-semibold text-night sm:text-3xl">{title}</h1>
        {description && <div className="mt-1 max-w-3xl text-sm text-muted">{description}</div>}
      </div>
      {actions && <div className="flex flex-wrap items-center gap-2">{actions}</div>}
    </div>
  );
}

export function Section({ title, actions, children, className, description }: {
  title: ReactNode; actions?: ReactNode; children: ReactNode; className?: string; description?: ReactNode;
}) {
  return (
    <section className={cn('rounded-2xl border border-line bg-white shadow-sm', className)}>
      <div className="flex flex-wrap items-center justify-between gap-3 border-b border-line px-4 py-3 sm:px-5">
        <div>
          <h2 className="text-base font-semibold text-night">{title}</h2>
          {description && <p className="text-xs text-muted">{description}</p>}
        </div>
        {actions && <div className="flex flex-wrap gap-2">{actions}</div>}
      </div>
      <div className="p-4 sm:p-5">{children}</div>
    </section>
  );
}

export function StatusBadge({ map, value, className }: { map: Record<string, { label: string; tone: BadgeTone }>; value: string | null | undefined; className?: string }) {
  const { label, tone } = labelOf(map, value);
  return <Badge tone={tone} className={className}>{label}</Badge>;
}

export function StatCard({ label, value, hint, tone = 'neutral', icon }: {
  label: string; value: ReactNode; hint?: ReactNode; tone?: 'neutral' | 'success' | 'warning' | 'danger' | 'gold'; icon?: ReactNode;
}) {
  const tones = {
    neutral: 'border-line',
    success: 'border-forest/30',
    warning: 'border-amber-300',
    danger: 'border-red-300',
    gold: 'border-gold/60',
  };
  return (
    <div className={cn('rounded-2xl border bg-white p-4 shadow-sm', tones[tone])}>
      <div className="flex items-center justify-between gap-2">
        <p className="text-xs font-semibold tracking-wide text-muted uppercase">{label}</p>
        {icon && <span className="text-muted">{icon}</span>}
      </div>
      <p className="mt-2 font-display text-3xl font-semibold text-night">{value}</p>
      {hint && <p className="mt-1 text-xs text-muted">{hint}</p>}
    </div>
  );
}

export function LoadError({ error, onRetry }: { error: unknown; onRetry?: () => void }) {
  return (
    <Alert tone="error" title="Chargement impossible" action={onRetry && (
      <Button size="sm" variant="secondary" icon={<RefreshCw className="size-4" aria-hidden />} onClick={onRetry}>Réessayer</Button>
    )}>
      {errorMessage(error)}
    </Alert>
  );
}

// ----------------------------------------------------------------- Filtres --
export function useDebounced<T>(value: T, delay = 300): T {
  const [v, setV] = useState(value);
  useEffect(() => {
    const t = setTimeout(() => setV(value), delay);
    return () => clearTimeout(t);
  }, [value, delay]);
  return v;
}

export function SearchInput({ value, onChange, label = 'Rechercher', placeholder, className }: {
  value: string; onChange: (v: string) => void; label?: string; placeholder?: string; className?: string;
}) {
  const id = useId();
  return (
    <div className={cn('relative min-w-[200px] flex-1', className)}>
      <label htmlFor={id} className="sr-only">{label}</label>
      <Search className="pointer-events-none absolute top-1/2 left-3 size-4 -translate-y-1/2 text-muted" aria-hidden />
      <input
        id={id}
        type="search"
        value={value}
        onChange={(e) => onChange(e.target.value)}
        placeholder={placeholder ?? label}
        className="h-10 w-full rounded-lg border border-night/15 bg-white pr-3 pl-9 text-sm text-night placeholder:text-night/40 focus:border-burgundy"
      />
    </div>
  );
}

export function FilterSelect({ label, value, onChange, options, allLabel = 'Tous' }: {
  label: string; value: string; onChange: (v: string) => void;
  options: Array<{ value: string; label: string }>; allLabel?: string;
}) {
  const id = useId();
  return (
    <div className="flex flex-col">
      <label htmlFor={id} className="mb-0.5 text-[11px] font-semibold tracking-wide text-muted uppercase">{label}</label>
      <select
        id={id}
        value={value}
        onChange={(e) => onChange(e.target.value)}
        className="h-10 rounded-lg border border-night/15 bg-white px-2.5 text-sm text-night focus:border-burgundy"
      >
        <option value="">{allLabel}</option>
        {options.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
      </select>
    </div>
  );
}

export function optionsFrom(map: Record<string, { label: string } | string>): Array<{ value: string; label: string }> {
  return Object.entries(map).map(([value, v]) => ({ value, label: typeof v === 'string' ? v : v.label }));
}

// ----------------------------------------------------------------- Tableau --
export interface Column<T> {
  key: string;
  header: ReactNode;
  cell: (row: T) => ReactNode;
  sortable?: boolean;
  className?: string;
  /** Masquée sur petits écrans */
  hideOnMobile?: boolean;
}

export function DataTable<T extends { id: string | number }>({
  columns, rows, loading, empty = 'Aucun résultat.', caption, onRowClick, selected, onSelectedChange,
  sort, onSortChange, rowClassName, dense,
}: {
  columns: Column<T>[];
  rows: T[] | undefined;
  loading?: boolean;
  empty?: ReactNode;
  caption: string;
  onRowClick?: (row: T) => void;
  selected?: Set<string>;
  onSelectedChange?: (s: Set<string>) => void;
  sort?: { key: string; dir: 'asc' | 'desc' };
  onSortChange?: (s: { key: string; dir: 'asc' | 'desc' }) => void;
  rowClassName?: (row: T) => string | undefined;
  dense?: boolean;
}) {
  const list = rows ?? [];
  const selectable = Boolean(selected && onSelectedChange);
  const allSelected = selectable && list.length > 0 && list.every((r) => selected!.has(String(r.id)));
  const toggleAll = () => {
    const next = new Set(selected);
    if (allSelected) list.forEach((r) => next.delete(String(r.id)));
    else list.forEach((r) => next.add(String(r.id)));
    onSelectedChange!(next);
  };
  const toggle = (id: string) => {
    const next = new Set(selected);
    if (next.has(id)) next.delete(id); else next.add(id);
    onSelectedChange!(next);
  };
  return (
    <div className="relative overflow-x-auto rounded-2xl border border-line bg-white shadow-sm">
      <table className="w-full min-w-[640px] border-collapse text-left text-sm">
        <caption className="sr-only">{caption}</caption>
        <thead className="bg-ivory/70 text-xs tracking-wide text-muted uppercase">
          <tr>
            {selectable && (
              <th scope="col" className="w-10 px-3 py-3">
                <input type="checkbox" className="size-4 accent-burgundy" checked={allSelected} onChange={toggleAll}
                  aria-label="Tout sélectionner sur cette page" />
              </th>
            )}
            {columns.map((c) => {
              const active = sort?.key === c.key;
              return (
                <th key={c.key} scope="col"
                  aria-sort={active ? (sort!.dir === 'asc' ? 'ascending' : 'descending') : undefined}
                  className={cn('px-3 py-3 font-semibold whitespace-nowrap', c.hideOnMobile && 'hidden md:table-cell', c.className)}>
                  {c.sortable && onSortChange ? (
                    <button type="button" className="inline-flex cursor-pointer items-center gap-1 uppercase hover:text-night"
                      onClick={() => onSortChange({ key: c.key, dir: active && sort!.dir === 'desc' ? 'asc' : 'desc' })}>
                      {c.header}
                      {active ? (sort!.dir === 'asc' ? <ChevronUp className="size-3.5" aria-hidden /> : <ChevronDown className="size-3.5" aria-hidden />) : null}
                    </button>
                  ) : c.header}
                </th>
              );
            })}
          </tr>
        </thead>
        <tbody>
          {list.map((row) => {
            const id = String(row.id);
            return (
              <tr key={id}
                className={cn('border-t border-line/70 align-top transition-colors', onRowClick && 'cursor-pointer hover:bg-ivory/60',
                  selected?.has(id) && 'bg-gold/10', rowClassName?.(row))}
                onClick={onRowClick ? (e) => {
                  const target = e.target as HTMLElement;
                  if (target.closest('button, a, input, select, label')) return;
                  onRowClick(row);
                } : undefined}
              >
                {selectable && (
                  <td className="px-3 py-3">
                    <input type="checkbox" className="size-4 accent-burgundy" checked={selected!.has(id)} onChange={() => toggle(id)}
                      aria-label="Sélectionner la ligne" />
                  </td>
                )}
                {columns.map((c) => (
                  <td key={c.key} className={cn('px-3', dense ? 'py-2' : 'py-3', c.hideOnMobile && 'hidden md:table-cell', c.className)}>{c.cell(row)}</td>
                ))}
              </tr>
            );
          })}
        </tbody>
      </table>
      {loading && list.length === 0 && <Spinner />}
      {loading && list.length > 0 && (
        <div className="absolute inset-0 flex items-start justify-center bg-white/50 pt-16" aria-hidden>
          <span className="rounded-full bg-white px-3 py-1 text-xs text-muted shadow">Mise à jour…</span>
        </div>
      )}
      {!loading && list.length === 0 && <p className="px-4 py-10 text-center text-sm text-muted">{empty}</p>}
    </div>
  );
}

export function Pagination({ total, limit, offset, onChange }: { total: number; limit: number; offset: number; onChange: (offset: number) => void }) {
  if (total <= limit) return total > 0 ? <p className="mt-3 text-xs text-muted">{total} résultat{total > 1 ? 's' : ''}</p> : null;
  const page = Math.floor(offset / limit) + 1;
  const pages = Math.ceil(total / limit);
  return (
    <nav className="mt-3 flex items-center justify-between gap-3 text-sm" aria-label="Pagination">
      <p className="text-xs text-muted">{offset + 1}–{Math.min(offset + limit, total)} sur {total}</p>
      <div className="flex items-center gap-1">
        <Button size="sm" variant="secondary" disabled={page <= 1} onClick={() => onChange(Math.max(0, offset - limit))}
          icon={<ChevronLeft className="size-4" aria-hidden />} aria-label="Page précédente" />
        <span className="px-2 text-xs text-muted">Page {page} / {pages}</span>
        <Button size="sm" variant="secondary" disabled={page >= pages} onClick={() => onChange(offset + limit)}
          icon={<ChevronRight className="size-4" aria-hidden />} aria-label="Page suivante" />
      </div>
    </nav>
  );
}

// --------------------------------------------------------------- Dialogues --
/**
 * Dialogue de confirmation, avec motif facultatif ou obligatoire et cases
 * d'option. Les erreurs serveur sont affichées dans le dialogue.
 */
export function ConfirmDialog({
  open, onClose, title, description, confirmLabel = 'Confirmer', tone = 'primary', reason, options, onConfirm, children,
}: {
  open: boolean;
  onClose: () => void;
  title: string;
  description?: ReactNode;
  confirmLabel?: string;
  tone?: 'primary' | 'danger' | 'success';
  reason?: { label: string; required?: boolean; placeholder?: string; initial?: string };
  options?: Array<{ key: string; label: ReactNode; initial: boolean }>;
  onConfirm: (values: { reason: string; options: Record<string, boolean> }) => Promise<void>;
  children?: ReactNode;
}) {
  const [text, setText] = useState(reason?.initial ?? '');
  const [opts, setOpts] = useState<Record<string, boolean>>({});
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => {
    if (open) {
      setText(reason?.initial ?? '');
      setOpts(Object.fromEntries((options ?? []).map((o) => [o.key, o.initial])));
      setError(null);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);
  const missing = Boolean(reason?.required && text.trim().length < 3);
  const submit = async () => {
    if (missing) {
      setError('Merci de préciser le motif (3 caractères minimum).');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      await onConfirm({ reason: text.trim(), options: opts });
      onClose();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <Dialog open={open} onClose={busy ? () => undefined : onClose} title={title} description={description}
      footer={<>
        <Button variant="secondary" onClick={onClose} disabled={busy}>Annuler</Button>
        <Button variant={tone} onClick={submit} loading={busy}>{confirmLabel}</Button>
      </>}>
      <div className="space-y-4">
        {children}
        {reason && (
          <Field label={reason.label} required={reason.required}>
            {({ id, describedBy }) => (
              <Textarea id={id} aria-describedby={describedBy} rows={3} value={text} placeholder={reason.placeholder}
                onChange={(e) => setText(e.target.value)} maxLength={500} />
            )}
          </Field>
        )}
        {options?.map((o) => (
          <Checkbox key={o.key} label={o.label} checked={Boolean(opts[o.key])}
            onChange={(e) => setOpts((s) => ({ ...s, [o.key]: e.target.checked }))} />
        ))}
        {error && <Alert tone="error">{error}</Alert>}
      </div>
    </Dialog>
  );
}

/** Petit formulaire de montant (euros → centimes). */
export function parseEuros(value: string): number | null {
  const v = value.replace(/[\s€]/g, '').replace(',', '.');
  if (!/^\d+(\.\d{1,2})?$/.test(v)) return null;
  return Math.round(Number(v) * 100);
}

export function centsToInput(cents: number): string {
  return (cents / 100).toFixed(2).replace('.', ',');
}

export function AmountInput({ id, value, onChange, describedBy, invalid }: {
  id: string; value: string; onChange: (v: string) => void; describedBy?: string; invalid?: boolean;
}) {
  return (
    <div className="relative">
      <Input id={id} inputMode="decimal" value={value} onChange={(e) => onChange(e.target.value)}
        aria-describedby={describedBy} invalid={invalid} className="pr-8" />
      <span className="pointer-events-none absolute top-1/2 right-3 -translate-y-1/2 text-sm text-muted" aria-hidden>€</span>
    </div>
  );
}

// ------------------------------------------------------------------ Export --
export type ExportFormat = 'csv' | 'xlsx' | 'pdf';

/** Boutons d'export CSV / Excel / PDF (un seul export à la fois). */
export function ExportButtons({ onExport, formats = ['csv', 'xlsx', 'pdf'], disabled }: {
  onExport: (format: ExportFormat) => Promise<void>; formats?: ExportFormat[]; disabled?: boolean;
}) {
  const [busy, setBusy] = useState<ExportFormat | null>(null);
  const [error, setError] = useState<string | null>(null);
  const labels: Record<ExportFormat, string> = { csv: 'CSV', xlsx: 'Excel', pdf: 'PDF' };
  return (
    <div className="flex flex-wrap items-center gap-1.5" role="group" aria-label="Exporter">
      <span className="text-xs font-semibold text-muted">Exporter :</span>
      {formats.map((f) => (
        <Button key={f} size="sm" variant="secondary" loading={busy === f} disabled={disabled || (busy !== null && busy !== f)}
          onClick={async () => {
            setBusy(f);
            setError(null);
            try {
              await onExport(f);
            } catch (e) {
              setError(errorMessage(e));
            } finally {
              setBusy(null);
            }
          }}>
          {labels[f]}
        </Button>
      ))}
      {error && <span role="alert" className="text-xs text-red-700">{error}</span>}
    </div>
  );
}
