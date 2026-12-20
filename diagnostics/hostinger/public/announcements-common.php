<?php
declare(strict_types=1);
require_once __DIR__ . '/common.php';

function nd_ann_directory(): string {
    $config = getenv('NEARBYDROP_DIAGNOSTICS_CONFIG');
    return $config ? dirname($config) : dirname(__DIR__);
}

function nd_ann_load(): array {
    $path = nd_ann_directory() . '/nearbydrop-announcements.json';
    if (!is_file($path)) return ['revision'=>0, 'messages'=>[]];
    $data = json_decode((string)file_get_contents($path), true, 32, JSON_THROW_ON_ERROR);
    if (!is_array($data) || !isset($data['revision'], $data['messages']) || !is_array($data['messages'])) throw new RuntimeException('Invalid announcement store.');
    return $data;
}

function nd_ann_link(?string $link): ?string {
    if ($link === null || trim($link) === '') return null;
    if (strlen($link)>2048) throw new InvalidArgumentException('The link is too long.');
    $parts = parse_url($link);
    $host=$parts['host']??''; $path=$parts['path']??'';
    $valid = ($host==='github.com' && ($path==='/arslanbasharat-o-o/NearByDrop' || str_starts_with($path,'/arslanbasharat-o-o/NearByDrop/')))
        || ($host==='arslanbasharat-o-o.github.io' && ($path==='/NearByDrop' || str_starts_with($path,'/NearByDrop/')));
    if (($parts['scheme']??'')!=='https' || isset($parts['user'],$parts['pass']) || isset($parts['user']) || isset($parts['port']) || !$valid) {
        throw new InvalidArgumentException('Use an HTTPS link to the official Nearby Drop website or repository.');
    }
    return $link;
}

function nd_ann_time(string $value): int {
    $date=DateTimeImmutable::createFromFormat('!Y-m-d\TH:i', $value, new DateTimeZone('UTC'));
    if (!$date || $date->format('Y-m-d\TH:i')!==$value) throw new InvalidArgumentException('Use a valid UTC publication and expiry date.');
    return $date->getTimestamp();
}

function nd_ann_validate(array $input): array {
    $id=(string)($input['id']??'');
    if (!preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/iD',$id)) throw new InvalidArgumentException('Invalid announcement ID.');
    $title=trim((string)($input['title']??'')); $body=trim((string)($input['body']??''));
    if ($title==='' || strlen($title)>120 || $body==='' || strlen($body)>4000 || !preg_match('//u',$title.$body)) throw new InvalidArgumentException('Use a title of 1–120 bytes and a message of 1–4,000 bytes.');
    $kind=(string)($input['kind']??'announcement');
    if (!in_array($kind,['announcement','release','tip','service'],true)) throw new InvalidArgumentException('Choose a message category.');
    $language=(string)($input['language']??'all');
    if ($language!=='all' && !preg_match('/^[a-z]{2}(?:-[A-Z]{2})?$/D',$language)) throw new InvalidArgumentException('Use all or a language code such as en or ur.');
    $minimum=trim((string)($input['minimumVersion']??'')); $maximum=trim((string)($input['maximumVersion']??''));
    foreach ([$minimum,$maximum] as $version) if ($version!=='' && !preg_match('/^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$/D',$version)) throw new InvalidArgumentException('Use a version such as 2.7.0, or leave it empty.');
    if ($minimum!=='' && $maximum!=='' && version_compare($minimum,$maximum,'>')) throw new InvalidArgumentException('Minimum version must not exceed maximum version.');
    $published=nd_ann_time((string)($input['publishedAt']??'')); $expires=nd_ann_time((string)($input['expiresAt']??''));
    if ($expires<=$published || $expires-$published>90*86400) throw new InvalidArgumentException('Expiry must be after publication and within 90 days.');
    return ['id'=>$id,'title'=>$title,'body'=>$body,'kind'=>$kind,'language'=>$language,
        'minimumVersion'=>$minimum?:null,'maximumVersion'=>$maximum?:null,'publishedAt'=>$published,'expiresAt'=>$expires,
        'link'=>nd_ann_link(isset($input['link'])?(string)$input['link']:null)];
}

function nd_ann_uuid(): string {
    $bytes=random_bytes(16); $bytes[6]=chr((ord($bytes[6])&15)|64); $bytes[8]=chr((ord($bytes[8])&63)|128);
    $hex=bin2hex($bytes);
    return substr($hex,0,8).'-'.substr($hex,8,4).'-'.substr($hex,12,4).'-'.substr($hex,16,4).'-'.substr($hex,20);
}

function nd_ann_save(array $message, string $status, int $revision): void {
    if (!in_array($status,['draft','published','withdrawn'],true)) throw new InvalidArgumentException('Invalid publication status.');
    $directory=nd_ann_directory(); $lock=fopen($directory.'/nearbydrop-announcements.lock','c');
    if (!$lock || !flock($lock,LOCK_EX)) throw new RuntimeException('Could not lock the announcement store.');
    chmod($directory.'/nearbydrop-announcements.lock',0600);
    $temporary=null;
    try {
        $store=nd_ann_load();
        if ($store['revision']!==$revision) throw new RuntimeException('Another edit was saved. Reload before saving your changes.');
        $found=false;
        foreach ($store['messages'] as &$existing) if ($existing['id']===$message['id']) { $existing=$message+['status'=>$status];$found=true;break; }
        unset($existing);
        if (!$found) {
            if (count($store['messages'])>=100) throw new RuntimeException('The store supports 100 announcements. Archive older records before adding more.');
            $store['messages'][]=$message+['status'=>$status];
        }
        // Bound every published message, including scheduled ones, before committing.
        $published=array_values(array_map(function(array $entry): array { unset($entry['status']); return $entry; },
            array_filter($store['messages'],fn(array $entry): bool => $entry['status']==='published')));
        if (strlen(json_encode(['schema'=>1,'messages'=>$published],JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR))>128000) throw new RuntimeException('Published and scheduled messages exceed the feed limit. Withdraw older messages first.');
        $store['revision']++;
        $temporary=$directory.'/nearbydrop-announcements.'.bin2hex(random_bytes(8)).'.tmp';
        $mask=umask(0077);
        try { $written=file_put_contents($temporary,json_encode($store,JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR),LOCK_EX); }
        finally { umask($mask); }
        if ($written===false || !chmod($temporary,0600) || !rename($temporary,$directory.'/nearbydrop-announcements.json')) throw new RuntimeException('Could not save the announcement.');
    } finally {
        if ($temporary!==null && is_file($temporary)) unlink($temporary);
        flock($lock,LOCK_UN); fclose($lock);
    }
}

function nd_ann_feed(array $store, string $key, int $now): array {
    if (strlen($key)!==SODIUM_CRYPTO_SIGN_SECRETKEYBYTES) throw new RuntimeException('Publisher signing key is not configured.');
    $messages=[];
    foreach ($store['messages'] as $message) {
        if (($message['status']??'')!=='published' || $message['publishedAt']>$now || $message['expiresAt']<=$now) continue;
        unset($message['status']); $messages[]=$message;
    }
    $payload=json_encode(['schema'=>1,'messages'=>$messages],JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR);
    if (strlen($payload)>128000) throw new RuntimeException('Published feed is too large. Withdraw older messages.');
    return ['payload'=>base64_encode($payload),'signature'=>base64_encode(sodium_crypto_sign_detached($payload,$key))];
}
