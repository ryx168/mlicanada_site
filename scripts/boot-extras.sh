#!/bin/bash
# Run by admin.yml once PrestaShop and the overlay are in place (owner 2026-12-02).
# 1. files uploaded in earlier sessions (uploads/ in this repo: public pictures),
# 2. every file edited in earlier sessions with the file manager or the admin
#    (edits.tgz in the PRIVATE R2 bucket - theme files are licensed, never in this public repo),
# 3. the file manager itself, into the admin directory (SuperAdmin login only),
# 4. the marker: anything newer than it was changed in THIS session and is saved
#    by scripts/save-catalogue.sh.
set -uo pipefail
W=/var/www/html
ADMIN=$(docker exec ps sh -c "ls -d $W/admin* 2>/dev/null | head -1" | xargs -r basename)
ADMIN=${ADMIN:-admin}

if [ -d uploads ] && [ -n "$(ls -A uploads 2>/dev/null)" ]; then
  docker cp uploads/. ps:$W/
  echo "restored $(find uploads -type f | wc -l) uploaded file(s) from the repo"
fi

# Static pages that are not PrestaShop's (index.html snapshot, index-old.html,
# the 2021 index_old.html + its pages and MLI_files/) - into the shop so staff
# see them in the file manager. Saved edits below overwrite them.
if [ -d static-extra ]; then
  docker cp static-extra/. ps:$W/
  echo "static pages copied in: $(find static-extra -type f | wc -l) file(s)"
fi

rm -rf edits edits.tgz; mkdir -p edits
if [ -n "${CLOUDFLARE_API_TOKEN:-}" ] && npx --yes wrangler@4 r2 object get "mlicanada-admin/edits.tgz" --remote --file=edits.tgz >/dev/null 2>&1; then
  tar -xzf edits.tgz -C edits && docker cp edits/. ps:$W/
  echo "restored $(find edits -type f | wc -l) edited file(s) from R2"
else
  echo "no saved edits in R2 yet (or no token) - starting clean"
fi

docker exec ps mkdir -p "$W/$ADMIN/filemanager"
docker cp scripts/filemanager/. "ps:$W/$ADMIN/filemanager/"
echo "file manager installed at /$ADMIN/filemanager/"

docker exec ps sh -c "chown -R www-data:www-data $W"
sleep 2
docker exec ps touch $W/.mli-boot
