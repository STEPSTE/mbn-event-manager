// Contrôle des justificatifs de paiement : type réel déterminé par la
// signature binaire du fichier (le type annoncé par le navigateur n'est pas fiable).

export const MAX_PROOF_BYTES = 5 * 1024 * 1024;

export type ProofKind = { mime: string; ext: string };

const HEIF_BRANDS = new Set(['heic', 'heix', 'hevc', 'hevx', 'heim', 'heis', 'mif1', 'msf1']);

export function sniffProofType(bytes: Uint8Array): ProofKind | null {
  const b = bytes;
  const ascii = (start: number, len: number) => String.fromCharCode(...b.subarray(start, start + len));
  if (b.length >= 5 && ascii(0, 5) === '%PDF-') return { mime: 'application/pdf', ext: 'pdf' };
  if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return { mime: 'image/jpeg', ext: 'jpg' };
  if (b.length >= 8 && b[0] === 0x89 && ascii(1, 3) === 'PNG' && b[4] === 0x0d && b[5] === 0x0a) return { mime: 'image/png', ext: 'png' };
  if (b.length >= 12 && ascii(0, 4) === 'RIFF' && ascii(8, 4) === 'WEBP') return { mime: 'image/webp', ext: 'webp' };
  if (b.length >= 12 && ascii(4, 4) === 'ftyp' && HEIF_BRANDS.has(ascii(8, 4))) return { mime: 'image/heic', ext: 'heic' };
  return null;
}

export function sanitizeFileName(name: string | null | undefined): string {
  const base = String(name ?? 'justificatif').split(/[\\/]/).pop() ?? 'justificatif';
  return base.replace(/[\u0000-\u001f<>:"|?*]/g, '').slice(0, 160) || 'justificatif';
}
