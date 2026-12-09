// =============================================================================
// Edge Function « submit-payment-proof » — dépôt d'un justificatif de paiement
// depuis l'espace de suivi (référence + jeton de suivi, sans compte).
// Contrôles : jeton, état de la réservation, taille (5 Mo), type réel du
// fichier, limite de débit par adresse IP. Le fichier est stocké dans le
// bucket privé « payment-proofs/<booking_id>/<uuid>.<ext> ».
// Un justificatif ne valide JAMAIS le paiement : validation manuelle requise.
// Déployer avec : supabase functions deploy submit-payment-proof --no-verify-jwt
// =============================================================================
import { MAX_PROOF_BYTES, sanitizeFileName, sniffProofType } from '../_shared/proof-file.ts';
import {
  adminClient, clientIp, env, handler, HttpError, json, rpcError, sha256Hex,
} from '../_shared/server/http.ts';

const BUCKET = 'payment-proofs';

Deno.serve(handler(async (req) => {
  const contentType = req.headers.get('content-type') ?? '';
  if (!contentType.toLowerCase().startsWith('multipart/form-data')) {
    throw new HttpError(415, 'INVALID_PAYLOAD', 'Format de requête invalide.');
  }
  const declaredLength = Number(req.headers.get('content-length') ?? '0');
  if (declaredLength > MAX_PROOF_BYTES + 64 * 1024) {
    throw new HttpError(413, 'FILE_TOO_LARGE', 'Le fichier dépasse la taille maximale de 5 Mo.');
  }

  const db = adminClient();

  // Limite de débit par adresse IP (empreinte salée, jamais l'adresse en clair)
  const ip = clientIp(req);
  if (ip) {
    const key = `proof:ip:${await sha256Hex(env('IP_HASH_SALT', false) + ip)}`;
    const { error } = await db.rpc('check_rate_limit', { p_key: key, p_limit: 10, p_window_seconds: 3600 });
    if (error) throw rpcError(error);
  }

  const form = await req.formData().catch(() => null);
  if (!form) throw new HttpError(400, 'INVALID_PAYLOAD', 'Formulaire invalide.');
  const reference = String(form.get('reference') ?? '').trim().toUpperCase();
  const token = String(form.get('token') ?? '').trim();
  const transactionReference = String(form.get('transaction_reference') ?? '').trim() || null;
  const comment = String(form.get('comment') ?? '').trim() || null;
  const file = form.get('file');

  if (!reference || !token) throw new HttpError(400, 'INVALID_PAYLOAD', 'Référence ou lien de suivi manquant.');
  if (!(file instanceof File)) throw new HttpError(400, 'INVALID_PAYLOAD', 'Aucun fichier reçu.');
  if (file.size === 0) throw new HttpError(400, 'INVALID_FILE', 'Le fichier est vide.');
  if (file.size > MAX_PROOF_BYTES) throw new HttpError(413, 'FILE_TOO_LARGE', 'Le fichier dépasse la taille maximale de 5 Mo.');

  const bytes = new Uint8Array(await file.arrayBuffer());
  const kind = sniffProofType(bytes);
  if (!kind) {
    throw new HttpError(415, 'INVALID_FILE_TYPE', 'Format non accepté. Formats autorisés : PDF, JPEG, PNG, WebP ou HEIC.');
  }

  // Vérification du jeton et de l'état de la réservation
  const { data: check, error: checkError } = await db.rpc('verify_booking_token', { p_reference: reference, p_token: token });
  if (checkError) throw rpcError(checkError);
  if (!check?.can_upload) {
    throw new HttpError(409, 'INVALID_BOOKING_STATE', 'Cette réservation n’accepte plus de justificatif (déjà réglée, close ou limite atteinte).');
  }

  const path = `${check.booking_id}/${crypto.randomUUID()}.${kind.ext}`;
  const { error: uploadError } = await db.storage.from(BUCKET).upload(path, bytes, {
    contentType: kind.mime,
    upsert: false,
    cacheControl: 'no-store',
  });
  if (uploadError) {
    console.error(`Téléversement impossible : ${uploadError.message}`);
    throw new HttpError(502, 'UPLOAD_FAILED', 'Le fichier n’a pas pu être enregistré. Merci de réessayer.');
  }

  const { data: registered, error: registerError } = await db.rpc('register_payment_proof', {
    p_reference: reference,
    p_token: token,
    p_storage_path: path,
    p_mime_type: kind.mime,
    p_size_bytes: bytes.length,
    p_original_name: sanitizeFileName(file.name),
    p_transaction_reference: transactionReference,
    p_comment: comment,
  });
  if (registerError) {
    // Annulation : aucun fichier orphelin
    await db.storage.from(BUCKET).remove([path]);
    throw rpcError(registerError);
  }

  return json(req, 200, {
    ok: true,
    proof_id: registered?.proof_id,
    payment_status: registered?.payment_status,
    message: 'Justificatif reçu. Il sera vérifié par notre équipe ; vous recevrez vos billets après validation du paiement.',
  });
}));
