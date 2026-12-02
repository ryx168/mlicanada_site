<?php
// MLI file manager (owner 2026-12-02: "need all file, it have file manager before").
// Tiny File Manager 2.6 (GPL-3.0, github.com/prasathmani/tinyfilemanager) over the
// whole shop (/var/www/html), installed into the admin directory at every admin
// start by scripts/boot-extras.sh. NO separate password: it opens only for a
// member of staff who is signed in to this PrestaShop admin with the SuperAdmin
// profile. Edited files are saved privately (R2) by scripts/save-catalogue.sh.
define('_PS_ADMIN_DIR_', dirname(__DIR__));
require_once dirname(__DIR__, 2) . '/config/config.inc.php';

$ok = false;
try {
    $cookie = new Cookie('psAdmin', '', (int) Configuration::get('PS_COOKIE_LIFETIME_BO'));
    if (!empty($cookie->id_employee) && $cookie->isLoggedBack()) {
        $e = new Employee((int) $cookie->id_employee);
        $ok = Validate::isLoadedObject($e) && $e->active && (int) $e->id_profile === (int) _PS_ADMIN_PROFILE_;
    }
} catch (Throwable $t) {
    $ok = false;
}
if (!$ok) {
    header('Content-Type: text/html; charset=utf-8');
    http_response_code(403);
    echo '<p style="font:16px sans-serif;margin:40px">Please <a href="../index.php">sign in to the MLI admin</a> first'
       . ' (SuperAdmin only), then open Files again.</p>';
    exit;
}
// config.php next to this file turns off the file manager's own login and sets the root.
require __DIR__ . '/tinyfilemanager.php';
