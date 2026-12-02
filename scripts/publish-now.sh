#!/bin/bash
# "Publish now" (owner 2026-12-02): put the CURRENT catalogue live on
# mlicanada.com while the admin session stays open.
#
# Run by admin.yml's hold loop when the launcher dispatches publish-now.yml.
# 1. save the catalogue (+ files uploaded so far) back to the repo,
# 2. run republish.sh - which points the shop at mlicanada.com for the crawl,
#    so the admin is unavailable for those few minutes,
# 3. point the shop back at this session's tunnel and clear the cache, so the
#    admin works again with the same address.
set -uo pipefail
MYSQL="mysql -h 127.0.0.1 -u root -pshoproot"
DB=jinwu_shop

echo "== publish now: $(date -u +%H:%M:%SZ) =="
# Remember the tunnel host the session runs on (set by "Point the shop at the tunnel").
PSHOST=$($MYSQL "$DB" -N -B -e "SELECT domain FROM ps_shop_url LIMIT 1")
echo "   session host: $PSHOST"

bash scripts/save-catalogue.sh "admin session: catalogue saved by Publish now" || echo "::warning::save failed - publishing anyway"

bash scripts/republish.sh http://localhost:8080
RC=$?

echo "== back to the session address =="
$MYSQL "$DB" -e "
  UPDATE ps_shop_url SET domain='$PSHOST', domain_ssl='$PSHOST', physical_uri='/';
  UPDATE ps_configuration SET value='$PSHOST' WHERE name IN ('PS_SHOP_DOMAIN','PS_SHOP_DOMAIN_SSL');
  UPDATE ps_configuration SET value='1' WHERE name IN ('PS_SSL_ENABLED','PS_SSL_ENABLED_EVERYWHERE','PS_SHOP_ENABLE');"
docker exec ps sh -c 'rm -rf /var/www/html/var/cache/*' || true
# republish.sh leaves export/ and work files in the workspace; the final save
# only adds db/ and uploads/, so they are never committed.
echo "== publish now finished: rc=$RC (0 = live on mlicanada.com in a few minutes) =="
exit 0
