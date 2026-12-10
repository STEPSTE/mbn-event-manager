// Salles : capacité, ordre de remplissage, places prioritaires Administration,
// plan type, accès à l'éditeur. La capacité n'est jamais dépassable (contrôle en base).
import { useState } from 'react';
import { Link } from 'react-router-dom';
import { CheckCircle2, LayoutTemplate, PenSquare, Plus, Shield } from 'lucide-react';
import { Alert, Badge, Button, Checkbox, Dialog, Field, Input, Select, Spinner, Textarea } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { useAdmin } from '../AdminContext';
import { ConfirmDialog, LoadError, PageHeader } from '../components/common';
import { useRooms } from '../lib/hooks';
import type { RoomSummary } from '../lib/types';

export default function RoomsPage() {
  const { eventId } = useAdmin();
  const toast = useToast();
  const rooms = useRooms(eventId);
  const [editing, setEditing] = useState<RoomSummary | 'new' | null>(null);
  const [template, setTemplate] = useState<RoomSummary | null>(null);
  const [quota, setQuota] = useState<RoomSummary | null>(null);

  if (rooms.error) return <LoadError error={rooms.error} onRetry={rooms.reload} />;
  if (!rooms.data) return <Spinner />;
  const total = rooms.data.filter((r) => r.is_active).reduce((s, r) => s + r.capacity, 0);

  return (
    <div className="space-y-6">
      <PageHeader title="Salles et plans"
        description={<>Capacité totale active : <strong>{total} places</strong>. Les plans livrés sont des modèles provisoires : adaptez-les à la disposition réelle puis validez-les.</>}
        actions={<Button size="sm" icon={<Plus className="size-4" aria-hidden />} onClick={() => setEditing('new')}>Nouvelle salle</Button>} />

      <div className="grid gap-4 lg:grid-cols-3">
        {rooms.data.map((r) => {
          const occupied = r.stats.confirmed + r.stats.temporary;
          return (
            <article key={r.id} className="flex flex-col rounded-2xl border border-line bg-white p-5 shadow-sm">
              <div className="flex items-start justify-between gap-2">
                <div>
                  <p className="font-mono text-xs text-muted">{r.code} · ordre {r.fill_order}</p>
                  <h2 className="font-display text-xl font-semibold">{r.name}</h2>
                </div>
                <div className="flex flex-col items-end gap-1">
                  {!r.is_active && <Badge>Inactive</Badge>}
                  {r.layout_validated ? <Badge tone="success" icon={<CheckCircle2 className="size-3" aria-hidden />}>Plan validé</Badge> : <Badge tone="warning">Plan provisoire</Badge>}
                </div>
              </div>
              <dl className="mt-4 grid grid-cols-2 gap-3 text-sm">
                <div><dt className="text-xs text-muted">Capacité</dt><dd className="text-lg font-semibold">{r.capacity}</dd></div>
                <div><dt className="text-xs text-muted">Sièges utilisables</dt><dd className="text-lg font-semibold">{r.stats.usable}</dd></div>
                <div><dt className="text-xs text-muted">Occupés</dt><dd>{occupied} ({r.stats.confirmed} confirmés)</dd></div>
                <div><dt className="text-xs text-muted">Libres</dt><dd>{r.stats.free}</dd></div>
                <div><dt className="text-xs text-muted">Prioritaires Administration</dt><dd>{r.stats.admin_zone}</dd></div>
                <div><dt className="text-xs text-muted">Bloqués / désactivés</dt><dd>{r.stats.blocked} / {r.stats.disabled}</dd></div>
              </dl>
              <div className="mt-3 h-2 overflow-hidden rounded-full bg-ivory-200" role="img" aria-label={`${occupied} places occupées sur ${r.capacity}`}>
                <div className="h-full bg-burgundy" style={{ width: `${Math.min(100, (occupied / Math.max(r.capacity, 1)) * 100)}%` }} />
              </div>
              {r.notes && <p className="mt-3 text-xs text-muted">{r.notes}</p>}
              <div className="mt-auto flex flex-wrap gap-2 pt-4">
                <Link to={`/admin/salles/${r.id}/editeur`} className="inline-flex h-9 items-center gap-1.5 rounded-lg bg-burgundy px-3 text-sm font-semibold text-white hover:bg-burgundy-700">
                  <PenSquare className="size-4" aria-hidden /> Éditeur de plan
                </Link>
                <Button size="sm" variant="secondary" onClick={() => setEditing(r)}>Propriétés</Button>
                <Button size="sm" variant="secondary" icon={<Shield className="size-4" aria-hidden />} onClick={() => setQuota(r)}>Quota Administration</Button>
                <Button size="sm" variant="ghost" icon={<LayoutTemplate className="size-4" aria-hidden />} onClick={() => setTemplate(r)} disabled={occupied > 0}
                  title={occupied > 0 ? 'Impossible : des participants sont placés dans cette salle' : undefined}>Plan type</Button>
              </div>
            </article>
          );
        })}
      </div>

      {editing && <RoomDialog room={editing === 'new' ? null : editing} eventId={eventId} onClose={() => setEditing(null)} onDone={rooms.reload} />}
      {template && <TemplateDialog room={template} onClose={() => setTemplate(null)} onDone={rooms.reload} />}
      {quota && <QuotaDialog room={quota} onClose={() => setQuota(null)} onDone={async () => { toast.success('Places prioritaires mises à jour.'); await rooms.reload(); }} />}
    </div>
  );
}

function RoomDialog({ room, eventId, onClose, onDone }: { room: RoomSummary | null; eventId: string; onClose: () => void; onDone: () => Promise<void> }) {
  const toast = useToast();
  const [v, setV] = useState({
    code: room?.code ?? '', name: room?.name ?? '', capacity: String(room?.capacity ?? 30), fill_order: String(room?.fill_order ?? 1),
    adjacency_distance: String(room?.adjacency_distance ?? 70), plan_width: String(room?.plan_width ?? 1200), plan_height: String(room?.plan_height ?? 800),
    notes: room?.notes ?? '', is_active: room?.is_active ?? true, layout_validated: room?.layout_validated ?? false,
  });
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const set = (k: keyof typeof v) => (e: { target: { value: string } }) => setV((s) => ({ ...s, [k]: e.target.value }));
  const save = async () => {
    setSaving(true);
    setError(null);
    try {
      const n = (x: string) => Number(x.replace(',', '.'));
      await rpc('admin_upsert_room', {
        p_event_id: eventId,
        p_data: {
          ...(room ? { id: room.id } : {}), code: v.code.trim(), name: v.name.trim(), capacity: n(v.capacity), fill_order: n(v.fill_order),
          adjacency_distance: n(v.adjacency_distance), plan_width: n(v.plan_width), plan_height: n(v.plan_height), notes: v.notes,
          is_active: v.is_active, ...(room ? { layout_validated: v.layout_validated } : {}),
        },
      });
      toast.success(room ? 'Salle mise à jour.' : 'Salle créée. Générez un plan type ou dessinez le plan.');
      await onDone();
      onClose();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setSaving(false);
    }
  };
  return (
    <Dialog open onClose={onClose} size="lg" title={room ? `Propriétés — ${room.name}` : 'Nouvelle salle'}
      footer={<><Button variant="secondary" onClick={onClose}>Annuler</Button><Button onClick={save} loading={saving}>Enregistrer</Button></>}>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Code (ex. S204)" required hint={room ? 'Non modifiable lorsque la salle a des sièges.' : undefined}>{({ id }) => <Input id={id} value={v.code} onChange={set('code')} maxLength={10} />}</Field>
        <Field label="Nom" required>{({ id }) => <Input id={id} value={v.name} onChange={set('name')} />}</Field>
        <Field label="Capacité maximale" required hint="Aucune attribution ne peut dépasser ce nombre.">{({ id }) => <Input id={id} inputMode="numeric" value={v.capacity} onChange={set('capacity')} />}</Field>
        <Field label="Ordre de remplissage" hint="1 = salle remplie en premier.">{({ id }) => <Input id={id} inputMode="numeric" value={v.fill_order} onChange={set('fill_order')} />}</Field>
        <Field label="Distance d’adjacence (unités du plan)" hint="Deux sièges plus proches que cette distance sont considérés côte à côte.">{({ id }) => <Input id={id} inputMode="numeric" value={v.adjacency_distance} onChange={set('adjacency_distance')} />}</Field>
        <div className="grid grid-cols-2 gap-3">
          <Field label="Largeur du plan">{({ id }) => <Input id={id} inputMode="numeric" value={v.plan_width} onChange={set('plan_width')} />}</Field>
          <Field label="Hauteur du plan">{({ id }) => <Input id={id} inputMode="numeric" value={v.plan_height} onChange={set('plan_height')} />}</Field>
        </div>
        <Field label="Notes" className="sm:col-span-2">{({ id }) => <Textarea id={id} rows={2} value={v.notes} onChange={set('notes')} />}</Field>
        <Checkbox label="Salle active (utilisée pour l’attribution)" checked={v.is_active} onChange={(e) => setV((s) => ({ ...s, is_active: e.target.checked }))} />
        {room && <Checkbox label="Plan validé (conforme à la salle réelle)" checked={v.layout_validated} onChange={(e) => setV((s) => ({ ...s, layout_validated: e.target.checked }))} />}
      </div>
      {error && <Alert tone="error" className="mt-4">{error}</Alert>}
    </Dialog>
  );
}

function TemplateDialog({ room, onClose, onDone }: { room: RoomSummary; onClose: () => void; onDone: () => Promise<void> }) {
  const toast = useToast();
  const [kind, setKind] = useState<'round' | 'row'>('round');
  const [units, setUnits] = useState(String(Math.ceil(room.capacity / 10)));
  const [per, setPer] = useState('10');
  const [cols, setCols] = useState('5');
  const total = Number(units) * Number(per);
  return (
    <ConfirmDialog open onClose={onClose} title={`Plan type — ${room.name}`} confirmLabel="Générer le plan"
      description="Remplace entièrement le plan actuel (possible uniquement si aucun participant n’est placé dans la salle). Le plan généré est provisoire."
      onConfirm={async () => {
        await rpc('admin_generate_room_template', { p_room_id: room.id, p_kind: kind, p_units: Number(units), p_seats_per_unit: Number(per), p_columns: Number(cols) });
        toast.success('Plan type généré. Appliquez ensuite le quota Administration si nécessaire.');
        await onDone();
      }}>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Disposition">{({ id }) => (
          <Select id={id} value={kind} onChange={(e) => setKind(e.target.value as 'round' | 'row')}>
            <option value="round">Tables rondes</option>
            <option value="row">Rangées</option>
          </Select>
        )}</Field>
        <Field label={kind === 'round' ? 'Nombre de tables' : 'Nombre de rangées'}>{({ id }) => <Input id={id} inputMode="numeric" value={units} onChange={(e) => setUnits(e.target.value)} />}</Field>
        <Field label={kind === 'round' ? 'Places par table' : 'Places par rangée'}>{({ id }) => <Input id={id} inputMode="numeric" value={per} onChange={(e) => setPer(e.target.value)} />}</Field>
        {kind === 'round' && <Field label="Tables par ligne">{({ id }) => <Input id={id} inputMode="numeric" value={cols} onChange={(e) => setCols(e.target.value)} />}</Field>}
      </div>
      <Alert tone={total > room.capacity ? 'error' : 'info'}>
        {total} place(s) pour une capacité de {room.capacity}.{total > room.capacity && ' Le modèle dépasse la capacité : réduisez le nombre de places.'}
      </Alert>
    </ConfirmDialog>
  );
}

function QuotaDialog({ room, onClose, onDone }: { room: RoomSummary; onClose: () => void; onDone: () => Promise<void> }) {
  const [count, setCount] = useState(String(room.admin_priority_seats));
  return (
    <ConfirmDialog open onClose={onClose} title={`Places prioritaires Administration — ${room.name}`} confirmLabel="Appliquer"
      description="Les places les plus proches de la scène (tables entières en priorité) sont réservées en priorité aux membres de l’administration. Les étudiants n’y sont jamais placés automatiquement. Hypothèse à valider par l’organisation."
      onConfirm={async () => {
        await rpc('admin_apply_admin_quota', { p_room_id: room.id, p_count: Number(count) });
        await onDone();
      }}>
      <Field label="Nombre de places prioritaires" hint={`Entre 0 et ${room.capacity}. Les participants déjà placés ne sont pas déplacés.`}>
        {({ id, describedBy }) => <Input id={id} aria-describedby={describedBy} inputMode="numeric" value={count} onChange={(e) => setCount(e.target.value)} />}
      </Field>
    </ConfirmDialog>
  );
}
