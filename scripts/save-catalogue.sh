#!/bin/bash
# Save the running shop's catalogue (and files uploaded this session) to the
# repo. Same rules as admin.yml's "Save the edited catalogue back to the repo":
# employee rows never leave the runner (public repo), structure only.
# $1 = commit message.
set -uo pipefail
MSG="${1:-admin session: catalogue updated}"
if [ -z "$(docker ps -a --filter name=ps -q)" ]; then echo "no container; nothing to save"; exit 0; fi
mysqldump -h 127.0.0.1 -u root -pshoproot --single-transaction --no-tablespaces \
  --skip-comments --default-character-set=utf8mb4 jinwu_shop \
  --ignore-table=jinwu_shop.ps_employee > shop.sql || exit 1
mysqldump -h 127.0.0.1 -u root -pshoproot --no-data --skip-comments jinwu_shop ps_employee >> shop.sql
gzip -9 -c shop.sql > db/mlicanada_shop.sql.gz
rm -f shop.sql
# Files uploaded in the admin since boot (the .mli-boot marker is written by
# admin.yml after the overlay); pictures and documents only, caches excluded.
if docker exec ps test -f /var/www/html/.mli-boot; then
  docker exec ps sh -c 'cd /var/www/html && find img modules upload download themes/*/assets/img -type f -newer .mli-boot \
      \( -iname "*.jpg" -o -iname "*.jpeg" -o -iname "*.png" -o -iname "*.gif" -o -iname "*.webp" -o -iname "*.svg" -o -iname "*.pdf" -o -iname "*.ico" \) \
      -not -path "img/tmp/*" -not -path "*/cache/*" -size -15M 2>/dev/null' > new-uploads.txt || true
  echo "files uploaded this session: $(wc -l < new-uploads.txt)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    mkdir -p "uploads/$(dirname "$f")"
    docker cp "ps:/var/www/html/$f" "uploads/$f" && echo "  saved $f"
  done < new-uploads.txt
  rm -f new-uploads.txt
  git add uploads 2>/dev/null || true
fi
git config user.name 'github-actions[bot]'
git config user.email 'github-actions[bot]@users.noreply.github.com'
git add db/mlicanada_shop.sql.gz
git diff --cached --quiet || git commit -q -m "$MSG"
git push -q || { echo "::warning::push rejected - pulling and retrying"; git pull -q --rebase && git push -q; }
