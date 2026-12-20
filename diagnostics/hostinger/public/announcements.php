<?php
declare(strict_types=1);
require __DIR__.'/announcements-common.php';
header('X-Content-Type-Options: nosniff');
if ($_SERVER['REQUEST_METHOD']!=='GET') nd_json(405,['error'=>'method_not_allowed']);
try {
    $path=nd_ann_directory().'/nearbydrop-announcement.key';
    if (!is_file($path) || !function_exists('sodium_crypto_sign_detached')) nd_json(503,['error'=>'publisher_not_configured']);
    $key=base64_decode(trim((string)file_get_contents($path)),true);
    if ($key===false) throw new RuntimeException('Invalid key.');
    nd_json(200,nd_ann_feed(nd_ann_load(),$key,time()));
} catch (Throwable) { nd_json(503,['error'=>'announcements_unavailable']); }
