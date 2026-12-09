// Connexion du personnel, mot de passe oublié et définition du mot de passe
// (lien d'invitation ou de réinitialisation reçu par e-mail).
// Aucun compte n'est créé ici : les comptes sont invités par un super administrateur.
import { useState, type ReactNode } from 'react';
import { Navigate, useNavigate } from 'react-router-dom';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { KeyRound, LogIn } from 'lucide-react';
import { Alert, Button, Field, Input } from '@/components/ui';
import { supabase } from '@/lib/supabase';
import { env } from '@/lib/env';
import { useAdmin } from '../AdminContext';

function AuthShell({ title, subtitle, children }: { title: string; subtitle?: ReactNode; children: ReactNode }) {
  return (
    <div className="flex min-h-dvh items-center justify-center bg-night px-4 py-10">
      <main className="on-light w-full max-w-md rounded-2xl bg-white p-6 shadow-2xl sm:p-8">
        <div className="mb-6 text-center">
          <span className="mx-auto flex size-12 items-center justify-center rounded-xl bg-night font-display text-2xl font-bold text-gold">M</span>
          <p className="mt-3 text-xs font-semibold tracking-widest text-burgundy uppercase">MBN Event Manager</p>
          <h1 className="mt-1 font-display text-2xl font-semibold text-night">{title}</h1>
          {subtitle && <p className="mt-2 text-sm text-muted">{subtitle}</p>}
        </div>
        {children}
      </main>
    </div>
  );
}

const loginSchema = z.object({
  email: z.string().trim().min(1, 'Adresse e-mail obligatoire.').email('Adresse e-mail invalide.'),
  password: z.string().min(1, 'Mot de passe obligatoire.'),
});

export function LoginPage() {
  const { status, passwordRecovery } = useAdmin();
  const [mode, setMode] = useState<'login' | 'forgot'>('login');
  const [error, setError] = useState<string | null>(null);
  const [sent, setSent] = useState(false);
  const form = useForm<z.infer<typeof loginSchema>>({ resolver: zodResolver(loginSchema), defaultValues: { email: '', password: '' } });

  if (passwordRecovery) return <Navigate to="/admin/mot-de-passe" replace />;
  if (status === 'ready') return <Navigate to="/admin" replace />;

  const onLogin = form.handleSubmit(async (v) => {
    setError(null);
    const { error: err } = await supabase.auth.signInWithPassword({ email: v.email.trim(), password: v.password });
    if (err) {
      setError(/fetch|network/i.test(err.message)
        ? 'Connexion au serveur impossible. Vérifiez votre connexion.'
        : 'Identifiants incorrects ou compte désactivé.');
    }
  });

  const onForgot = form.handleSubmit(async (v) => {
    setError(null);
    await supabase.auth.resetPasswordForEmail(v.email.trim(), { redirectTo: `${env.siteUrl}/admin/mot-de-passe` });
    // Réponse identique que le compte existe ou non (pas d'énumération)
    setSent(true);
  });

  const { errors, isSubmitting } = form.formState;
  return (
    <AuthShell title={mode === 'login' ? 'Espace organisation' : 'Mot de passe oublié'}
      subtitle={mode === 'login' ? 'Accès réservé à l’équipe organisatrice.' : 'Recevez un lien de réinitialisation par e-mail.'}>
      {status === 'forbidden' && (
        <Alert tone="error" className="mb-4" title="Accès refusé">
          Ce compte n’a pas accès au back-office ou a été désactivé. Contactez un super administrateur.
        </Alert>
      )}
      {sent ? (
        <div className="space-y-4">
          <Alert tone="success">Si un compte correspond à cette adresse, un e-mail de réinitialisation vient d’être envoyé.</Alert>
          <Button variant="secondary" className="w-full" onClick={() => { setSent(false); setMode('login'); }}>Retour à la connexion</Button>
        </div>
      ) : (
        <form onSubmit={mode === 'login' ? onLogin : onForgot} noValidate className="space-y-4">
          <Field label="Adresse e-mail" required error={errors.email?.message}>
            {({ id, describedBy, invalid }) => (
              <Input id={id} type="email" autoComplete="username" aria-describedby={describedBy} invalid={invalid} {...form.register('email')} />
            )}
          </Field>
          {mode === 'login' && (
            <Field label="Mot de passe" required error={errors.password?.message}>
              {({ id, describedBy, invalid }) => (
                <Input id={id} type="password" autoComplete="current-password" aria-describedby={describedBy} invalid={invalid} {...form.register('password')} />
              )}
            </Field>
          )}
          {error && <Alert tone="error">{error}</Alert>}
          <Button type="submit" className="w-full" size="lg" loading={isSubmitting}
            icon={mode === 'login' ? <LogIn className="size-4" aria-hidden /> : <KeyRound className="size-4" aria-hidden />}>
            {mode === 'login' ? 'Se connecter' : 'Envoyer le lien'}
          </Button>
          <button type="button" className="block w-full cursor-pointer text-center text-sm font-medium text-burgundy hover:underline"
            onClick={() => { setMode(mode === 'login' ? 'forgot' : 'login'); setError(null); form.clearErrors(); }}>
            {mode === 'login' ? 'Mot de passe oublié ?' : 'Retour à la connexion'}
          </button>
        </form>
      )}
    </AuthShell>
  );
}

export const passwordSchema = z.string()
  .min(12, '12 caractères minimum.')
  .max(128, '128 caractères maximum.')
  .refine((v) => /[a-zA-Z]/.test(v) && /[^a-zA-Z]/.test(v), 'Utilisez des lettres et au moins un chiffre ou symbole.');

const newPasswordSchema = z.object({
  password: passwordSchema,
  confirm: z.string(),
}).refine((v) => v.password === v.confirm, { path: ['confirm'], message: 'Les deux mots de passe ne correspondent pas.' });

export function PasswordForm({ onDone, submitLabel = 'Enregistrer le mot de passe' }: { onDone: () => void; submitLabel?: string }) {
  const [error, setError] = useState<string | null>(null);
  const form = useForm<z.infer<typeof newPasswordSchema>>({ resolver: zodResolver(newPasswordSchema), defaultValues: { password: '', confirm: '' } });
  const { errors, isSubmitting } = form.formState;
  const submit = form.handleSubmit(async (v) => {
    setError(null);
    const { error: err } = await supabase.auth.updateUser({ password: v.password });
    if (err) {
      setError(/weak|pwned|leaked/i.test(err.message)
        ? 'Ce mot de passe est trop faible ou figure dans une liste de mots de passe compromis. Choisissez-en un autre.'
        : 'Le mot de passe n’a pas pu être enregistré. Le lien a peut-être expiré : demandez-en un nouveau.');
      return;
    }
    form.reset();
    onDone();
  });
  return (
    <form onSubmit={submit} noValidate className="space-y-4">
      <Field label="Nouveau mot de passe" required hint="12 caractères minimum, lettres et chiffres ou symboles." error={errors.password?.message}>
        {({ id, describedBy, invalid }) => (
          <Input id={id} type="password" autoComplete="new-password" aria-describedby={describedBy} invalid={invalid} {...form.register('password')} />
        )}
      </Field>
      <Field label="Confirmation" required error={errors.confirm?.message}>
        {({ id, describedBy, invalid }) => (
          <Input id={id} type="password" autoComplete="new-password" aria-describedby={describedBy} invalid={invalid} {...form.register('confirm')} />
        )}
      </Field>
      {error && <Alert tone="error">{error}</Alert>}
      <Button type="submit" className="w-full" loading={isSubmitting}>{submitLabel}</Button>
    </form>
  );
}

export function SetPasswordPage() {
  const { session, status, clearPasswordRecovery } = useAdmin();
  const navigate = useNavigate();
  if (status === 'loading') return null;
  if (!session) {
    return (
      <AuthShell title="Lien expiré ou invalide">
        <Alert tone="warning">
          Ce lien n’est plus valable. Demandez un nouveau lien depuis la page de connexion (« Mot de passe oublié ? »)
          ou contactez un super administrateur.
        </Alert>
        <Button className="mt-4 w-full" variant="secondary" onClick={() => navigate('/admin/connexion')}>Page de connexion</Button>
      </AuthShell>
    );
  }
  return (
    <AuthShell title="Définir votre mot de passe" subtitle={session.user.email}>
      <PasswordForm submitLabel="Enregistrer et accéder au back-office" onDone={() => {
        clearPasswordRecovery();
        window.history.replaceState(null, '', window.location.pathname);
        navigate('/admin', { replace: true });
      }} />
    </AuthShell>
  );
}
