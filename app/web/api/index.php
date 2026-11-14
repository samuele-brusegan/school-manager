<?php
// API read-only verso ClasseViva. Login = login ClasseViva: le credenziali
// del lettore vengono inoltrate a web.spaggiari.eu e NON salvate; il server
// conserva solo il token di sessione CVV in /tmp (fuori dal web root).
// Nessuna copia dei dati: ogni richiesta interroga ClasseViva dal vivo.
//
// Flusso:
//   POST /api/?action=login   {"uid":"CODICE_UTENTE","pass":"PASSWORD"}
//                             -> {"token":"...","student":"..."}
//   GET  /api/?section=agenda&from=YYYYMMDD&to=YYYYMMDD
//        Authorization: Bearer <token>
//   POST /api/?action=logout  (revoca la sessione)
//
// Sezioni: agenda, lessons, grades, attendance, notes, noticeboard,
//          noticeboard_item, attachment, attachment_content,
//          didactics, schoolbooks, documents
//
// NOTA noticeboard_item / attachment*: ClasseViva segna la comunicazione
// come letta quando se ne legge il corpo o un allegato (effetto upstream
// non disattivabile). Le risposte lo dichiarano in "sideEffects".

declare(strict_types=1);

require __DIR__ . '/PdfText.php';

const CVV_BASE = 'https://web.spaggiari.eu/rest/';
const CVV_HEADERS = [
    'User-Agent: CVVS/std/4.1.7 Android/10',
    'Z-Dev-ApiKey: Tg1NWEwNGIgIC0K',
    'Content-Type: application/json',
];
const API_SESSIONS = '/tmp/cvv_api_sessions.json';
const SESSION_TTL = 30 * 24 * 3600; // fallback se CVV non dichiara scadenza

function respond(int $status, $body): void {
    http_response_code($status);
    header('Content-Type: application/json; charset=utf-8');
    echo is_string($body) ? $body : json_encode($body);
    exit;
}

function cvvRequest(string $method, string $path, ?string $token, ?string $body = null): array {
    $ch = curl_init(CVV_BASE . $path);
    $headers = CVV_HEADERS;
    if ($token !== null) $headers[] = 'Z-Auth-Token: ' . $token;
    curl_setopt_array($ch, [
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_CUSTOMREQUEST => $method,
        CURLOPT_HTTPHEADER => $headers,
        CURLOPT_TIMEOUT => 20,
    ]);
    // ClasseViva esige Content-Length: 0 sulle POST senza payload (senza -> 411).
    if ($method === 'POST') {
        curl_setopt($ch, CURLOPT_POSTFIELDS, $body ?? '');
    }
    $resp = curl_exec($ch);
    $status = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
    curl_close($ch);
    if ($resp === false) respond(502, ['error' => 'classeviva unreachable']);
    return [$status, (string) $resp];
}

/** Come cvvRequest ma restituisce anche gli header e segue i redirect (download CDN). */
function cvvRequestRaw(string $method, string $path, ?string $token): array {
    $ch = curl_init(CVV_BASE . $path);
    $headers = CVV_HEADERS;
    if ($token !== null) $headers[] = 'Z-Auth-Token: ' . $token;
    $respHeaders = [];
    curl_setopt_array($ch, [
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_CUSTOMREQUEST => $method,
        CURLOPT_HTTPHEADER => $headers,
        CURLOPT_TIMEOUT => 30,
        CURLOPT_FOLLOWLOCATION => true,
        CURLOPT_MAXREDIRS => 3,
        CURLOPT_HEADERFUNCTION => function ($ch, $line) use (&$respHeaders) {
            // conserva solo gli header dell'ultima risposta (dopo redirect)
            if (preg_match('/^HTTP\//', $line)) $respHeaders = [];
            if (($p = strpos($line, ':')) !== false) {
                $respHeaders[strtolower(trim(substr($line, 0, $p)))] = trim(substr($line, $p + 1));
            }
            return strlen($line);
        },
    ]);
    $resp = curl_exec($ch);
    $status = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
    $contentType = (string) curl_getinfo($ch, CURLINFO_CONTENT_TYPE);
    curl_close($ch);
    if ($resp === false) respond(502, ['error' => 'classeviva unreachable']);
    return [$status, (string) $resp, $contentType, $respHeaders];
}

function loadSessions(): array {
    if (!is_file(API_SESSIONS)) return [];
    $s = json_decode((string) file_get_contents(API_SESSIONS), true);
    return is_array($s) ? $s : [];
}

function saveSessions(array $sessions): void {
    file_put_contents(API_SESSIONS, json_encode($sessions), LOCK_EX);
}

function bearerToken(): string {
    $auth = $_SERVER['HTTP_AUTHORIZATION'] ?? '';
    if (preg_match('/^Bearer\s+(.+)$/i', $auth, $m)) return trim($m[1]);
    return (string) ($_GET['key'] ?? '');
}

$action = $_GET['action'] ?? '';

// ---------- login: credenziali ClasseViva -> token di sessione API ----------
if ($action === 'login') {
    $in = json_decode((string) file_get_contents('php://input'), true) ?? [];
    $uid  = (string) ($in['uid']  ?? $_POST['uid']  ?? '');
    $pass = (string) ($in['pass'] ?? $_POST['pass'] ?? '');
    if ($uid === '' || $pass === '') respond(400, ['error' => 'uid and pass required']);

    [$status, $resp] = cvvRequest('POST', 'v1/auth/login', null, json_encode([
        'ident' => null, 'uid' => $uid, 'pass' => $pass,
    ]));
    $data = json_decode($resp, true);
    $cvvToken = $data['token'] ?? null;
    $student = preg_replace('/\D/', '', (string) ($data['ident'] ?? ''));
    if (!($status >= 200 && $status < 300 && $cvvToken && $student)) {
        // propaga l'errore di ClasseViva (422 credenziali errate, ecc.)
        respond($status ?: 502, $resp);
    }

    $token = bin2hex(random_bytes(24));
    $sessions = array_filter(loadSessions(), fn($s) => ($s['expires'] ?? 0) > time());
    $expires = strtotime((string) ($data['expire'] ?? '')) ?: time() + SESSION_TTL;
    $sessions[$token] = [
        'cvv_token' => $cvvToken,
        'student'   => $student,
        'expires'   => $expires,
    ];
    saveSessions($sessions);
    respond(200, ['token' => $token, 'student' => $student, 'expires' => $expires]);
}

// ---------- autenticazione ----------
$provided = bearerToken();
$sessions = loadSessions();
$session = $sessions[$provided] ?? null;
if ($session === null || ($session['expires'] ?? 0) <= time()) {
    respond(401, ['error' => 'unauthorized']);
}

if ($action === 'logout') {
    unset($sessions[$provided]);
    saveSessions($sessions);
    respond(200, ['ok' => true]);
}

$student = $session['student'];
$cvvToken = $session['cvv_token'];

/** Propaga scadenza sessione upstream distruggendo la sessione locale. */
function checkUpstreamAuth(int $status, string $provided): void {
    if ($status === 401 || $status === 403) {
        $sessions = loadSessions();
        unset($sessions[$provided]);
        saveSessions($sessions);
        respond(401, ['error' => 'session expired, please login again']);
    }
}

/**
 * Legge il corpo di una comunicazione. ClasseViva la SEGNA COME LETTA:
 * effetto collaterale dichiarato, non esiste variante che lo eviti.
 */
function noticeboardRead(string $student, string $cvvToken, string $evtCode, string $pubId): array {
    $evtCode = preg_match('/^[A-Z0-9_]{1,10}$/i', $evtCode) ? $evtCode : 'CF';
    $pubId = preg_replace('/\D/', '', $pubId);
    return cvvRequest('POST', "v1/students/$student/noticeboard/read/$evtCode/$pubId", $cvvToken);
}

/** Scarica l'allegato n. $num (1-based). Richiede che l'item sia stato letto. */
function noticeboardAttach(string $student, string $cvvToken, string $evtCode, string $pubId, int $num): array {
    $evtCode = preg_match('/^[A-Z0-9_]{1,10}$/i', $evtCode) ? $evtCode : 'CF';
    $pubId = preg_replace('/\D/', '', $pubId);
    return cvvRequestRaw('GET', "v1/students/$student/noticeboard/attach/$evtCode/$pubId/$num", $cvvToken);
}

// ---------- routing ----------
$section = $_GET['section'] ?? '';
$from = $_GET['from'] ?? '';
$to   = $_GET['to'] ?? '';
$from = preg_match('/^\d{4}-?\d{2}-?\d{2}$/', (string) $from) ? str_replace('-', '', $from) : null;
$to   = preg_match('/^\d{4}-?\d{2}-?\d{2}$/', (string) $to)   ? str_replace('-', '', $to)   : null;
$range = ($from && $to) ? "/$from/$to" : '';

// ---------- bacheca: dettaglio comunicazione ----------
if ($section === 'noticeboard_item') {
    $pubId = (string) ($_GET['pubId'] ?? '');
    $evtCode = (string) ($_GET['evtCode'] ?? 'CF');
    if (!preg_match('/^\d+$/', $pubId)) respond(400, ['error' => 'pubId required (numeric)']);

    [$status, $resp] = noticeboardRead($student, $cvvToken, $evtCode, $pubId);
    checkUpstreamAuth($status, $provided);
    $data = json_decode($resp, true);
    if (!($status >= 200 && $status < 300) || !is_array($data)) {
        respond($status ?: 502, [
            'error' => 'cannot read item',
            'contentStatus' => 'error',
            'upstream' => is_array($data) ? $data : $resp,
        ]);
    }
    $item = $data['item'] ?? $data;

    // allegati: l'endpoint read non sempre li restituisce -> lista noticeboard
    $attachments = [];
    if (is_array($item) && !empty($item['attachments']) && is_array($item['attachments'])) {
        $attachments = $item['attachments'];
    } else {
        [$lStatus, $lResp] = cvvRequest('GET', "v1/students/$student/noticeboard", $cvvToken);
        if ($lStatus >= 200 && $lStatus < 300) {
            $list = json_decode($lResp, true);
            foreach (($list['items'] ?? []) as $it) {
                if ((string) ($it['pubId'] ?? '') === $pubId) {
                    $attachments = $it['attachments'] ?? [];
                    break;
                }
            }
        }
    }

    $body = is_array($item) ? (string) ($item['text'] ?? $item['cntBody'] ?? $item['body'] ?? '') : '';
    // strip HTML leggero mantenendo i newline
    $body = trim(str_replace(
        ["\r\n", "\r", '&nbsp;', '&amp;', '&lt;', '&gt;', '&quot;', '&#39;'],
        ["\n", "\n", ' ', '&', '<', '>', '"', "'"],
        preg_replace(['/<br\s*\/?>/i', '/<[^>]*>/'], ["\n", ''], $body)
    ));
    respond(200, [
        'pubId' => (int) $pubId,
        'evtCode' => $evtCode,
        // upstream aggiunge il prefisso "<cntNum> - " (es. "125 - 125 Circ. - ...")
        'title' => preg_replace('/^\d+\s*-\s*/', '', (string) ($item['title'] ?? '')),
        'body' => $body,
        // bodyStatus: il corpo non viene inventato dal titolo
        'bodyStatus' => $body !== '' ? 'available' : 'unavailable',
        'attachments' => array_values(array_map(fn($a) => [
            'attachNum' => (int) ($a['attachNum'] ?? $a['numOfFile'] ?? 0),
            'fileName' => (string) ($a['fileName'] ?? ''),
        ], $attachments)),
        'retrievedAt' => gmdate('c'),
        'sideEffects' => ['marked-as-read'],
    ]);
}

// ---------- bacheca: allegato originale / contenuto convertito ----------
if ($section === 'attachment' || $section === 'attachment_content') {
    $pubId = (string) ($_GET['pubId'] ?? '');
    $evtCode = (string) ($_GET['evtCode'] ?? 'CF');
    $num = (int) ($_GET['num'] ?? 0);
    if (!preg_match('/^\d+$/', $pubId) || $num < 1) {
        respond(400, ['error' => 'pubId (numeric) and num (>=1) required']);
    }

    // upstream esige la lettura dell'item prima del download
    [$rStatus, $rResp] = noticeboardRead($student, $cvvToken, $evtCode, $pubId);
    checkUpstreamAuth($rStatus, $provided);
    if (!($rStatus >= 200 && $rStatus < 300)) {
        respond($rStatus, ['error' => 'cannot read item before attachment', 'upstream' => json_decode($rResp, true) ?? $rResp]);
    }

    [$status, $bytes, $contentType, $headers] = noticeboardAttach($student, $cvvToken, $evtCode, $pubId, $num);
    checkUpstreamAuth($status, $provided);
    if (!($status >= 200 && $status < 300)) {
        $decoded = json_decode($bytes, true);
        respond($status ?: 502, [
            'error' => 'cannot fetch attachment',
            'contentStatus' => 'error',
            'upstream' => $decoded ?? substr($bytes, 0, 300),
        ]);
    }
    // nome file reale: dalla lista bacheca (GET, non marca come letta)
    $fileName = "attachment-$num";
    [$lStatus, $lResp] = cvvRequest('GET', "v1/students/$student/noticeboard", $cvvToken);
    if ($lStatus >= 200 && $lStatus < 300) {
        $list = json_decode($lResp, true);
        foreach (($list['items'] ?? []) as $it) {
            if ((string) ($it['pubId'] ?? '') === $pubId) {
                foreach (($it['attachments'] ?? []) as $a) {
                    if ((int) ($a['attachNum'] ?? 0) === $num && !empty($a['fileName'])) {
                        $fileName = (string) $a['fileName'];
                    }
                }
            }
        }
    }
    // upstream può rispondere JSON {"file":"...base64...","fileName":...}
    if ($bytes !== '' && $bytes[0] === '{') {
        $decoded = json_decode($bytes, true);
        if (is_array($decoded) && isset($decoded['file'])) {
            $fileName = (string) ($decoded['fileName'] ?? $fileName);
            $bytes = (string) base64_decode($decoded['file'], true);
            $contentType = 'application/octet-stream';
        }
    }

    if ($section === 'attachment') {
        // documento originale, invariato
        http_response_code(200);
        header('Content-Type: ' . (str_contains($contentType, 'json') ? 'application/octet-stream' : $contentType));
        // filename* (RFC 5987) conserva gli accenti; filename= resta ASCII di fallback
        header('Content-Disposition: attachment; filename="'
            . preg_replace('/[^A-Za-z0-9._ -]/', '_', $fileName)
            . "\"; filename*=UTF-8''" . rawurlencode($fileName));
        header('Content-Length: ' . strlen($bytes));
        echo $bytes;
        exit;
    }

    // attachment_content: conversione in markdown/testo
    $format = (string) ($_GET['format'] ?? 'markdown');
    if (!in_array($format, ['markdown', 'text'], true)) $format = 'markdown';
    $isPdf = str_starts_with(ltrim($bytes), '%PDF')
        || str_ends_with(strtolower($fileName), '.pdf')
        || str_contains($contentType, 'pdf');

    if (!$isPdf) {
        respond(200, [
            'pubId' => (int) $pubId, 'attachNum' => $num, 'fileName' => $fileName,
            'contentStatus' => 'unavailable',
            'format' => $format,
            'text' => '',
            'warnings' => ['unsupported file type: only PDF conversion is available; fetch the original via section=attachment'],
            'retrievedAt' => gmdate('c'),
            'sideEffects' => ['marked-as-read'],
        ]);
    }

    $result = PdfText::extract($bytes, $format);
    respond(200, [
        'pubId' => (int) $pubId, 'attachNum' => $num, 'fileName' => $fileName,
        'contentStatus' => $result->status,
        'format' => $format,
        ($format === 'markdown' ? 'markdown' : 'text') => $result->text,
        'warnings' => $result->warnings,
        'retrievedAt' => gmdate('c'),
        'sideEffects' => ['marked-as-read'],
    ]);
}

$routes = [
    'agenda'      => ['GET', 'v1/students/%s/agenda/all' . $range],
    'lessons'     => ['GET', 'v1/students/%s/lessons' . $range],
    'grades'      => ['GET', 'v1/students/%s/grades'],
    'attendance'  => ['GET', 'v1/students/%s/absences/details' . $range],
    'notes'       => ['GET', 'v1/students/%s/notes/all'],
    'noticeboard' => ['GET', 'v1/students/%s/noticeboard'],
    'didactics'   => ['GET', 'v1/students/%s/didactics'],
    'schoolbooks' => ['GET', 'v1/students/%s/schoolbooks'],
    'documents'   => ['POST', 'v1/students/%s/documents'],
];

if (!isset($routes[$section])) {
    respond(400, [
        'error' => 'unknown section',
        'sections' => array_merge(array_keys($routes), ['noticeboard_item', 'attachment', 'attachment_content']),
        'usage' => '/api/?section=agenda&from=YYYYMMDD&to=YYYYMMDD',
    ]);
}

// ---------- chiamata upstream e risposta ----------
[$method, $path] = $routes[$section];
$upstream = sprintf($path, $student);
[$status, $resp] = cvvRequest($method, $upstream, $cvvToken, $method === 'POST' ? '{}' : null);

// Token CVV scaduto o respinto: il lettore deve rifare il login.
checkUpstreamAuth($status, $provided);

// ---------- filtri locali sulla lista bacheca ----------
if ($section === 'noticeboard' && $status >= 200 && $status < 300) {
    $data = json_decode($resp, true);
    if (is_array($data) && isset($data['items']) && is_array($data['items'])) {
        $items = $data['items'];
        // filtro per data di pubblicazione/validità
        if ($from || $to) {
            $items = array_values(array_filter($items, function ($i) use ($from, $to) {
                $d = substr((string) ($i['cntValidFrom'] ?? $i['pubDT'] ?? ''), 0, 10);
                $d = str_replace('-', '', $d);
                if ($d === '') return true;
                if ($from && $d < $from) return false;
                if ($to && $d > $to) return false;
                return true;
            }));
        }
        if (isset($_GET['read'])) {
            $want = $_GET['read'] === '1' || $_GET['read'] === 'true';
            $items = array_values(array_filter($items, fn($i) => (bool) ($i['readStatus'] ?? false) === $want));
        }
        if (isset($_GET['attach'])) {
            $want = $_GET['attach'] === '1' || $_GET['attach'] === 'true';
            $items = array_values(array_filter($items, fn($i) => (bool) ($i['cntHasAttach'] ?? false) === $want));
        }
        if (($cat = (string) ($_GET['category'] ?? '')) !== '') {
            $items = array_values(array_filter($items, fn($i) => strcasecmp((string) ($i['cntCategory'] ?? ''), $cat) === 0));
        }
        $data['items'] = $items;
        $data['count'] = count($items);
        respond(200, $data);
    }
}

respond($status ?: 502, $resp);
