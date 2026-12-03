#!/bin/bash
# Rebuild the static site and the D1 catalogue from the PrestaShop running in
# THIS runner, then deploy to Cloudflare Pages.
#
# The crawl must see mlicanada.com URLs, not the tunnel hostname, or every
# <link rel="canonical"> in the export would point at a dead trycloudflare
# address. So the shop domain is set back to mlicanada.com and the crawl
# reaches Apache through /etc/hosts.
set -uo pipefail

MYSQL="mysql -h 127.0.0.1 -u root -pshoproot"
DB=jinwu_shop
HOST=mlicanada.com
OUT="$PWD/export"
PROJECT=mlicanada-holding

echo "== put the shop back on its real domain =="
$MYSQL "$DB" -e "
  UPDATE ps_shop_url SET domain='$HOST', domain_ssl='$HOST', physical_uri='/';
  UPDATE ps_configuration SET value='$HOST' WHERE name IN ('PS_SHOP_DOMAIN','PS_SHOP_DOMAIN_SSL');
  UPDATE ps_configuration SET value='0' WHERE name IN ('PS_SSL_ENABLED','PS_SSL_ENABLED_EVERYWHERE');"
docker exec ps sh -c 'rm -rf /var/www/html/var/cache/*' || true
grep -q " $HOST\$" /etc/hosts || echo "127.0.0.1 $HOST" | sudo tee -a /etc/hosts >/dev/null
sleep 5
code=$(curl -s -o /dev/null -w '%{http_code}' "http://$HOST/en/" || true)
echo "   http://$HOST/en/ -> $code"
if [ "$code" != "200" ]; then echo "shop is not answering on its own domain; aborting"; exit 1; fi

echo "== canonical URL for every ACTIVE product, from the shop itself =="
# Only active ids: an inactive product 404s, exactly as on the live site.
$MYSQL "$DB" -N -B -e "SELECT id_product FROM ps_product WHERE active=1 ORDER BY id_product" > ids.txt
echo "   active products: $(wc -l < ids.txt)"
python3 scripts/canon.py ids.txt canon.tsv 6 "http://$HOST"

echo "== page list =="
python3 - <<'PY'
import re
pages = set()
for line in open('canon.tsv', encoding='utf-8'):
    p = line.rstrip('\n').split('\t')
    if len(p) >= 4 and p[3].endswith('.html') and 'controller=404' not in p[3]:
        pages.add(p[3])
open('pages.txt', 'w', newline='\n').write('\n'.join(sorted(pages)) + '\n')
print('   product pages:', len(pages))
PY
# Categories, CMS pages and the two language roots come straight out of the
# database - as THREE separate queries, not one UNION. ps_category_lang and
# ps_cms_lang do not share a collation, so the UNION died with
#   ERROR 1271: Illegal mix of collations for operation 'UNION'
# and because mysql's non-zero exit was never checked, pages.txt silently kept
# only the 518 product pages: no categories, no CMS, not even /en/ or /qc/.
# The crawl then "succeeded" with a third of the site missing.
before=$(wc -l < pages.txt)
$MYSQL "$DB" -N -B -e "
  SELECT CONCAT('http://$HOST/', l.iso_code, '/', c.id_category, '-', cl.link_rewrite)
  FROM ps_category c
  JOIN ps_category_lang cl ON cl.id_category=c.id_category
  JOIN ps_lang l ON l.id_lang=cl.id_lang
  WHERE c.active=1 AND c.id_category>1" >> pages.txt   || { echo "::error::category URL query failed"; exit 1; }
cats=$(( $(wc -l < pages.txt) - before )); before=$(wc -l < pages.txt)
$MYSQL "$DB" -N -B -e "
  SELECT CONCAT('http://$HOST/', l.iso_code, '/content/', m.id_cms, '-', ml.link_rewrite)
  FROM ps_cms m JOIN ps_cms_lang ml ON ml.id_cms=m.id_cms
  JOIN ps_lang l ON l.id_lang=ml.id_lang WHERE m.active=1" >> pages.txt   || { echo "::error::CMS URL query failed"; exit 1; }
cms=$(( $(wc -l < pages.txt) - before )); before=$(wc -l < pages.txt)
$MYSQL "$DB" -N -B -e "
  SELECT CONCAT('http://$HOST/', iso_code, '/') FROM ps_lang WHERE active=1" >> pages.txt   || { echo "::error::language root query failed"; exit 1; }
roots=$(( $(wc -l < pages.txt) - before ))
echo "   categories: $cats   cms: $cms   language roots: $roots"
# None of these may be zero: each one was silently zero before this.
if [ "$cats" -eq 0 ] || [ "$cms" -eq 0 ] || [ "$roots" -eq 0 ]; then
  echo "::error::the page list is incomplete (categories=$cats cms=$cms roots=$roots)"
  exit 1
fi
sort -u -o pages.txt pages.txt
echo "   total pages to crawl: $(wc -l < pages.txt)"

# Files uploaded in earlier admin sessions (uploads/, e.g. slide pictures) are
# not in the R2 overlay, so the container does not have them and the crawl
# would publish a broken image. Put them in before crawling. (owner 2026-12-02;
# the admin workflow will also restore them at boot once that change lands.)
if [ -d uploads ] && [ -n "$(ls -A uploads 2>/dev/null)" ] && docker ps --filter name=ps -q 2>/dev/null | grep -q .; then
  docker cp uploads/. ps:/var/www/html/ && docker exec ps sh -c 'chown -R www-data:www-data /var/www/html/modules /var/www/html/img 2>/dev/null || true'
  echo "   restored $(find uploads -type f | wc -l) uploaded file(s) into the shop before crawling"
fi

echo "== crawl =="
rm -rf "$OUT"; mkdir -p "$OUT"
OUT="$OUT" HOSTNAME_="$HOST" bash scripts/crawl.sh "$OUT" "$HOST" pages.txt

echo "== normalise, then refuse to publish a broken export =="
python3 scripts/normalise.py "$OUT" "$HOST"
# --redirects: `/`, `/2-products` and the account paths are referenced by every
# page and are served by a _redirects rule, not a file. Without this the guard
# refuses a site that works - 6117 "missing" page refs across all 679 pages.
python3 scripts/check-refs.py "$OUT" "$HOST" --known scripts/known-broken.txt         --redirects scripts/_redirects || {
  echo "::error::export failed its reference check - NOT deploying"; exit 1; }

echo "== rebuild the D1 catalogue =="
# These were unchecked, and this script runs without -e: build-d1.py crashed
# on a cp1252 byte, d1.sql was never written, wrangler said "Unable to read
# SQL text file" - and the run still reported SUCCESS, having deployed the
# site against a stale catalogue. Gate both.
python3 scripts/build-d1.py "$DB" canon.tsv d1.sql \
  || { echo "::error::building the D1 catalogue failed"; exit 1; }
[ -s d1.sql ] || { echo "::error::d1.sql is empty or missing"; exit 1; }
echo "   d1.sql: $(wc -l < d1.sql) lines, $(du -h d1.sql | cut -f1)"
npx --yes wrangler@4 d1 execute mlicanada-db --remote --file=d1.sql \
  || { echo "::error::applying the D1 catalogue failed"; exit 1; }

echo "== deploy =="
cp -r functions "$OUT/../functions" 2>/dev/null || true
cp scripts/_redirects "$OUT/_redirects"
# Edge-cache headers for the static assets. Without this every asset request
# revalidates against the origin (measured: REVALIDATED on three consecutive
# fetches of the same css), so a Function runs for every asset on every page
# view. See scripts/_headers for which paths and why HTML is left alone.
cp scripts/_headers "$OUT/_headers"
# Extra static files that are not part of the crawl (owner 2026-12-02: index-old.html = homepage backup for MLI staff).
cp -r static-extra/. "$OUT/" 2>/dev/null || true
# Files edited/added with the file manager: static ones the crawl cannot reach
# (an unlinked page or PDF) are copied in, and so are edited versions of the
# static-extra files (index.html, index_old.html, MLI_files/...) - edits win.
if [ -d edits ]; then
  (cd edits && find . -type f \( -iname "*.html" -o -iname "*.htm" -o -iname "*.pdf" -o -iname "*.jpg" -o -iname "*.jpeg" \
      -o -iname "*.png" -o -iname "*.gif" -o -iname "*.webp" -o -iname "*.svg" -o -iname "*.css" -o -iname "*.js" -o -iname "*.txt" \) \
      -not -path "./themes/*/templates/*") | sed "s|^\./||" | while IFS= read -r f; do
    if [ ! -e "$OUT/$f" ] || [ -e "static-extra/$f" ]; then
      mkdir -p "$OUT/$(dirname "$f")"; cp "edits/$f" "$OUT/$f"; echo "   edited file /$f"
    fi
  done
fi
npx --yes wrangler@4 pages deploy "$OUT" --project-name "$PROJECT" --branch main \
  || { echo "::error::pages deploy failed"; exit 1; }

echo "== verify the deployment =="
# A multi-page category, chosen from the database rather than hardcoded, so
# the page-1/page-2 seam is actually exercised. PER_PAGE is 12.
multi=$($MYSQL "$DB" -N -B -e "
  SELECT CONCAT('/', l.iso_code, '/', c.id_category, '-', cl.link_rewrite)
  FROM ps_category c
  JOIN ps_category_lang cl ON cl.id_category=c.id_category
  JOIN ps_lang l ON l.id_lang=cl.id_lang AND l.iso_code='en'
  JOIN (SELECT cp.id_category, COUNT(*) n FROM ps_category_product cp
        JOIN ps_product p ON p.id_product=cp.id_product AND p.active=1
        GROUP BY cp.id_category HAVING n > 12) x ON x.id_category=c.id_category
  WHERE c.active=1 AND c.id_category>1
  ORDER BY x.n DESC LIMIT 1" 2>/dev/null | head -1)
echo "   seam check will use: ${multi:-<NONE FOUND>}"
[ -n "${multi:-}" ] || { echo "::error::found no category with more than 12 products, so the page seam cannot be checked"; exit 1; }
bash scripts/verify-deployment.sh "$PROJECT" "$multi" "http://$HOST" \
  || { echo "::error::the deployment failed verification"; exit 1; }

echo "== verify what we just published =="
(cd "$OUT" && find . -name '*.html' | sed 's|^\./||') > deployed-files.txt
python3 - deployed-files.txt > pages-deployed.txt <<'PY'
import sys
out = set()
for line in open(sys.argv[1], encoding='utf-8'):
    f = line.strip()
    if not f:
        continue
    b = f[:-5]
    out.add('/' + b.rsplit('/', 1)[0] + '/' if b.endswith('/index') or b == 'index' else '/' + b)
print('\n'.join(sorted(out)))
PY
python3 scripts/verify-live-refs.py "$HOST" --via "$PROJECT.pages.dev" \
  --paths pages-deployed.txt --known scripts/known-broken.txt \
  --max-pages 700 --max-refs 1800 \
  || { echo "::error::the DEPLOYED site failed verification"; exit 1; }

echo "== republish complete and verified =="
