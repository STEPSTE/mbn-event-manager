# Déploiement sur Vercel

Le fichier `vercel.json` reprend la configuration Netlify : build Vite
(`npm run build` → `dist`), toutes les routes servies par `index.html`, mêmes
en-têtes de sécurité (CSP, HSTS, X-Frame-Options…) et même cache.

## Étapes

1. Sur vercel.com : **Add New › Project**, puis importez le dépôt Git du projet
   (ou, en ligne de commande : `npx vercel` à la racine du projet).
2. Framework : *Vite* (détecté). Ne changez ni la commande de build ni le dossier.
3. **Settings › Environment Variables** (Production) :
   - `VITE_SUPABASE_URL` : URL du projet Supabase (`https://xxxx.supabase.co`) ;
   - `VITE_SUPABASE_ANON_KEY` : clé publique *anon* (jamais la clé `service_role`) ;
   - `VITE_PUBLIC_SITE_URL` : l'adresse finale, ex. `https://gala-mbn.vercel.app`
     (elle sert aux liens de suivi et aux **QR codes d'inscription**) ;
   - facultatif : `VITE_EVENT_SLUG`.
4. **Deploy**. Après un changement de variable, relancez un déploiement
   (les variables `VITE_*` sont intégrées au moment du build).
5. Dans Supabase › Authentication › URL Configuration, ajoutez l'adresse Vercel
   (Site URL et Redirect URLs), puis mettez la même adresse dans le secret
   `PUBLIC_SITE_URL` des Edge Functions (liens des e-mails).
6. Imprimez les QR codes depuis *Back-office › QR codes d'inscription* **après**
   avoir fixé l'adresse définitive : ils encodent `VITE_PUBLIC_SITE_URL`.

Si Supabase utilise un domaine personnalisé, ajoutez-le à `connect-src` dans
`vercel.json` (https:// et wss://).
