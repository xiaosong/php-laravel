<?php
/**
 * Minimal FastCGI responder client.
 *
 * php-fpm's -tt only validates the access.format *string*; the macros expand at
 * request time, so a bogus %{...}e name passes -tt and silently logs "-". This
 * sends a real request so the emitted access log line can be asserted.
 *
 * usage: php fastcgi-probe.php <host:port> <script-filename> [remote-addr]
 */

$addr = $argv[1] ?? '127.0.0.1:9000';
$script = $argv[2] ?? '/var/www/html/index.php';
$remoteAddr = $argv[3] ?? null;

const FCGI_BEGIN_REQUEST = 1;
const FCGI_PARAMS = 4;
const FCGI_STDIN = 5;
const FCGI_STDOUT = 6;
const FCGI_STDERR = 7;
const FCGI_END_REQUEST = 3;

function record(int $type, string $payload, int $reqId = 1): string
{
    return pack('CCnnCC', 1, $type, $reqId, strlen($payload), 0, 0) . $payload;
}

function nvpair(string $name, string $value): string
{
    $len = static function (int $n): string {
        return $n < 128 ? chr($n) : pack('N', $n | 0x80000000);
    };
    return $len(strlen($name)) . $len(strlen($value)) . $name . $value;
}

$sock = @stream_socket_client("tcp://$addr", $errno, $errstr, 5);
if (!$sock) {
    fwrite(STDERR, "connect failed: $errstr ($errno)\n");
    exit(1);
}
stream_set_timeout($sock, 10);

fwrite($sock, record(FCGI_BEGIN_REQUEST, pack('nCx5', 1, 0)));

$params = [
    'SCRIPT_FILENAME' => $script,
    'SCRIPT_NAME' => '/index.php',
    'REQUEST_URI' => '/index.php',
    'DOCUMENT_URI' => '/index.php',
    'DOCUMENT_ROOT' => dirname($script),
    'REQUEST_METHOD' => 'GET',
    'SERVER_PROTOCOL' => 'HTTP/1.1',
    'SERVER_SOFTWARE' => 'probe/1.0',
    'GATEWAY_INTERFACE' => 'FastCGI/1.0',
    'CONTENT_TYPE' => '',
    'CONTENT_LENGTH' => '0',
    'QUERY_STRING' => '',
];
if ($remoteAddr !== null) {
    $params['REMOTE_ADDR'] = $remoteAddr;
}

$buf = '';
foreach ($params as $k => $v) {
    $buf .= nvpair($k, $v);
}
// PARAMS must be chunked to fit the 16-bit record length.
foreach (str_split($buf, 65535) as $chunk) {
    fwrite($sock, record(FCGI_PARAMS, $chunk));
}
fwrite($sock, record(FCGI_PARAMS, ''));
fwrite($sock, record(FCGI_STDIN, ''));

$stdout = '';
$stderr = '';
$pending = '';
$done = false;
while (!$done) {
    $chunk = fread($sock, 8192);
    if ($chunk === false || $chunk === '') {
        $meta = stream_get_meta_data($sock);
        if (!empty($meta['timed_out'])) {
            fwrite(STDERR, "timed out waiting for END_REQUEST\n");
            exit(1);
        }
        break;
    }
    $pending .= $chunk;
    while (strlen($pending) >= 8) {
        $h = unpack('Cversion/Ctype/nreqId/nlen/Cpad/Creserved', substr($pending, 0, 8));
        $total = 8 + $h['len'] + $h['pad'];
        if (strlen($pending) < $total) {
            break;
        }
        $body = substr($pending, 8, $h['len']);
        $pending = substr($pending, $total);
        if ($h['type'] === FCGI_STDOUT) {
            $stdout .= $body;
        } elseif ($h['type'] === FCGI_STDERR) {
            $stderr .= $body;
        } elseif ($h['type'] === FCGI_END_REQUEST) {
            $done = true;
        }
    }
}
fclose($sock);

if ($stderr !== '') {
    fwrite(STDERR, "fpm stderr: $stderr\n");
}
echo $stdout;