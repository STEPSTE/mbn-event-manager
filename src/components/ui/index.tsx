// Composants d'interface du design system MBN (accessibles, mobile d'abord).
import {
  useEffect, useId, useRef, useState,
  type ButtonHTMLAttributes, type InputHTMLAttributes, type ReactNode, type SelectHTMLAttributes,
  type TextareaHTMLAttributes, type Ref,
} from 'react';
import { AlertTriangle, Check, CheckCircle2, Copy, Info, Loader2, X, XCircle } from 'lucide-react';
import { cn } from '@/lib/cn';

// ------------------------------------------------------------------ Bouton --
type Variant = 'primary' | 'secondary' | 'gold' | 'ghost' | 'danger' | 'success';
type Size = 'sm' | 'md' | 'lg';

const VARIANTS: Record<Variant, string> = {
  primary: 'bg-burgundy text-white hover:bg-burgundy-700 disabled:bg-burgundy/50',
  secondary: 'bg-white text-night border border-night/15 hover:bg-ivory hover:border-night/30 disabled:text-night/40',
  gold: 'bg-gold text-night hover:bg-gold-300 disabled:bg-gold/50',
  ghost: 'text-night hover:bg-night/5 disabled:text-night/40',
  danger: 'bg-red-700 text-white hover:bg-red-800 disabled:bg-red-700/50',
  success: 'bg-forest text-white hover:bg-forest/90 disabled:bg-forest/50',
};
const SIZES: Record<Size, string> = {
  sm: 'h-9 px-3 text-sm gap-1.5',
  md: 'h-11 px-4 text-[15px] gap-2',
  lg: 'h-13 px-6 text-base gap-2.5',
};

export interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: Variant;
  size?: Size;
  loading?: boolean;
  icon?: ReactNode;
  ref?: Ref<HTMLButtonElement>;
}

export function Button({ variant = 'primary', size = 'md', loading, icon, className, children, disabled, type = 'button', ...rest }: ButtonProps) {
  return (
    <button
      type={type}
      disabled={disabled || loading}
      aria-busy={loading || undefined}
      className={cn(
        'inline-flex shrink-0 cursor-pointer items-center justify-center rounded-lg font-semibold transition-colors disabled:cursor-not-allowed',
        VARIANTS[variant], SIZES[size], className,
      )}
      {...rest}
    >
      {loading ? <Loader2 className="size-4 animate-spin" aria-hidden /> : icon}
      {children}
    </button>
  );
}

// --------------------------------------------------------------- Champs ----
interface FieldProps {
  label: ReactNode;
  required?: boolean;
  hint?: ReactNode;
  error?: string;
  children: (ids: { id: string; describedBy?: string; invalid: boolean }) => ReactNode;
  className?: string;
}

export function Field({ label, required, hint, error, children, className }: FieldProps) {
  const id = useId();
  const hintId = hint ? `${id}-hint` : undefined;
  const errorId = error ? `${id}-error` : undefined;
  const describedBy = [hintId, errorId].filter(Boolean).join(' ') || undefined;
  return (
    <div className={cn('flex flex-col gap-1.5', className)}>
      <label htmlFor={id} className="text-sm font-medium text-night">
        {label}
        {required && <span className="ml-0.5 text-burgundy" aria-hidden> *</span>}
        {required && <span className="sr-only"> (obligatoire)</span>}
      </label>
      {children({ id, describedBy, invalid: Boolean(error) })}
      {hint && !error && <p id={hintId} className="text-xs text-muted">{hint}</p>}
      {error && (
        <p id={errorId} className="flex items-start gap-1 text-sm text-red-700" role="alert">
          <AlertTriangle className="mt-0.5 size-3.5 shrink-0" aria-hidden />
          {error}
        </p>
      )}
    </div>
  );
}

const control =
  'w-full rounded-lg border bg-white px-3 text-[15px] text-night placeholder:text-muted/70 transition-colors '
  + 'focus:border-burgundy focus:outline-none focus:ring-2 focus:ring-burgundy/25 disabled:bg-ivory disabled:text-muted';

export function Input({ className, invalid, ref, ...rest }: InputHTMLAttributes<HTMLInputElement> & { invalid?: boolean; ref?: Ref<HTMLInputElement> }) {
  return (
    <input
      ref={ref}
      aria-invalid={invalid || undefined}
      className={cn(control, 'h-11', invalid ? 'border-red-600' : 'border-night/20', className)}
      {...rest}
    />
  );
}

export function Textarea({ className, invalid, ref, ...rest }: TextareaHTMLAttributes<HTMLTextAreaElement> & { invalid?: boolean; ref?: Ref<HTMLTextAreaElement> }) {
  return (
    <textarea
      ref={ref}
      aria-invalid={invalid || undefined}
      className={cn(control, 'min-h-24 py-2.5', invalid ? 'border-red-600' : 'border-night/20', className)}
      {...rest}
    />
  );
}

export function Select({ className, invalid, children, ref, ...rest }: SelectHTMLAttributes<HTMLSelectElement> & { invalid?: boolean; ref?: Ref<HTMLSelectElement> }) {
  return (
    <select
      ref={ref}
      aria-invalid={invalid || undefined}
      className={cn(control, 'h-11 pr-8', invalid ? 'border-red-600' : 'border-night/20', className)}
      {...rest}
    >
      {children}
    </select>
  );
}

export function Checkbox({ label, className, ref, ...rest }: InputHTMLAttributes<HTMLInputElement> & { label: ReactNode; ref?: Ref<HTMLInputElement> }) {
  const id = useId();
  return (
    <div className={cn('flex items-start gap-3', className)}>
      <input
        ref={ref}
        id={id}
        type="checkbox"
        className="mt-0.5 size-5 shrink-0 cursor-pointer rounded border-night/30 accent-burgundy"
        {...rest}
      />
      <label htmlFor={id} className="cursor-pointer text-sm leading-relaxed text-night">{label}</label>
    </div>
  );
}

// ------------------------------------------------------------- Messages ----
type Tone = 'info' | 'success' | 'warning' | 'error';
const TONES: Record<Tone, { box: string; icon: ReactNode }> = {
  info: { box: 'border-sky-200 bg-sky-50 text-sky-950', icon: <Info className="size-5 text-sky-700" aria-hidden /> },
  success: { box: 'border-forest/25 bg-forest-50 text-forest', icon: <CheckCircle2 className="size-5 text-forest" aria-hidden /> },
  warning: { box: 'border-amber-300 bg-amber-50 text-amber-950', icon: <AlertTriangle className="size-5 text-amber-700" aria-hidden /> },
  error: { box: 'border-red-200 bg-red-50 text-red-900', icon: <XCircle className="size-5 text-red-700" aria-hidden /> },
};

export function Alert({ tone = 'info', title, children, className, action }: {
  tone?: Tone; title?: ReactNode; children?: ReactNode; className?: string; action?: ReactNode;
}) {
  return (
    <div
      role={tone === 'error' ? 'alert' : 'status'}
      className={cn('flex gap-3 rounded-xl border p-4 text-sm leading-relaxed', TONES[tone].box, className)}
    >
      <div className="shrink-0 pt-0.5">{TONES[tone].icon}</div>
      <div className="min-w-0 flex-1">
        {title && <p className="font-semibold">{title}</p>}
        {children && <div className={cn(title && 'mt-1')}>{children}</div>}
        {action && <div className="mt-3">{action}</div>}
      </div>
    </div>
  );
}

const BADGE_TONES = {
  neutral: 'bg-night/5 text-night-600 ring-night/10',
  info: 'bg-sky-50 text-sky-800 ring-sky-200',
  success: 'bg-forest-50 text-forest ring-forest/20',
  warning: 'bg-amber-50 text-amber-900 ring-amber-300',
  danger: 'bg-red-50 text-red-800 ring-red-200',
  gold: 'bg-gold/15 text-gold-dark ring-gold/40',
  burgundy: 'bg-burgundy-50 text-burgundy ring-burgundy/20',
} as const;
export type BadgeTone = keyof typeof BADGE_TONES;

export function Badge({ tone = 'neutral', children, className, icon }: { tone?: BadgeTone; children: ReactNode; className?: string; icon?: ReactNode }) {
  return (
    <span className={cn('inline-flex items-center gap-1 rounded-full px-2.5 py-0.5 text-xs font-semibold whitespace-nowrap ring-1 ring-inset', BADGE_TONES[tone], className)}>
      {icon}
      {children}
    </span>
  );
}

export function Spinner({ label = 'Chargement…', className }: { label?: string; className?: string }) {
  return (
    <div className={cn('flex items-center justify-center gap-3 py-10 text-muted', className)} role="status">
      <Loader2 className="size-5 animate-spin" aria-hidden />
      <span className="text-sm">{label}</span>
    </div>
  );
}

export function EmptyState({ icon, title, children, action }: { icon?: ReactNode; title: string; children?: ReactNode; action?: ReactNode }) {
  return (
    <div className="flex flex-col items-center px-6 py-12 text-center">
      {icon && <div className="mb-3 text-muted">{icon}</div>}
      <p className="font-semibold text-night">{title}</p>
      {children && <div className="mt-1 max-w-md text-sm text-muted">{children}</div>}
      {action && <div className="mt-4">{action}</div>}
    </div>
  );
}

// --------------------------------------------------------------- Copier ----
export function CopyButton({ value, label = 'Copier', className }: { value: string; label?: string; className?: string }) {
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    if (!copied) return;
    const t = setTimeout(() => setCopied(false), 2000);
    return () => clearTimeout(t);
  }, [copied]);
  return (
    <button
      type="button"
      onClick={async () => {
        try {
          await navigator.clipboard.writeText(value);
          setCopied(true);
        } catch {
          /* presse-papiers indisponible */
        }
      }}
      className={cn('inline-flex cursor-pointer items-center gap-1 rounded-md px-2 py-1 text-xs font-semibold text-burgundy hover:bg-burgundy-50', className)}
      aria-label={`${label} : ${value}`}
    >
      {copied ? <Check className="size-3.5" aria-hidden /> : <Copy className="size-3.5" aria-hidden />}
      <span aria-live="polite">{copied ? 'Copié' : label}</span>
    </button>
  );
}

// --------------------------------------------------------------- Dialog ----
export function Dialog({ open, onClose, title, children, footer, size = 'md', description }: {
  open: boolean; onClose: () => void; title: ReactNode; children: ReactNode; footer?: ReactNode;
  size?: 'sm' | 'md' | 'lg' | 'xl'; description?: ReactNode;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const titleId = useId();
  useEffect(() => {
    const d = ref.current;
    if (!d) return;
    if (open && !d.open) d.showModal();
    if (!open && d.open) d.close();
  }, [open]);
  const widths = { sm: 'max-w-md', md: 'max-w-lg', lg: 'max-w-2xl', xl: 'max-w-4xl' };
  return (
    <dialog
      ref={ref}
      aria-labelledby={titleId}
      onCancel={(e) => { e.preventDefault(); onClose(); }}
      onClick={(e) => { if (e.target === ref.current) onClose(); }}
      className={cn('on-light m-auto w-[calc(100%-2rem)] rounded-2xl bg-white p-0 text-night shadow-2xl backdrop:bg-night/60', widths[size])}
    >
      {open && (
        <div className="flex max-h-[85vh] flex-col">
          <div className="flex items-start justify-between gap-4 border-b border-line px-5 py-4">
            <div>
              <h2 id={titleId} className="font-display text-xl font-semibold">{title}</h2>
              {description && <p className="mt-1 text-sm text-muted">{description}</p>}
            </div>
            <button type="button" onClick={onClose} className="cursor-pointer rounded-md p-1 text-muted hover:bg-night/5" aria-label="Fermer">
              <X className="size-5" aria-hidden />
            </button>
          </div>
          <div className="overflow-y-auto px-5 py-4">{children}</div>
          {footer && <div className="flex flex-wrap justify-end gap-2 border-t border-line bg-ivory/60 px-5 py-3">{footer}</div>}
        </div>
      )}
    </dialog>
  );
}

// ------------------------------------------------------------ Divers -------
export function Card({ children, className, as: Tag = 'div' }: { children: ReactNode; className?: string; as?: 'div' | 'section' | 'article' }) {
  return <Tag className={cn('card', className)}>{children}</Tag>;
}

export function DefinitionList({ items, className }: { items: Array<[ReactNode, ReactNode]>; className?: string }) {
  return (
    <dl className={cn('grid grid-cols-1 gap-x-6 gap-y-3 sm:grid-cols-[minmax(0,180px)_1fr]', className)}>
      {items.map(([k, v], i) => (
        <div key={i} className="contents">
          <dt className="text-sm text-muted">{k}</dt>
          <dd className="text-sm font-medium text-night">{v}</dd>
        </div>
      ))}
    </dl>
  );
}
