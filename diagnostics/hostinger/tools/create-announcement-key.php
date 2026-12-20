<?php
declare(strict_types=1);
// Run once outside public_html. Deploy the private file separately; commit only the public key.
if (PHP_SAPI!=='cli' || $argc!==2) { fwrite(STDERR,"Usage: php create-announcement-key.php /private/site-directory\n"); exit(1); }
$directory=realpath($argv[1]);
if ($directory===false || !is_dir($directory) || preg_match('~/(?:public_html|public)(?:/|$)~',$directory)) {
    fwrite(STDERR,"Choose an existing directory outside the public web root.\n");exit(1);
}
if (!function_exists('sodium_crypto_sign_keypair')) { fwrite(STDERR,"PHP Sodium is required.\n");exit(1); }
$keypair=sodium_crypto_sign_keypair(); $path=$directory.'/nearbydrop-announcement.key';
$mask=umask(0077);try{$handle=fopen($path,'x');}finally{umask($mask);}
if (!$handle) { fwrite(STDERR,"The key already exists or cannot be created. It was not replaced.\n");exit(1); }
try {
    $data=base64_encode(sodium_crypto_sign_secretkey($keypair))."\n";
    if (fwrite($handle,$data)!==strlen($data) || !chmod($path,0600)) throw new RuntimeException('Could not save the key.');
} finally { fclose($handle); }
echo 'AnnouncementPublicKey: '.base64_encode(sodium_crypto_sign_publickey($keypair))."\n";
echo "Private publisher key saved outside the web root. Keep it out of Git.\n";
