// Mon compte : nom affiché, rôles et changement de mot de passe.
import { useState } from 'react';
import { Badge, Button, Field, Input } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { useAdmin } from '../AdminContext';
import { PageHeader } from '../components/common';
import { PasswordForm } from './AuthPages';

export default function AccountPage() {
  const { me, reloadMe } = useAdmin();
  const toast = useToast();
  const [name, setName] = useState(me?.full_name ?? '');
  const [busy, setBusy] = useState(false);
  const [pwdKey, setPwdKey] = useState(0);
  if (!me) return null;
  const saveName = async () => {
    setBusy(true);
    try {
      await rpc('admin_update_profile', { p_user_id: me.id, p_full_name: name.trim() });
      toast.success('Nom enregistré.');
      await reloadMe();
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <div className="max-w-2xl space-y-6">
      <PageHeader title="Mon compte" />
      <section className="space-y-4 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="acc-profile">
        <h2 id="acc-profile" className="font-display text-xl font-semibold">Profil</h2>
        <p className="text-sm"><span className="text-muted">Adresse e-mail :</span> <strong>{me.email}</strong></p>
        <div className="flex flex-wrap gap-1.5" aria-label="Rôles">{me.roles.map((r) => <Badge key={r.code} tone="neutral">{r.name}</Badge>)}</div>
        <form className="flex flex-wrap items-end gap-3" onSubmit={(e) => { e.preventDefault(); void saveName(); }}>
          <Field label="Nom affiché" className="w-full sm:w-80">{({ id }) => <Input id={id} value={name} maxLength={120} onChange={(e) => setName(e.target.value)} autoComplete="name" />}</Field>
          <Button type="submit" loading={busy} disabled={!name.trim() || name.trim() === (me.full_name ?? '')}>Enregistrer</Button>
        </form>
      </section>
      <section className="space-y-4 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="acc-pwd">
        <div>
          <h2 id="acc-pwd" className="font-display text-xl font-semibold">Mot de passe</h2>
          <p className="text-sm text-muted">12 caractères minimum, avec des lettres et au moins un chiffre ou un symbole.</p>
        </div>
        <PasswordForm key={pwdKey} onDone={() => { toast.success('Mot de passe modifié.'); setPwdKey((k) => k + 1); }} submitLabel="Changer le mot de passe" />
      </section>
    </div>
  );
}
