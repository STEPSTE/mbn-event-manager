// Contrôle des entrées — conçu pour smartphone : scan caméra du QR code,
// saisie manuelle du code, recherche par nom / référence, grand écran de
// résultat (vert = valide, orange = déjà utilisé, rouge = refusé).
import { useCallback, useEffect, useRef, useState } from 'react';
import { AlertTriangle, Camera, CameraOff, CheckCircle2, Keyboard, MapPin, Search, Undo2, Volume2, VolumeX, XCircle } from 'lucide-react';
import { extractTicketToken } from '@shared/ticket-token';
import { Alert, Badge, Button, Field, Input, Select, Spinner } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { useAsync } from '@/lib/useAsync';
import { cn } from '@/lib/cn';
import { useAdmin } from '../AdminContext';
import { ConfirmDialog, LoadError, useDebounced } from '../components/common';
import { useLive } from '../lib/useLive';
import { useRooms } from '../lib/hooks';
import type { CheckinPerson, CheckinResult, CheckinSearchRow, CheckinStats } from '../lib/types';

const DEVICE_KEY = 'mbn-checkin-device';
const ROOM_KEY = 'mbn-checkin-room';
const time = (iso?: string | null) => (iso ? new Date(iso).toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' }) : '');

type Tab = 'scan' | 'search';

export default function CheckinPage() {
  const { eventId, can } = useAdmin();
  const toast = useToast();
  const rooms = useRooms(eventId);
  const [roomId, setRoomId] = useState(() => sessionStorage.getItem(ROOM_KEY) ?? '');
  const [device, setDevice] = useState(() => sessionStorage.getItem(DEVICE_KEY) ?? '');
  const [tab, setTab] = useState<Tab>('scan');
  const [result, setResult] = useState<CheckinResult | null>(null);
  const [busy, setBusy] = useState(false);
  const [sound, setSound] = useState(true);
  const [cancelId, setCancelId] = useState<string | null>(null);
  const stats = useAsync(() => rpc<CheckinStats>('checkin_stats', { p_event_id: eventId, p_room_id: roomId || null }), [eventId, roomId]);
  useLive(stats.reload, { eventId, tables: ['checkins'], intervalMs: 15_000 });

  useEffect(() => { sessionStorage.setItem(ROOM_KEY, roomId); }, [roomId]);
  useEffect(() => { sessionStorage.setItem(DEVICE_KEY, device); }, [device]);

  const feedback = useCallback((r: CheckinResult) => {
    const ok = r.result === 'valid';
    try { navigator.vibrate?.(ok ? 120 : [80, 60, 80, 60, 200]); } catch { /* non pris en charge */ }
    if (sound) beep(ok ? 'ok' : r.result === 'already_used' ? 'warn' : 'error');
  }, [sound]);

  const handle = useCallback(async (call: () => Promise<CheckinResult>) => {
    setBusy(true);
    try {
      const r = await call();
      setResult(r);
      feedback(r);
      void stats.reload();
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setBusy(false);
    }
  }, [feedback, stats, toast]);

  const scanToken = useCallback((raw: string) => handle(() => rpc<CheckinResult>('checkin_scan', {
    p_token: extractTicketToken(raw), p_device: device.trim() || null,
  })), [device, handle]);
  const manual = (participantId: string) => handle(() => rpc<CheckinResult>('checkin_manual', {
    p_participant_id: participantId, p_device: device.trim() || null,
  }));

  const s = stats.data;
  const pct = s && s.expected ? Math.round((s.present / s.expected) * 100) : 0;

  return (
    <div className="mx-auto max-w-5xl space-y-4">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <h1 className="font-display text-2xl font-semibold sm:text-3xl">Contrôle des entrées</h1>
          <p className="text-sm text-muted" aria-live="polite">
            {s ? <><strong className="text-night">{s.present}</strong> présent(s) sur {s.expected} attendu(s) · {pct} %</> : 'Chargement des compteurs…'}
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          <Select aria-label="Salle contrôlée" value={roomId} onChange={(e) => setRoomId(e.target.value)} className="h-10 w-auto">
            <option value="">Toutes les salles</option>
            {(rooms.data ?? []).filter((r) => r.is_active).map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
          </Select>
          <Button variant="secondary" size="sm" onClick={() => setSound((v) => !v)} aria-pressed={sound}
            icon={sound ? <Volume2 className="size-4" aria-hidden /> : <VolumeX className="size-4" aria-hidden />}>{sound ? 'Son activé' : 'Son coupé'}</Button>
        </div>
      </div>

      <div className="h-2 overflow-hidden rounded-full bg-[#E9E4DA]" role="progressbar" aria-label="Taux de présence" aria-valuenow={pct} aria-valuemin={0} aria-valuemax={100}>
        <div className="h-full rounded-full bg-forest transition-all" style={{ width: `${pct}%` }} />
      </div>

      <div className="grid gap-4 lg:grid-cols-[1fr_340px]">
        <div className="space-y-4">
          {result ? (
            <ResultScreen result={result} onNext={() => setResult(null)} canCancel={can('checkin.cancel')} onCancelCheckin={setCancelId} />
          ) : (
            <>
              <div className="grid grid-cols-2 gap-1 rounded-xl bg-night/5 p-1" role="tablist" aria-label="Mode de contrôle">
                {([['scan', 'Scanner', Camera], ['search', 'Rechercher', Search]] as const).map(([k, l, Icon]) => (
                  <button key={k} type="button" role="tab" aria-selected={tab === k} onClick={() => setTab(k)}
                    className={cn('flex h-11 items-center justify-center gap-2 rounded-lg text-sm font-semibold', tab === k ? 'bg-white text-night shadow-sm' : 'text-muted hover:text-night')}>
                    <Icon className="size-4" aria-hidden />{l}
                  </button>
                ))}
              </div>
              {tab === 'scan' ? <Scanner busy={busy} onToken={scanToken} /> : <ManualSearch eventId={eventId} roomId={roomId} busy={busy} onCheckin={manual} />}
            </>
          )}
        </div>

        <aside className="space-y-4">
          <section className="rounded-2xl border border-line bg-white p-4 shadow-sm" aria-labelledby="ci-rooms">
            <h2 id="ci-rooms" className="mb-3 font-semibold">Par salle</h2>
            {stats.error ? <LoadError error={stats.error} onRetry={stats.reload} /> : !s ? <Spinner /> : (
              <ul className="space-y-2.5">
                {s.by_room.map((r) => {
                  const p = r.expected ? Math.round((r.present / r.expected) * 100) : 0;
                  return (
                    <li key={r.room_id}>
                      <div className="flex justify-between text-sm"><span className="font-medium">{r.name}</span><span className="tabular-nums">{r.present} / {r.expected}</span></div>
                      <div className="mt-1 h-1.5 overflow-hidden rounded-full bg-[#E9E4DA]"><div className="h-full rounded-full bg-forest" style={{ width: `${p}%` }} /></div>
                    </li>
                  );
                })}
              </ul>
            )}
          </section>

          <section className="rounded-2xl border border-line bg-white p-4 shadow-sm" aria-labelledby="ci-recent">
            <h2 id="ci-recent" className="mb-3 font-semibold">Dernières entrées</h2>
            {!s ? <Spinner /> : s.recent.length === 0 ? <p className="text-sm text-muted">Aucune entrée enregistrée.</p> : (
              <ul className="max-h-96 divide-y divide-line overflow-y-auto">
                {s.recent.slice(0, 25).map((c) => (
                  <li key={c.id} className="flex items-center justify-between gap-2 py-2 text-sm">
                    <div className="min-w-0">
                      <p className={cn('truncate font-medium', c.status === 'cancelled' && 'text-muted line-through')}>{c.name}</p>
                      <p className="text-xs text-muted">{time(c.checked_in_at)} · {c.method === 'scan' ? 'scan' : 'manuel'}{c.room_code ? ` · ${c.room_code}` : ''}{c.agent ? ` · ${c.agent}` : ''}</p>
                    </div>
                    {c.status === 'cancelled' ? <Badge tone="neutral">Annulée</Badge>
                      : can('checkin.cancel') && <Button size="sm" variant="ghost" onClick={() => setCancelId(c.id)} aria-label={`Annuler l’entrée de ${c.name}`} icon={<Undo2 className="size-4" aria-hidden />} />}
                  </li>
                ))}
              </ul>
            )}
          </section>

          <Field label="Nom du poste (facultatif)" hint="Ex. : Entrée principale, téléphone 2. Enregistré avec chaque passage.">
            {({ id, describedBy }) => <Input id={id} aria-describedby={describedBy} value={device} maxLength={60} onChange={(e) => setDevice(e.target.value)} />}
          </Field>
        </aside>
      </div>

      <ConfirmDialog open={Boolean(cancelId)} onClose={() => setCancelId(null)} title="Annuler une entrée" tone="danger" confirmLabel="Annuler l’entrée"
        description="Le billet redeviendra valide pour un nouveau passage. L’opération est tracée dans le journal."
        reason={{ label: 'Motif', required: true, placeholder: 'Ex. : scan par erreur, mauvaise personne' }}
        onConfirm={async ({ reason }) => {
          await rpc('checkin_cancel', { p_checkin_id: cancelId, p_reason: reason });
          toast.success('Entrée annulée.');
          setCancelId(null);
          setResult(null);
          void stats.reload();
        }} />
    </div>
  );
}

// ---------------------------------------------------------------------------
// Résultat d'un contrôle

const RESULT_STYLE: Record<CheckinResult['result'], { bg: string; title: string; Icon: typeof CheckCircle2 }> = {
  valid: { bg: 'bg-[#164B3C]', title: 'Entrée validée', Icon: CheckCircle2 },
  already_used: { bg: 'bg-[#9A4A07]', title: 'Billet déjà utilisé', Icon: AlertTriangle },
  revoked: { bg: 'bg-[#9B1C1C]', title: 'Billet invalide', Icon: XCircle },
  cancelled: { bg: 'bg-[#9B1C1C]', title: 'Billet annulé', Icon: XCircle },
  not_confirmed: { bg: 'bg-[#9B1C1C]', title: 'Réservation non confirmée', Icon: XCircle },
  unknown: { bg: 'bg-[#9B1C1C]', title: 'Billet inconnu', Icon: XCircle },
};

function placeOf(p: CheckinPerson): string | null {
  if (!p.room_name) return null;
  const table = p.table_label ? (p.table_kind === 'row' ? `rangée ${p.table_label}` : p.table_kind === 'chair' ? `chaise ${p.table_label}` : `table ${p.table_label}`) : '';
  return [p.room_name, table, p.seat_number ? `place ${p.seat_number}` : ''].filter(Boolean).join(' · ');
}

function ResultScreen({ result, onNext, canCancel, onCancelCheckin }: {
  result: CheckinResult; onNext: () => void; canCancel: boolean; onCancelCheckin: (id: string) => void;
}) {
  const style = RESULT_STYLE[result.result] ?? RESULT_STYLE.unknown;
  const p = result.participant;
  const ref = useRef<HTMLButtonElement>(null);
  const sectionRef = useRef<HTMLElement>(null);
  useEffect(() => {
    sectionRef.current?.scrollIntoView({ block: 'start', behavior: 'smooth' });
    ref.current?.focus({ preventScroll: true });
  }, [result]);
  // Après une entrée valide, retour automatique au scanner pour fluidifier la file
  useEffect(() => {
    if (result.result !== 'valid') return;
    const t = setTimeout(onNext, 6000);
    return () => clearTimeout(t);
  }, [result, onNext]);
  const place = p ? placeOf(p) : null;
  return (
    <section ref={sectionRef} className={cn('scroll-mt-20 rounded-3xl p-6 text-white shadow-lg sm:p-8', style.bg)} role="alert" aria-live="assertive">
      <div className="flex items-center gap-3">
        <style.Icon className="size-12 shrink-0 sm:size-14" aria-hidden />
        <div>
          <p className="font-display text-3xl font-semibold leading-tight sm:text-4xl">{style.title}</p>
          {result.message && result.message.replace(/\.$/, '') !== style.title && <p className="mt-1 text-base text-white/90">{result.message}</p>}
        </div>
      </div>
      {p && (
        <div className="mt-6 space-y-3">
          <p className="text-2xl font-semibold sm:text-3xl">{p.first_name} {p.last_name}</p>
          <div className="flex flex-wrap gap-2 text-sm">
            <span className="rounded-full bg-white/15 px-3 py-1">{p.category_label}</span>
            {p.pass_name && <span className="rounded-full bg-white/15 px-3 py-1">{p.pass_name}</span>}
            <span className="rounded-full bg-white/15 px-3 py-1 font-mono">{result.ticket_reference ?? p.booking_reference}</span>
          </div>
          {place && (
            <p className="flex items-start gap-2 rounded-2xl bg-white/15 p-4 text-xl font-semibold sm:text-2xl">
              <MapPin className="mt-1 size-6 shrink-0" aria-hidden />{place}
            </p>
          )}
          {result.result === 'already_used' && result.first_checkin_at && (
            <p className="text-lg">Première entrée à <strong>{time(result.first_checkin_at)}</strong>{result.first_checkin_by ? ` (par ${result.first_checkin_by})` : ''}.</p>
          )}
        </div>
      )}
      <div className="mt-8 flex flex-wrap gap-3">
        <button ref={ref} type="button" onClick={onNext}
          className="h-14 flex-1 rounded-2xl bg-white px-6 text-lg font-semibold text-night hover:bg-ivory focus-visible:outline-3 focus-visible:outline-offset-2 focus-visible:outline-white">
          Contrôle suivant
        </button>
        {result.result === 'valid' && result.checkin_id && canCancel && (
          <button type="button" onClick={() => onCancelCheckin(result.checkin_id!)}
            className="h-14 rounded-2xl border-2 border-white/70 px-5 font-semibold hover:bg-white/10">Annuler l’entrée</button>
        )}
      </div>
      {result.result === 'valid' && <p className="mt-3 text-sm text-white/80">Retour automatique au scanner dans quelques secondes.</p>}
    </section>
  );
}

// ---------------------------------------------------------------------------
// Scanner caméra

interface Detector { detect: (source: CanvasImageSource) => Promise<Array<{ rawValue: string }>> }

function Scanner({ busy, onToken }: { busy: boolean; onToken: (raw: string) => void }) {
  const videoRef = useRef<HTMLVideoElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const streamRef = useRef<MediaStream | null>(null);
  const last = useRef<{ value: string; at: number }>({ value: '', at: 0 });
  const busyRef = useRef(busy);
  const onTokenRef = useRef(onToken);
  const [active, setActive] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [code, setCode] = useState('');
  useEffect(() => { busyRef.current = busy; }, [busy]);
  useEffect(() => { onTokenRef.current = onToken; }, [onToken]);

  const stop = useCallback(() => {
    streamRef.current?.getTracks().forEach((t) => t.stop());
    streamRef.current = null;
    setActive(false);
  }, []);

  const start = async () => {
    setError(null);
    if (!navigator.mediaDevices?.getUserMedia) {
      setError('La caméra n’est pas accessible sur cet appareil ou ce navigateur (une connexion HTTPS est requise). Utilisez la saisie du code ou la recherche.');
      return;
    }
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' } }, audio: false });
      streamRef.current = stream;
      setActive(true);
    } catch (e) {
      const name = (e as DOMException)?.name;
      setError(name === 'NotAllowedError'
        ? 'Accès à la caméra refusé. Autorisez la caméra dans les réglages du navigateur, ou utilisez la saisie du code.'
        : 'Impossible de démarrer la caméra. Utilisez la saisie du code ou la recherche.');
    }
  };

  useEffect(() => {
    if (!active) return;
    const video = videoRef.current!;
    video.srcObject = streamRef.current;
    void video.play().catch(() => undefined);
    let cancelled = false;
    let raf = 0;
    let detector: Detector | null = null;
    const BD = (window as unknown as { BarcodeDetector?: new (o: { formats: string[] }) => Detector }).BarcodeDetector;
    if (BD) {
      try { detector = new BD({ formats: ['qr_code'] }); } catch { detector = null; }
    }
    let jsqr: typeof import('jsqr').default | null = null;
    if (!detector) void import('jsqr').then((m) => { jsqr = m.default; });

    const tick = async () => {
      if (cancelled) return;
      if (!busyRef.current && video.readyState >= 2) {
        let value: string | null = null;
        try {
          if (detector) {
            const codes = await detector.detect(video);
            value = codes[0]?.rawValue ?? null;
          } else if (jsqr) {
            const canvas = canvasRef.current!;
            const w = Math.min(640, video.videoWidth);
            const h = Math.round((video.videoHeight / video.videoWidth) * w);
            canvas.width = w;
            canvas.height = h;
            const ctx = canvas.getContext('2d', { willReadFrequently: true })!;
            ctx.drawImage(video, 0, 0, w, h);
            value = jsqr(ctx.getImageData(0, 0, w, h).data, w, h, { inversionAttempts: 'dontInvert' })?.data ?? null;
          }
        } catch { value = null; }
        const now = Date.now();
        // Un même QR n'est pas renvoyé deux fois en 4 secondes (anti-rebond)
        if (value && (value !== last.current.value || now - last.current.at > 4000)) {
          last.current = { value, at: now };
          onTokenRef.current(value);
        }
      }
      raf = window.setTimeout(() => requestAnimationFrame(() => void tick()), 180);
    };
    void tick();
    return () => { cancelled = true; clearTimeout(raf); };
  }, [active]);

  useEffect(() => stop, [stop]);

  return (
    <div className="space-y-4">
      <div className="relative overflow-hidden rounded-3xl bg-night">
        <video ref={videoRef} className={cn('aspect-[4/3] w-full object-cover', !active && 'hidden')} muted playsInline aria-label="Aperçu de la caméra" />
        <canvas ref={canvasRef} className="hidden" />
        {active ? (
          <>
            <div className="pointer-events-none absolute inset-0 flex items-center justify-center" aria-hidden>
              <div className="size-56 rounded-3xl border-4 border-gold/90 shadow-[0_0_0_9999px_rgba(16,24,40,0.35)]" />
            </div>
            {busy && <div className="absolute inset-0 flex items-center justify-center bg-night/50"><Spinner label="Vérification…" className="text-white" /></div>}
            <div className="absolute inset-x-0 bottom-0 flex justify-center p-3">
              <Button variant="secondary" onClick={stop} icon={<CameraOff className="size-4" aria-hidden />}>Arrêter la caméra</Button>
            </div>
          </>
        ) : (
          <div className="flex aspect-[4/3] flex-col items-center justify-center gap-4 p-6 text-center text-white">
            <Camera className="size-12 text-gold" aria-hidden />
            <p className="max-w-xs text-sm text-white/80">Présentez le QR code du billet (papier ou écran) face à la caméra.</p>
            <Button size="lg" onClick={start} icon={<Camera className="size-5" aria-hidden />}>Démarrer la caméra</Button>
          </div>
        )}
      </div>
      {error && <Alert tone="warning">{error}</Alert>}
      <form className="flex gap-2" onSubmit={(e) => { e.preventDefault(); if (code.trim()) { onToken(code.trim()); setCode(''); } }}>
        <label htmlFor="ci-code" className="sr-only">Code du billet</label>
        <div className="relative flex-1">
          <Keyboard className="pointer-events-none absolute top-1/2 left-3 size-4 -translate-y-1/2 text-muted" aria-hidden />
          <Input id="ci-code" value={code} onChange={(e) => setCode(e.target.value)} placeholder="Coller ou saisir le code du QR / le lien du billet"
            className="h-12 pl-9" autoComplete="off" autoCapitalize="off" spellCheck={false} />
        </div>
        <Button type="submit" size="lg" loading={busy} disabled={!code.trim()}>Vérifier</Button>
      </form>
    </div>
  );
}

// ---------------------------------------------------------------------------
// Recherche manuelle (billet oublié, QR illisible)

function ManualSearch({ eventId, roomId, busy, onCheckin }: { eventId: string; roomId: string; busy: boolean; onCheckin: (participantId: string) => void }) {
  const [q, setQ] = useState('');
  const dq = useDebounced(q.trim(), 300);
  const res = useAsync(() => (dq.length >= 2 ? rpc<CheckinSearchRow[]>('checkin_search', { p_event_id: eventId, p_query: dq, p_room_id: roomId || null }) : Promise.resolve([])), [eventId, dq, roomId]);
  const inputRef = useRef<HTMLInputElement>(null);
  useEffect(() => { inputRef.current?.focus(); }, []);
  return (
    <div className="space-y-3">
      <div className="relative">
        <Search className="pointer-events-none absolute top-1/2 left-3 size-5 -translate-y-1/2 text-muted" aria-hidden />
        <label htmlFor="ci-search" className="sr-only">Nom, référence de réservation ou de billet</label>
        <Input id="ci-search" ref={inputRef} value={q} onChange={(e) => setQ(e.target.value)} className="h-14 pl-11 text-lg"
          placeholder="Nom, prénom ou référence" autoComplete="off" type="search" />
      </div>
      {res.error ? <LoadError error={res.error} onRetry={res.reload} /> : null}
      {dq.length < 2 ? <p className="text-sm text-muted">Saisissez au moins 2 caractères.</p>
        : res.loading && !res.data ? <Spinner />
        : (res.data ?? []).length === 0 ? <p className="text-sm text-muted">Aucun participant trouvé.</p> : (
          <ul className="space-y-2" aria-live="polite">
            {res.data!.map((r) => {
              const place = placeOf(r);
              const ok = r.booking_status === 'confirmed' && r.ticket_status === 'active';
              return (
                <li key={r.participant_id} className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-line bg-white p-4 shadow-sm">
                  <div className="min-w-0">
                    <p className="text-lg font-semibold">{r.first_name} {r.last_name}</p>
                    <p className="text-sm text-muted"><span className="font-mono">{r.booking_reference}</span> · {r.category_label}{place ? ` · ${place}` : ''}</p>
                    {r.checkin && <Badge tone="warning" className="mt-1">Entré(e) à {time(r.checkin.checked_in_at)}</Badge>}
                    {!ok && !r.checkin && <Badge tone="danger" className="mt-1">{r.booking_status !== 'confirmed' ? 'Réservation non confirmée' : 'Aucun billet actif'}</Badge>}
                  </div>
                  <Button onClick={() => onCheckin(r.participant_id)} loading={busy} disabled={Boolean(r.checkin)} variant={ok ? 'primary' : 'secondary'}>
                    {r.checkin ? 'Déjà entré(e)' : 'Valider l’entrée'}
                  </Button>
                </li>
              );
            })}
          </ul>
        )}
    </div>
  );
}

// ---------------------------------------------------------------------------
// Signal sonore (Web Audio, aucun fichier externe)

let audioCtx: AudioContext | null = null;
function beep(kind: 'ok' | 'warn' | 'error') {
  try {
    audioCtx ??= new AudioContext();
    const ctx = audioCtx;
    const tones = kind === 'ok' ? [[880, 0, 0.12]] : kind === 'warn' ? [[520, 0, 0.15], [520, 0.22, 0.15]] : [[220, 0, 0.35]];
    for (const [freq, at, dur] of tones) {
      const o = ctx.createOscillator();
      const g = ctx.createGain();
      o.frequency.value = freq;
      o.type = kind === 'error' ? 'square' : 'sine';
      g.gain.setValueAtTime(0.0001, ctx.currentTime + at);
      g.gain.exponentialRampToValueAtTime(0.25, ctx.currentTime + at + 0.01);
      g.gain.exponentialRampToValueAtTime(0.0001, ctx.currentTime + at + dur);
      o.connect(g).connect(ctx.destination);
      o.start(ctx.currentTime + at);
      o.stop(ctx.currentTime + at + dur + 0.05);
    }
  } catch { /* audio indisponible */ }
}
