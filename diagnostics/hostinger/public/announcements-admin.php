<?php
declare(strict_types=1);
require __DIR__.'/announcements-common.php';
nd_require_authentication();
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');
header("Content-Security-Policy: default-src 'none'; style-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
$_SESSION['nd_ann_csrf']??=bin2hex(random_bytes(32));
$error='';$notice='';$store=nd_ann_load();$editing=null;
foreach ($store['messages'] as $message) if ($message['id']===($_GET['edit']??'')) $editing=$message;
$form=$editing??['id'=>nd_ann_uuid(),'title'=>'','body'=>'','kind'=>'announcement','language'=>'all','minimumVersion'=>'','maximumVersion'=>'','publishedAt'=>time(),'expiresAt'=>time()+30*86400,'link'=>''];
$dateInput=fn(int $time):string=>gmdate('Y-m-d\TH:i',$time);
$preview=null;
if ($_SERVER['REQUEST_METHOD']==='POST') {
    try {
        if (!hash_equals($_SESSION['nd_ann_csrf'],(string)($_POST['csrf']??''))) throw new RuntimeException('This form expired. Reload and try again.');
        $message=nd_ann_validate($_POST);
        $action=(string)($_POST['action']??'preview');
        if ($action==='preview') { $preview=$message; $notice='Preview only. Nothing has been published.'; }
        else {
            $status=match($action){'draft'=>'draft','publish'=>'published','withdraw'=>'withdrawn',default=>throw new InvalidArgumentException('Choose a publication action.')};
            if ($status==='published' && (!is_file(nd_ann_directory().'/nearbydrop-announcement.key') || strlen((string)base64_decode(trim((string)file_get_contents(nd_ann_directory().'/nearbydrop-announcement.key')),true))!==SODIUM_CRYPTO_SIGN_SECRETKEYBYTES)) throw new RuntimeException('Configure the publisher signing key before publishing.');
            $revision=filter_var($_POST['revision']??null,FILTER_VALIDATE_INT);
            if ($revision===false) throw new InvalidArgumentException('Reload the form before saving.');
            nd_ann_save($message,$status,$revision);
            $store=nd_ann_load();$notice=match($status){'published'=>'Published. Eligible apps discover the message when they next check.','withdrawn'=>'Withdrawn from future feed checks. Previously shown alerts cannot be recalled.',default=>'Draft saved.'};
        }
        $form=$message;
    } catch (Throwable $failure) { $error=$failure->getMessage(); }
}
?><!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex,nofollow"><title>Announcements · Nearby Drop</title><link rel="stylesheet" href="/dashboard.css"></head><body>
<div class="announcement-shell"><header><a class="brand" href="/">Nearby Drop <span>Diagnostics</span></a><nav><a href="/">Reports</a><a href="/announcements-admin.php" aria-current="page">Announcements</a></nav></header>
<main><div class="page-header"><div><h1>Announcements</h1><p class="muted">Write a message from you to Nearby Drop users. Preview before publishing.</p></div></div>
<?php if($error):?><p class="notice error" role="alert"><?=nd_h($error)?></p><?php endif;?><?php if($notice):?><p class="notice" role="status"><?=nd_h($notice)?></p><?php endif;?>
<section class="panel"><h2>Compose</h2><form class="announcement-compose" method="post" action="/announcements-admin.php">
<input type="hidden" name="csrf" value="<?=nd_h($_SESSION['nd_ann_csrf'])?>"><input type="hidden" name="revision" value="<?=nd_h($store['revision'])?>"><input type="hidden" name="id" value="<?=nd_h($form['id'])?>">
<label for="title">Title</label><input id="title" name="title" maxlength="120" required value="<?=nd_h($form['title'])?>">
<label for="body">Message</label><textarea id="body" name="body" maxlength="4000" rows="6" required><?=nd_h($form['body'])?></textarea>
<label for="kind">Category</label><select id="kind" name="kind"><?php foreach(['announcement','release','tip','service'] as $kind):?><option <?=$form['kind']===$kind?'selected':''?> value="<?=$kind?>"><?=ucfirst($kind)?></option><?php endforeach;?></select>
<label for="language">Language (all, en, ur…)</label><input id="language" name="language" maxlength="5" value="<?=nd_h($form['language'])?>" required>
<label for="minimumVersion">Minimum app version (optional)</label><input id="minimumVersion" name="minimumVersion" value="<?=nd_h($form['minimumVersion']??'')?>" placeholder="2.7.0">
<label for="maximumVersion">Maximum app version (optional)</label><input id="maximumVersion" name="maximumVersion" value="<?=nd_h($form['maximumVersion']??'')?>" placeholder="2.7.0">
<label for="publishedAt">Publish at (UTC)</label><input type="datetime-local" id="publishedAt" name="publishedAt" required value="<?=nd_h($dateInput($form['publishedAt']))?>">
<label for="expiresAt">Expires at (UTC, within 90 days)</label><input type="datetime-local" id="expiresAt" name="expiresAt" required value="<?=nd_h($dateInput($form['expiresAt']))?>">
<label for="link">Official website or repository link (optional)</label><input type="url" id="link" name="link" value="<?=nd_h($form['link']??'')?>">
<div class="actions"><button name="action" value="preview">Preview</button><button name="action" value="draft">Save draft</button><button name="action" value="publish">Publish / schedule</button><button name="action" value="withdraw">Withdraw</button></div>
</form></section>
<?php if($preview):?><section class="panel"><p>App inbox preview</p><h2><?=nd_h($preview['title'])?></h2><p class="announcement-body"><?=nl2br(nd_h($preview['body']))?></p><?php if($preview['link']):?><p><?=nd_h($preview['link'])?></p><?php endif;?></section><?php endif;?>
<section class="panel"><h2>Saved messages</h2><p>These are publication states, not delivery or read receipts. Alerts need user permission. Edits keep the same ID and do not repeat an alert.</p><a href="/announcements-admin.php">New message</a><ul><?php foreach(array_reverse($store['messages']) as $message):?><li><a href="?edit=<?=nd_h($message['id'])?>"><?=nd_h($message['title'])?></a> · <?=nd_h($message['status'])?> · <?=nd_h(gmdate('Y-m-d H:i',$message['publishedAt']))?> UTC</li><?php endforeach;?></ul></section></main></div></body></html>
