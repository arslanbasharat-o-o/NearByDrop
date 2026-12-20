<?php
declare(strict_types=1);
require __DIR__.'/../public/announcements-common.php';
function check(bool $value,string $message):void { if(!$value)throw new RuntimeException($message); }
function rejects(callable $test,string $message):void { try{$test();}catch(Throwable){return;}throw new RuntimeException($message); }
$directory=$argv[1]??throw new RuntimeException('Use an isolated test directory.');
putenv('NEARBYDROP_DIAGNOSTICS_CONFIG='.$directory.'/config.php');
$now=time();
$input=['id'=>nd_ann_uuid(),'title'=>'A message from the maintainer','body'=>"<script>alert('no')</script>\nPlain text only",'kind'=>'announcement','language'=>'all',
    'minimumVersion'=>'2.7.0','maximumVersion'=>'','publishedAt'=>gmdate('Y-m-d\TH:i',$now-120),'expiresAt'=>gmdate('Y-m-d\TH:i',$now+3600),
    'link'=>'https://github.com/arslanbasharat-o-o/NearByDrop/releases'];
$message=nd_ann_validate($input);
check($message['body']===$input['body'],'Validation must preserve plain text, not execute or interpret it.');
foreach (['javascript:alert(1)','https://github.com.evil.invalid/arslanbasharat-o-o/NearByDrop','https://github.com/arslanbasharat-o-o/NearByDrop-evil','https://user@github.com/arslanbasharat-o-o/NearByDrop','https://github.com:443/arslanbasharat-o-o/NearByDrop'] as $link) {
    rejects(fn()=>nd_ann_link($link),'Unsafe link accepted: '.$link);
}
rejects(fn()=>nd_ann_validate(array_replace($input,['title'=>''])),'Empty title accepted.');
rejects(fn()=>nd_ann_validate(array_replace($input,['publishedAt'=>'2026-02-30T12:00'])),'Invalid date accepted.');
rejects(fn()=>nd_ann_validate(array_replace($input,['minimumVersion'=>'3.0.0','maximumVersion'=>'2.7.0'])),'Invalid version range accepted.');
$keypair=sodium_crypto_sign_keypair();$secret=sodium_crypto_sign_secretkey($keypair);$public=sodium_crypto_sign_publickey($keypair);
check(nd_ann_load()['revision']===0,'Test store is not empty.');
nd_ann_save($message,'draft',0);
check(nd_ann_load()['revision']===1,'Draft not persisted.');
$draft=nd_ann_feed(nd_ann_load(),$secret,$now);
check(json_decode(base64_decode($draft['payload']),true)['messages']===[],'Draft leaked to public feed.');
rejects(fn()=>nd_ann_save($message,'published',0),'Stale revision overwrote a draft.');
nd_ann_save($message,'published',1);
$feed=nd_ann_feed(nd_ann_load(),$secret,$now);
check(sodium_crypto_sign_verify_detached(base64_decode($feed['signature']),base64_decode($feed['payload']),$public),'Publisher signature did not verify.');
check(count(json_decode(base64_decode($feed['payload']),true)['messages'])===1,'Published message missing.');
check(json_decode(base64_decode($feed['payload']),true)['messages'][0]['minimumVersion']==='2.7.0','Targeting changed.');
file_put_contents($directory.'/interop-feed.json',json_encode($feed));
file_put_contents($directory.'/interop-public.txt',base64_encode($public));
check(json_decode(base64_decode(nd_ann_feed(nd_ann_load(),$secret,$now+7200)['payload']),true)['messages']===[],'Expired message was published.');
check(json_decode(base64_decode(nd_ann_feed(nd_ann_load(),$secret,$now-3600)['payload']),true)['messages']===[],'Scheduled message was published early.');
nd_ann_save($message,'withdrawn',2);
check(json_decode(base64_decode(nd_ann_feed(nd_ann_load(),$secret,$now)['payload']),true)['messages']===[],'Withdrawn message leaked.');
check((fileperms($directory.'/nearbydrop-announcements.json')&0777)===0600,'Private message store permissions changed.');
file_put_contents($directory.'/nearbydrop-announcement.key',base64_encode($secret));chmod($directory.'/nearbydrop-announcement.key',0600);
// Refuse oversized future feeds atomically, without replacing a valid store.
$storePath=$directory.'/nearbydrop-announcements.json';$original=file_get_contents($storePath);
$bounded=false;
try {
    for ($index=0;$index<40;$index++) {
        $entry=$message;$entry['id']=nd_ann_uuid();$entry['body']=str_repeat('x',4000);
        $before=nd_ann_load();
        try { nd_ann_save($entry,'published',$before['revision']); }
        catch (RuntimeException $failure) {
            check(str_contains($failure->getMessage(),'feed limit'),'Unexpected publication capacity failure.');
            check(nd_ann_load()['revision']===$before['revision'],'Oversized publication modified the store.');
            $bounded=true;break;
        }
    }
    check($bounded,'Oversized publication was accepted.');
} finally { file_put_contents($storePath,$original,LOCK_EX);chmod($storePath,0600); }
echo "Announcements passed: validation, safe links, scheduling, expiry, drafts, withdrawal, revision conflicts and publisher interoperability fixture.\n";
