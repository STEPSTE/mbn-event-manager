#!/usr/bin/env bash
# Regroupe toutes les migrations dans supabase/install-production.sql
# (installation par copier-coller dans l'éditeur SQL de Supabase).
set -euo pipefail
cd "$(dirname "$0")/.."
{
  echo "-- MBN Event Manager — installation complète de la base (production)"
  echo "-- À coller dans Supabase › SQL Editor › New query, puis Run. Une seule fois, sur un projet vide."
  echo "-- Contient uniquement le schéma et les données de référence : aucune donnée de démonstration, aucun compte, aucun mot de passe."
  echo "-- Fichier généré à partir de supabase/migrations/ (ne pas modifier à la main)."
  for f in supabase/migrations/*.sql; do
    printf '\n-- ==================================================================\n-- %s\n-- ==================================================================\n' "$(basename "$f")"
    cat "$f"; echo
  done
} > supabase/install-production.sql
echo "supabase/install-production.sql régénéré."
