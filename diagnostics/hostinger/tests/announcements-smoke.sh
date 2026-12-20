#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
scratch="$(mktemp -d)"
server=""
cleanup() { if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi; rm -rf "$scratch"; }
trap cleanup EXIT
mkdir -p "$scratch/sessions"
php "$root/diagnostics/hostinger/tests/announcements.php" "$scratch"
port="$(php -r '$s=stream_socket_server("tcp://127.0.0.1:0"); echo substr(strrchr(stream_socket_get_name($s,false),":"),1);fclose($s);')"
NEARBYDROP_DIAGNOSTICS_CONFIG="$scratch/config.php" php -d "session.save_path=$scratch/sessions" -S "127.0.0.1:$port" -t "$root/diagnostics/hostinger/public" > "$scratch/server.log" 2>&1 &
server=$!
base="http://127.0.0.1:$port"
for _ in {1..40}; do if curl -s "$base/announcements.php" -o "$scratch/feed.json"; then break; fi; sleep 0.1; done
[[ "$(curl -s -o /dev/null -w '%{http_code}' "$base/announcements-admin.php")" == 401 ]]
session="$(php -r 'session_save_path($argv[1]);session_start();$id=session_id();$_SESSION["nd_authenticated"]=true;session_write_close();echo $id;' "$scratch/sessions")"
existing="$(php -r '$s=json_decode(file_get_contents($argv[1]),true);echo $s["messages"][0]["id"];' "$scratch/nearbydrop-announcements.json")"
curl -fsS -H "Cookie: PHPSESSID=$session" "$base/announcements-admin.php?edit=$existing" -o "$scratch/admin.html"
python3 - "$scratch" <<'PY'
import pathlib,re,sys
p=pathlib.Path(sys.argv[1]);s=(p/'admin.html').read_text()
for key in ['csrf','id','revision']:
 (p/(key+'.txt')).write_text(re.search(r'name="'+key+r'" value="([^"]*)"',s)[1])
assert '&lt;script&gt;' in s and '<script>' not in s
PY
id="$(cat "$scratch/id.txt")"
revision="$(cat "$scratch/revision.txt")"
csrf="$(cat "$scratch/csrf.txt")"
published="$(php -r 'echo gmdate("Y-m-d\\TH:i",time()-120);')"
expires="$(php -r 'echo gmdate("Y-m-d\\TH:i",time()+3600);')"
curl -fsS -H "Cookie: PHPSESSID=$session" --data-urlencode "id=$id" --data-urlencode "revision=$revision" --data-urlencode "title=HTTP smoke" --data-urlencode 'body=Only a local test' --data-urlencode 'kind=announcement' --data-urlencode 'language=all' --data-urlencode "publishedAt=$published" --data-urlencode "expiresAt=$expires" --data-urlencode 'action=publish' "$base/announcements-admin.php" -o "$scratch/rejected.html"
grep -q 'form expired' "$scratch/rejected.html"
curl -fsS -H "Cookie: PHPSESSID=$session" --data-urlencode "csrf=$csrf" --data-urlencode "id=$id" --data-urlencode "revision=$revision" --data-urlencode "title=HTTP smoke" --data-urlencode 'body=Only a local test' --data-urlencode 'kind=announcement' --data-urlencode 'language=all' --data-urlencode "publishedAt=$published" --data-urlencode "expiresAt=$expires" --data-urlencode 'action=preview' "$base/announcements-admin.php" -o "$scratch/preview.html"
grep -q 'Nothing has been published' "$scratch/preview.html"
curl -fsS -H "Cookie: PHPSESSID=$session" --data-urlencode "csrf=$csrf" --data-urlencode "id=$id" --data-urlencode "revision=$revision" --data-urlencode "title=HTTP smoke" --data-urlencode 'body=Only a local test' --data-urlencode 'kind=announcement' --data-urlencode 'language=all' --data-urlencode "publishedAt=$published" --data-urlencode "expiresAt=$expires" --data-urlencode 'action=publish' "$base/announcements-admin.php" -o "$scratch/published.html"
grep -q 'Eligible apps discover' "$scratch/published.html"
curl -fsS "$base/announcements.php" -o "$scratch/feed.json"
php -r '$v=json_decode(file_get_contents($argv[1]),true);$p=json_decode(base64_decode($v["payload"]),true);if(count($p["messages"])!==1||$p["messages"][0]["title"]!=="HTTP smoke")exit(1);' "$scratch/feed.json"
echo 'Announcement HTTP flow passed: authentication, CSRF, preview isolation and publication.'
