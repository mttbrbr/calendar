<?php
// Test-only credentials. The compose service binds exclusively to loopback.
if (getenv('CALENDAR_TEST_LAB') !== '1') {
    throw new RuntimeException('This initializer is exclusively for the test lab.');
}
$root = '/var/www/baikal';
$state = '/var/lib/calendar-test';
if (!is_dir($state)) mkdir($state, 0770, true);
if (!is_dir("$root/config")) mkdir("$root/config", 0770, true);
$config = <<<YAML
system:
  configured_version: '0.13.0'
  timezone: Europe/Rome
  card_enabled: false
  cal_enabled: true
  dav_auth_type: Digest
  admin_passwordhash: 'test-lab-admin-disabled'
  auth_realm: BaikalDAV
  base_uri: ''
  invite_from: ''
database:
  backend: sqlite
  sqlite_file: /var/lib/calendar-test/db.sqlite
  mysql_host: ''
  mysql_dbname: ''
  mysql_username: ''
  mysql_password: ''
YAML;
file_put_contents("$root/config/baikal.yaml", $config);
if (file_exists("$state/db.sqlite")) exit(0);
$db = new PDO("sqlite:$state/db.sqlite");
$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
$db->exec(file_get_contents("$root/Core/Resources/Db/SQLite/db.sql"));
foreach (['calendar-test', 'second-device'] as $username) {
    $stmt = $db->prepare('INSERT INTO users (username,digesta1) VALUES (?,?)');
    $stmt->execute([$username, md5("$username:BaikalDAV:local-test-only")]);
    foreach (["principals/$username", "principals/$username/calendar-proxy-read", "principals/$username/calendar-proxy-write"] as $principal) {
        $stmt = $db->prepare('INSERT INTO principals(uri,email,displayname) VALUES(?,?,?)');
        $stmt->execute([$principal, "$username@example.test", $username]);
    }
    foreach (['events' => 'VEVENT', 'tasks' => 'VTODO', 'mixed' => 'VEVENT,VTODO'] as $uri => $components) {
        $stmt = $db->prepare('INSERT INTO calendars(components) VALUES(?)');
        $stmt->execute([$components]);
        $id = $db->lastInsertId();
        $stmt = $db->prepare('INSERT INTO calendarinstances(calendarid,principaluri,uri,displayname,access,transparent) VALUES(?,?,?,?,1,0)');
        $stmt->execute([$id, "principals/$username", $uri, ucfirst($uri)]);
    }
}
