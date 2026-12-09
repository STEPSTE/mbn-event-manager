/** Téléchargement d'un fichier généré dans le navigateur. */
export function downloadBytes(bytes: Uint8Array | ArrayBuffer | string, filename: string, mime: string): void {
  const part: BlobPart = typeof bytes === 'string' ? bytes : bytes instanceof Uint8Array ? new Uint8Array(bytes) : bytes;
  const blob = new Blob([part], { type: mime });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.rel = 'noopener';
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
}
