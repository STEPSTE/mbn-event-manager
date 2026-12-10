// Utilisateurs et rôles : invitations (aucun mot de passe défini par un
// administrateur), attribution des rôles, activation, réinitialisation du mot
// de passe par e-mail et matrice des permissions par rôle.
import { useEffect, useMemo, useState } from 'react';
import { KeyRound, Save, ShieldCheck, UserPlus } from 'lucide-react';
import { z } from 'zod';
import { Alert, Badge, Button, Dialog, Field, Input, Spinner } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { callFunction, rpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { useAsync } from '@/lib/useAsync';
import { useAdmin } from '../AdminContext';
import { ConfirmDialog, DataTable, LoadError, PageHeader, SearchInput, type Column } from '../components/common';
import type { AdminUser, RoleInfo, UsersPayload } from '../lib/types';

const fmt = (iso?: string | null) => (iso ? new Date(iso).toLocaleString('fr-FR', { dateStyle: 'short', timeStyle: 'short' }) : 'Jamais');
const emailSchema = z.string().trim().email('Adresse e-mail invalide.');

export default function UsersPage() {
  const { me } = useAdmin();
  const toast = useToast();
  const data = useAsync(() => rpc<UsersPayload>('admin_list_users', {}), []);
  const [q, setQ] = useState('');
  const [invite, setInvite] = useState(false);
  const [editRoles, setEditRoles] = useState<AdminUser | null>(null);
  const [toggle, setToggle] = useState<AdminUser | null>(null);
  const [reset, setReset] = useState<AdminUser | null>(null);
  const roleName = useMemo(() => Object.fromEntries((data.data?.roles ?? []).map((r) => [r.code, r.name])), [data.data]);

  const users = (data.data?.users ?? []).filter((u) => !q.trim() || `${u.full_name ?? ''} ${u.email}`.toLowerCase().includes(q.trim().toLowerCase()));
  const columns: Column<AdminUser>[] = [
    { key: 'name', header: 'Utilisateur', cell: (u) => (
      <div className="min-w-0">
        <p className="font-medium">{u.full_name || '—'} {u.id === me?.id && <Badge tone="info">Vous</Badge>}</p>
        <p className="truncate text-xs text-muted">{u.email}</p>
      </div>
    ) },
    { key: 'roles', header: 'Rôles', cell: (u) => (
      <div className="flex flex-wrap gap-1">{u.roles.length ? u.roles.map((r) => <Badge key={r} tone={r === 'super_admin' ? 'warning' : 'neutral'}>{roleName[r] ?? r}</Badge>) : <span className="text-xs text-muted">Aucun</span>}</div>
    ) },
    { key: 'status', header: 'Statut', cell: (u) => <Badge tone={u.is_active ? 'success' : 'neutral'}>{u.is_active ? 'Actif' : 'Désactivé'}</Badge> },
    { key: 'seen', header: 'Dernière activité', hideOnMobile: true, cell: (u) => <span className="whitespace-nowrap text-sm">{fmt(u.last_seen_at)}</span> },
    { key: 'actions', header: <span className="sr-only">Actions</span>, cell: (u) => (
      <div className="flex flex-wrap justify-end gap-1">
        <Button size="sm" variant="secondary" onClick={() => setEditRoles(u)}>Rôles</Button>
        <Button size="sm" variant="ghost" icon={<KeyRound className="size-4" aria-hidden />} onClick={() => setReset(u)} aria-label={`Envoyer un lien de réinitialisation à ${u.email}`} title="Réinitialiser le mot de passe" />
        {u.id !== me?.id && <Button size="sm" variant="ghost" onClick={() => setToggle(u)}>{u.is_active ? 'Désactiver' : 'Réactiver'}</Button>}
      </div>
    ) },
  ];

  if (data.error) return <LoadError error={data.error} onRetry={data.reload} />;
  if (!data.data) return <Spinner />;
  return (
    <div className="space-y-6">
      <PageHeader title="Utilisateurs et rôles"
        description="Les comptes sont créés par invitation : chaque personne choisit elle-même son mot de passe via le lien reçu par e-mail. Aucun mot de passe n’est jamais défini ni visible par un administrateur."
        actions={<Button icon={<UserPlus className="size-4" aria-hidden />} onClick={() => setInvite(true)}>Inviter un utilisateur</Button>} />

      <section className="space-y-3">
        <SearchInput value={q} onChange={setQ} placeholder="Nom ou e-mail" className="w-full sm:w-80" />
        <DataTable rows={users} columns={columns} caption="Comptes du back-office" />
      </section>

      <PermissionMatrix payload={data.data} onSaved={data.reload} />

      {invite && <InviteDialog roles={data.data.roles} onClose={() => setInvite(false)} onDone={() => { setInvite(false); void data.reload(); }} />}
      {editRoles && <RolesDialog user={editRoles} roles={data.data.roles} onClose={() => setEditRoles(null)} onDone={() => { setEditRoles(null); void data.reload(); }} />}
      <ConfirmDialog open={Boolean(toggle)} onClose={() => setToggle(null)} tone={toggle?.is_active ? 'danger' : 'primary'}
        title={toggle?.is_active ? 'Désactiver le compte' : 'Réactiver le compte'} confirmLabel={toggle?.is_active ? 'Désactiver' : 'Réactiver'}
        description={toggle?.is_active ? `${toggle.email} ne pourra plus accéder au back-office (les sessions en cours perdent immédiatement leurs droits).` : `${toggle?.email} retrouvera l’accès avec ses rôles actuels.`}
        onConfirm={async () => {
          await rpc('admin_set_user_active', { p_user_id: toggle!.id, p_active: !toggle!.is_active });
          toast.success(toggle!.is_active ? 'Compte désactivé.' : 'Compte réactivé.');
          setToggle(null);
          void data.reload();
        }} />
      <ConfirmDialog open={Boolean(reset)} onClose={() => setReset(null)} title="Réinitialiser le mot de passe" confirmLabel="Envoyer le lien"
        description={`Un e-mail contenant un lien de réinitialisation sera envoyé à ${reset?.email}. Le mot de passe actuel reste valable tant que le lien n’a pas été utilisé.`}
        onConfirm={async () => {
          await callFunction('admin-users', { action: 'send_reset', user_id: reset!.id });
          toast.success('Lien de réinitialisation envoyé.');
          setReset(null);
        }} />
    </div>
  );
}

function RoleChecklist({ roles, value, onChange }: { roles: RoleInfo[]; value: string[]; onChange: (v: string[]) => void }) {
  return (
    <fieldset className="space-y-2">
      <legend className="mb-1 text-sm font-semibold">Rôles</legend>
      {roles.map((r) => (
        <label key={r.code} className="flex cursor-pointer items-start gap-3 rounded-xl border border-line p-3 hover:bg-ivory has-[:checked]:border-burgundy has-[:checked]:bg-burgundy-50/50">
          <input type="checkbox" className="mt-1 size-4 accent-burgundy" checked={value.includes(r.code)}
            onChange={(e) => onChange(e.target.checked ? [...value, r.code] : value.filter((x) => x !== r.code))} />
          <span><span className="font-medium">{r.name}</span>{r.description && <span className="block text-xs text-muted">{r.description}</span>}</span>
        </label>
      ))}
    </fieldset>
  );
}

function InviteDialog({ roles, onClose, onDone }: { roles: RoleInfo[]; onClose: () => void; onDone: () => void }) {
  const toast = useToast();
  const [email, setEmail] = useState('');
  const [name, setName] = useState('');
  const [selected, setSelected] = useState<string[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const submit = async () => {
    const parsed = emailSchema.safeParse(email);
    if (!parsed.success) { setError(parsed.error.issues[0].message); return; }
    if (!selected.length) { setError('Sélectionnez au moins un rôle.'); return; }
    setBusy(true);
    setError(null);
    try {
      const res = await callFunction<{ invited: boolean }>('admin-users', { action: 'invite', email: parsed.data, full_name: name.trim(), roles: selected });
      toast.success(res.invited ? 'Invitation envoyée.' : 'Ce compte existait déjà : ses rôles ont été mis à jour.');
      onDone();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <Dialog open onClose={onClose} title="Inviter un utilisateur" description="La personne recevra un e-mail pour définir son mot de passe (lien à usage unique)."
      footer={<><Button variant="ghost" onClick={onClose}>Annuler</Button><Button onClick={submit} loading={busy} icon={<UserPlus className="size-4" aria-hidden />}>Envoyer l’invitation</Button></>}>
      <div className="space-y-4">
        <Field label="Adresse e-mail" required>{({ id }) => <Input id={id} type="email" autoComplete="off" value={email} onChange={(e) => setEmail(e.target.value)} />}</Field>
        <Field label="Nom complet">{({ id }) => <Input id={id} value={name} maxLength={120} onChange={(e) => setName(e.target.value)} />}</Field>
        <RoleChecklist roles={roles} value={selected} onChange={setSelected} />
        {error && <Alert tone="error">{error}</Alert>}
      </div>
    </Dialog>
  );
}

function RolesDialog({ user, roles, onClose, onDone }: { user: AdminUser; roles: RoleInfo[]; onClose: () => void; onDone: () => void }) {
  const toast = useToast();
  const [selected, setSelected] = useState<string[]>(user.roles);
  const [name, setName] = useState(user.full_name ?? '');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const save = async () => {
    setBusy(true);
    setError(null);
    try {
      await rpc('admin_set_user_roles', { p_user_id: user.id, p_role_codes: selected });
      if (name.trim() !== (user.full_name ?? '')) await rpc('admin_update_profile', { p_user_id: user.id, p_full_name: name.trim() });
      toast.success('Compte mis à jour.');
      onDone();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <Dialog open onClose={onClose} title={`Compte — ${user.email}`}
      footer={<><Button variant="ghost" onClick={onClose}>Annuler</Button><Button onClick={save} loading={busy}>Enregistrer</Button></>}>
      <div className="space-y-4">
        <Field label="Nom complet">{({ id }) => <Input id={id} value={name} maxLength={120} onChange={(e) => setName(e.target.value)} />}</Field>
        <RoleChecklist roles={roles} value={selected} onChange={setSelected} />
        {selected.length === 0 && <Alert tone="warning">Sans rôle, ce compte n’aura plus accès au back-office.</Alert>}
        {error && <Alert tone="error">{error}</Alert>}
      </div>
    </Dialog>
  );
}

function PermissionMatrix({ payload, onSaved }: { payload: UsersPayload; onSaved: () => void }) {
  const toast = useToast();
  const editable = payload.roles.filter((r) => r.code !== 'super_admin');
  const [draft, setDraft] = useState<Record<string, Set<string>>>({});
  const [saving, setSaving] = useState<string | null>(null);
  useEffect(() => {
    setDraft(Object.fromEntries(payload.roles.map((r) => [r.code, new Set(r.permissions)])));
  }, [payload]);
  const categories = useMemo(() => {
    const map = new Map<string, typeof payload.permissions>();
    for (const p of payload.permissions) map.set(p.category, [...(map.get(p.category) ?? []), p]);
    return [...map.entries()];
  }, [payload]);
  const dirtyRoles = editable.filter((r) => {
    const d = draft[r.code];
    return d && (d.size !== r.permissions.length || r.permissions.some((p) => !d.has(p)));
  });
  const toggle = (role: string, perm: string) => setDraft((cur) => {
    const next = new Set(cur[role]);
    if (next.has(perm)) next.delete(perm); else next.add(perm);
    return { ...cur, [role]: next };
  });
  const save = async (role: RoleInfo) => {
    setSaving(role.code);
    try {
      await rpc('admin_set_role_permissions', { p_role_code: role.code, p_permissions: [...draft[role.code]] });
      toast.success(`Permissions du rôle « ${role.name} » enregistrées.`);
      onSaved();
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setSaving(null);
    }
  };

  return (
    <section className="space-y-3 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="perm-title">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 id="perm-title" className="flex items-center gap-2 font-display text-xl font-semibold"><ShieldCheck className="size-5 text-burgundy" aria-hidden />Permissions par rôle</h2>
          <p className="text-sm text-muted">Le super administrateur dispose de toutes les permissions. Chaque modification est tracée dans le journal d’audit et s’applique immédiatement.</p>
        </div>
        {dirtyRoles.length > 0 && (
          <div className="flex flex-wrap gap-2">
            {dirtyRoles.map((r) => (
              <Button key={r.code} size="sm" icon={<Save className="size-4" aria-hidden />} loading={saving === r.code} onClick={() => save(r)}>Enregistrer « {r.name} »</Button>
            ))}
          </div>
        )}
      </div>
      <div className="overflow-x-auto rounded-xl border border-line">
        <table className="w-full text-sm">
          <caption className="sr-only">Matrice des permissions par rôle</caption>
          <thead className="bg-ivory text-xs">
            <tr>
              <th scope="col" className="px-3 py-2.5 text-left font-semibold">Permission</th>
              {payload.roles.map((r) => <th key={r.code} scope="col" className="px-2 py-2.5 text-center font-semibold">{r.name}</th>)}
            </tr>
          </thead>
          {categories.map(([cat, perms]) => (
            <tbody key={cat} className="divide-y divide-line">
              <tr className="bg-night/[0.03]"><th colSpan={payload.roles.length + 1} scope="colgroup" className="px-3 py-1.5 text-left text-xs font-semibold tracking-wide text-muted uppercase">{cat}</th></tr>
              {perms.map((p) => (
                <tr key={p.code}>
                  <th scope="row" className="px-3 py-2 text-left font-normal"><span className="block">{p.description}</span><span className="font-mono text-xs text-muted">{p.code}</span></th>
                  {payload.roles.map((r) => (
                    <td key={r.code} className="px-2 py-2 text-center">
                      <input type="checkbox" className="size-4 accent-burgundy" aria-label={`${r.name} — ${p.description}`}
                        checked={r.code === 'super_admin' || Boolean(draft[r.code]?.has(p.code))} disabled={r.code === 'super_admin'}
                        onChange={() => toggle(r.code, p.code)} />
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          ))}
        </table>
      </div>
    </section>
  );
}
