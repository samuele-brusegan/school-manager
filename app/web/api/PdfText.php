<?php
// Estrazione testo/markdown da PDF in PHP puro (nessuna dipendenza).
// - Decomprime i content stream FlateDecode
// - Interpreta gli operatori di testo (Tj, TJ, ', ", Tf, Td, TD, Tm, T*)
// - Risolve i glyph ID dei font CID tramite le CMap /ToUnicode
// - Ricostruisce righe e paragrafi nell'ordine di lettura
// Non è un renderer: niente OCR per le scansioni e niente testo da PDF cifrati.

declare(strict_types=1);

final class PdfExtractResult {
    public function __construct(
        public string $status,      // available | partial | unavailable | error
        public string $text,        // testo o markdown estratto
        public array $warnings = [],// problemi rilevati
    ) {}
}

final class PdfText {

    public static function extract(string $pdf, string $format = 'markdown'): PdfExtractResult {
        if ($pdf === '' || !str_starts_with(ltrim($pdf), '%PDF')) {
            return new PdfExtractResult('error', '', ['not a PDF document']);
        }
        if (str_contains($pdf, '/Encrypt')) {
            return new PdfExtractResult('unavailable', '', ['PDF is encrypted/protected']);
        }

        $cmaps = self::buildFontCMaps($pdf);

        $events = [];
        $streamsFound = 0;
        $streamsFailed = 0;
        foreach (self::contentStreams($pdf) as $stream) {
            $streamsFound++;
            $events = array_merge($events, self::parseTextOps($stream, $cmaps));
            $events[] = ['page' => true];
        }

        if ($streamsFound === 0) {
            return new PdfExtractResult('unavailable', '', ['no readable content streams (scanned or malformed PDF?)']);
        }
        $warnings = [];
        if ($streamsFailed) $warnings[] = "$streamsFailed of $streamsFound content stream(s) could not be decoded: text may be incomplete";

        // quota di testo decodificata tramite CMap /ToUnicode
        $mapped = 0; $unmapped = 0;
        foreach ($events as $e) {
            if (!isset($e['t'])) continue;
            if ($e['mapped'] ?? false) $mapped += mb_strlen($e['t']);
            else $unmapped += mb_strlen($e['t']);
        }
        $mostlyUnmapped = $unmapped > 0 && $unmapped > $mapped;
        if ($mostlyUnmapped) {
            $warnings[] = 'text extracted without Unicode font mapping: it may be garbled or out of order';
        }

        $lines = self::buildLines($events, self::bodySize($events));
        $plain = self::buildText($lines);
        if (trim($plain) === '') {
            $w = ['no extractable text (likely a scanned PDF — OCR not supported)'];
            return new PdfExtractResult('unavailable', '', array_merge($w, $warnings));
        }

        // layout multi-colonna: righe con salti orizzontali ampi sono sospette
        $colgapLines = count(array_filter($lines, fn($l) => $l['colgap'] ?? false));
        $textLines = count(array_filter($lines, fn($l) => ($l['text'] ?? '') !== ''));
        $columnMixed = $colgapLines >= 2 && $colgapLines >= $textLines * 0.02;
        if ($columnMixed) {
            $warnings[] = "possible multi-column layout: $colgapLines line(s) may interleave text from different columns";
        }

        $status = ($streamsFailed || $mostlyUnmapped || $columnMixed) ? 'partial' : 'available';
        if ($format === 'markdown') {
            return new PdfExtractResult($status, self::toMarkdown($lines), $warnings);
        }
        return new PdfExtractResult($status, $plain, $warnings);
    }

    // ---------- oggetti e stream ----------

    /** Estrae il contenuto (raw o decompresso) di ogni `N 0 obj ... stream`. */
    private static function objects(string $pdf): \Generator {
        if (!preg_match_all('/(\d+)\s+0\s+obj(.*?)endobj/s', $pdf, $m, PREG_OFFSET_CAPTURE)) return;
        foreach ($m[0] as $k => $full) {
            yield (int) $m[1][$k][0] => $m[2][$k][0];
        }
    }

    /** Decomprime un oggetto stream, o null se non è uno stream/decompressione fallita. */
    private static function streamData(string $objBody): ?string {
        $pos = strpos($objBody, 'stream');
        if ($pos === false) return null;
        $start = $pos + 6;
        if (substr($objBody, $start, 2) === "\r\n") $start += 2;
        elseif (in_array($objBody[$start] ?? '', ["\r", "\n"], true)) $start += 1;
        $end = strpos($objBody, 'endstream', $start);
        if ($end === false) return null;
        $raw = substr($objBody, $start, $end - $start);
        if (str_contains($objBody, 'FlateDecode')) {
            $d = @gzuncompress($raw) ?: @gzinflate($raw);
            return $d === false ? null : $d;
        }
        return $raw;
    }

    /** Itera i content stream che contengono operatori di testo. */
    private static function contentStreams(string $pdf): \Generator {
        foreach (self::objects($pdf) as $body) {
            $d = self::streamData($body);
            if ($d !== null && (str_contains($d, 'Tj') || str_contains($d, 'TJ') || str_contains($d, 'BT'))) {
                yield $d;
            }
        }
    }

    // ---------- CMap /ToUnicode ----------

    /**
     * Mappa nome risorsa font (es. "F5") -> mappa codice -> stringa unicode.
     * /Font << /F5 12 0 R >> poi nell'oggetto font /ToUnicode 45 0 R.
     */
    private static function buildFontCMaps(string $pdf): array {
        $objs = [];
        foreach (self::objects($pdf) as $id => $body) $objs[$id] = $body;

        // nome risorsa -> oggetto font
        $fontRes = [];
        foreach ($objs as $body) {
            if (preg_match_all('/\/(F[A-Za-z0-9]+)\s+(\d+)\s+0\s+R/', $body, $m)) {
                foreach ($m[1] as $k => $name) $fontRes[$name] = (int) $m[2][$k];
            }
        }
        // oggetto font -> oggetto ToUnicode
        $cmaps = [];
        foreach ($fontRes as $name => $fontObj) {
            $body = $objs[$fontObj] ?? '';
            if (!preg_match('/\/ToUnicode\s+(\d+)\s+0\s+R/', $body, $m)) continue;
            $cmapObj = (int) $m[1];
            $stream = self::streamData($objs[$cmapObj] ?? '') ?? ($objs[$cmapObj] ?? '');
            $cmap = self::parseCMap($stream);
            if ($cmap) $cmaps[$name] = $cmap;
        }
        return $cmaps;
    }

    /** Parsa bfchar/bfrange di una CMap ToUnicode -> [codice(int) => unicode]. */
    private static function parseCMap(string $s): array {
        $map = [];
        // bfchar: <src> <dst>
        if (preg_match_all('/beginbfchar(.*?)endbfchar/s', $s, $blocks)) {
            foreach ($blocks[1] as $b) {
                if (preg_match_all('/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>/', $b, $m)) {
                    foreach ($m[1] as $k => $src) {
                        $map[hexdec($src)] = self::utf16hexToString($m[2][$k]);
                    }
                }
            }
        }
        // bfrange: <lo> <hi> <dst> oppure <lo> <hi> [<d1> <d2> ...]
        if (preg_match_all('/beginbfrange(.*?)endbfrange/s', $s, $blocks)) {
            foreach ($blocks[1] as $b) {
                if (preg_match_all('/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*(\[[^\]]*\]|<[0-9A-Fa-f]+>)/s', $b, $m)) {
                    foreach ($m[1] as $k => $loHex) {
                        $lo = hexdec($loHex); $hi = hexdec($m[2][$k]);
                        $dst = $m[3][$k];
                        if ($dst[0] === '[') {
                            if (preg_match_all('/<([0-9A-Fa-f]+)>/', $dst, $dm)) {
                                foreach ($dm[1] as $i => $d) $map[$lo + $i] = self::utf16hexToString($d);
                            }
                        } else {
                            $base = hexdec(trim($dst, '<>'));
                            for ($c = $lo; $c <= $hi; $c++) {
                                $map[$c] = self::utf16hexToString(dechex($base + ($c - $lo)));
                            }
                        }
                    }
                }
            }
        }
        return $map;
    }

    private static function utf16hexToString(string $hex): string {
        if (strlen($hex) % 4 !== 0 && strlen($hex) % 2 === 0) {
            // singolo byte/char: converte come latin1
            return (string) hex2bin($hex);
        }
        $bin = (string) hex2bin($hex);
        return (string) mb_convert_encoding($bin, 'UTF-8', 'UTF-16BE');
    }

    /** Applica la CMap a una stringa binaria: prova chunk da 2 byte poi 1. */
    private static function applyCMap(string $bin, array $cmap): string {
        $out = ''; $n = strlen($bin); $i = 0;
        while ($i < $n) {
            $code2 = $i + 1 < $n ? (ord($bin[$i]) << 8) | ord($bin[$i + 1]) : -1;
            if ($code2 >= 0 && isset($cmap[$code2])) {
                $out .= $cmap[$code2]; $i += 2; continue;
            }
            $code1 = ord($bin[$i]);
            if (isset($cmap[$code1])) { $out .= $cmap[$code1]; $i++; continue; }
            // codice ignoto: se i top bit sono zero è plausibilmente ASCII diretto
            $out .= ($code1 >= 32 && $code1 < 127) ? $bin[$i] : '';
            $i++;
        }
        return $out;
    }

    // ---------- tokenizzazione content stream ----------

    /**
     * Eventi: ['t'=>testo,'x'=>float,'y'=>float,'size'=>float]
     * oppure ['page'=>true] a fine stream (barriera tra sezioni).
     */
    private static function parseTextOps(string $s, array $cmaps): array {
        $events = [];
        $fontSize = 0.0;
        $fontName = '';
        $x = 0.0; $y = 0.0;
        $i = 0; $n = strlen($s);
        $pending = [];
        while ($i < $n) {
            $c = $s[$i];
            if ($c === '%') {
                while ($i < $n && $s[$i] !== "\n" && $s[$i] !== "\r") $i++;
                continue;
            }
            if ($c === '<' && ($s[$i + 1] ?? '') === '<') { // dizionario: salta
                $end = self::skipDict($s, $i);
                $i = $end ?? ($i + 2);
                continue;
            }
            if ($c === '(') {
                [$str, $i] = self::literalString($s, $i);
                $pending[] = ['str' => $str];
                continue;
            }
            if ($c === '<') {
                $end = strpos($s, '>', $i);
                if ($end === false) break;
                $hex = preg_replace('/\s+/', '', substr($s, $i + 1, $end - $i - 1));
                $pending[] = ['str' => self::hexString($hex), 'hex' => true];
                $i = $end + 1;
                continue;
            }
            if ($c === '[') {
                $end = self::matchBracket($s, $i);
                if ($end === null) break;
                $pending[] = ['tj' => substr($s, $i + 1, $end - $i - 1)];
                $i = $end + 1;
                continue;
            }
            if ($c === '/') { // nome (es. /F5)
                if (preg_match('/\/([A-Za-z0-9_.+-]+)/A', $s, $m, 0, $i)) {
                    $pending[] = ['name' => $m[1]];
                    $i += strlen($m[0]);
                    continue;
                }
                $i++; continue;
            }
            if (ctype_digit($c) || $c === '-' || $c === '+' || $c === '.') {
                if (preg_match('/[-+]?\d*\.?\d+/A', $s, $m, 0, $i)) {
                    $pending[] = ['num' => (float) $m[0]];
                    $i += strlen($m[0]);
                    continue;
                }
                $i++; continue;
            }
            if (ctype_alpha($c) || $c === "'" || $c === '"' || $c === '*') {
                if (preg_match("/[A-Za-z'\"*]{1,3}/A", $s, $m, 0, $i)) {
                    $op = $m[0]; $i += strlen($op);
                    $nums = array_values(array_map(
                        fn($p) => $p['num'],
                        array_filter($pending, fn($p) => isset($p['num']))
                    ));
                    switch ($op) {
                        case 'Tf':
                            $name = null;
                            foreach (array_reverse($pending) as $p) {
                                if (isset($p['name'])) { $name = $p['name']; break; }
                            }
                            if ($nums) $fontSize = end($nums);
                            $fontName = $name ?? $fontName;
                            break;
                        case 'Tm':
                            if (count($nums) >= 6) { $x = $nums[4]; $y = $nums[5]; }
                            break;
                        case 'Td': case 'TD':
                            if (count($nums) >= 2) { $x += $nums[0]; $y += $nums[1]; }
                            break;
                        case 'T*': case 'ET':
                            break;
                        case 'Tj': case "'": case '"':
                        case 'TJ':
                            $t = self::pendingText($pending, $cmaps[$fontName] ?? null);
                            if ($t !== '') $events[] = ['t' => $t, 'x' => $x, 'y' => $y, 'size' => $fontSize, 'mapped' => isset($cmaps[$fontName])];
                            break;
                    }
                    $pending = [];
                    continue;
                }
                $i++; continue;
            }
            $i++;
        }
        return $events;
    }

    /** Decodifica l'ultimo argomento stringa/TJ in pending applicando la CMap del font. */
    private static function pendingText(array $pending, ?array $cmap): string {
        for ($j = count($pending) - 1; $j >= 0; $j--) {
            $p = $pending[$j];
            if (isset($p['tj'])) {
                return self::parseTjArray($p['tj'], $cmap);
            }
            if (isset($p['str'])) {
                return $cmap ? self::applyCMap($p['str'], $cmap) : self::decodePlain($p['str']);
            }
        }
        return '';
    }

    private static function decodePlain(string $bin): string {
        if (str_starts_with($bin, "\xFE\xFF")) {
            return (string) mb_convert_encoding(substr($bin, 2), 'UTF-8', 'UTF-16BE');
        }
        // normalizza a UTF-8 valido (WinAnsi/latin1 o sequenze sporche)
        if (!mb_check_encoding($bin, 'UTF-8')) {
            $bin = (string) mb_convert_encoding($bin, 'UTF-8', 'Windows-1252');
        }
        return $bin;
    }

    /** Salta un dizionario << ... >> (annidati inclusi). */
    private static function skipDict(string $s, int $i): ?int {
        $depth = 0; $n = strlen($s);
        for ($j = $i; $j < $n - 1; $j++) {
            if ($s[$j] === '<' && $s[$j + 1] === '<') { $depth++; $j++; continue; }
            if ($s[$j] === '>' && $s[$j + 1] === '>') {
                $depth--; $j++;
                if ($depth === 0) return $j + 1;
            }
        }
        return null;
    }

    private static function matchBracket(string $s, int $i): ?int {
        $depth = 0; $n = strlen($s);
        for ($j = $i; $j < $n; $j++) {
            if ($s[$j] === '(') {
                [, $j] = self::literalString($s, $j);
                $j--; continue;
            }
            if ($s[$j] === '[') $depth++;
            elseif ($s[$j] === ']') { $depth--; if ($depth === 0) return $j; }
        }
        return null;
    }

    private static function literalString(string $s, int $i): array {
        $out = ''; $i++; $n = strlen($s); $depth = 1;
        while ($i < $n && $depth > 0) {
            $c = $s[$i];
            if ($c === '\\') {
                $i++;
                $e = $s[$i] ?? '';
                if (ctype_digit($e)) {
                    if (preg_match('/[0-7]{1,3}/A', $s, $mo, 0, $i)) {
                        $out .= chr((int) octdec($mo[0]));
                        $i += strlen($mo[0]);
                        continue;
                    }
                }
                $out .= match ($e) {
                    'n' => "\n", 'r' => "\r", 't' => "\t",
                    'b' => "\x08", 'f' => "\x0c",
                    default => $e,
                };
                $i++; continue;
            }
            if ($c === '(') $depth++;
            if ($c === ')') { $depth--; if ($depth === 0) { $i++; break; } }
            $out .= $c; $i++;
        }
        return [$out, $i];
    }

    private static function hexString(string $hex): string {
        if ($hex === '' || !ctype_xdigit($hex)) return '';
        if (strlen($hex) % 2) $hex .= '0';
        return (string) hex2bin($hex);
    }

    private static function parseTjArray(string $inner, ?array $cmap): string {
        $out = '';
        $n = strlen($inner); $i = 0;
        while ($i < $n) {
            $c = $inner[$i];
            if ($c === '(') {
                [$str, $i] = self::literalString($inner, $i);
                $out .= $cmap ? self::applyCMap($str, $cmap) : self::decodePlain($str);
                continue;
            }
            if ($c === '<' && ($inner[$i + 1] ?? '') !== '<') {
                $end = strpos($inner, '>', $i);
                if ($end === false) break;
                $bin = self::hexString(preg_replace('/\s+/', '', substr($inner, $i + 1, $end - $i - 1)));
                $out .= $cmap ? self::applyCMap($bin, $cmap) : self::decodePlain($bin);
                $i = $end + 1; continue;
            }
            if ($c === '<') { // << nel TJ (raro): salta
                $end = self::skipDict($inner, $i);
                $i = $end ?? ($i + 2); continue;
            }
            if (preg_match('/-?\d*\.?\d+/A', $inner, $m, 0, $i)) {
                if ((float) $m[0] < -200) $out .= ' ';
                $i += strlen($m[0]); continue;
            }
            $i++;
        }
        return $out;
    }

    // ---------- composizione output ----------

    /**
     * Raggruppa gli eventi testo in righe: stessa Y (tolleranza) -> stessa
     * riga, frammenti ordinati per X e uniti con spazio quando il gap
     * orizzontale stimato è significativo.
     * Restituisce righe come ['text'=>string,'size'=>float,'heading'=>bool].
     */
    private static function buildLines(array $events, float $bodySize): array {
        $lines = []; // lista di righe: ['y'=>, 'size'=>, 'frags'=>[['x','t','size']]]
        foreach ($events as $e) {
            if (isset($e['page'])) {
                $lines[] = ['page' => true];
                continue;
            }
            if (!isset($e['t'])) continue;
            // scarta frammenti vuoti o di soli caratteri invisibili (ZWSP ecc.),
            // ma NON gli spazi: nei PDF Skia sono glyph a sé e posizionano le parole
            $t = preg_replace('/[\x{200B}-\x{200F}\x{FEFF}\x{00AD}]/u', '', $e['t']);
            if (!is_string($t) || $t === '') continue; // null = UTF-8 invalido
            $e['t'] = $t;
            $tol = max(1.5, ($e['size'] ?: $bodySize) * 0.35);
            // i frammenti della stessa riga sono consecutivi: confronta solo l'ultima
            $target = null;
            $j = count($lines) - 1;
            if ($j >= 0 && !isset($lines[$j]['page']) && abs($lines[$j]['y'] - $e['y']) <= $tol) {
                $target = $j;
            }
            if ($target === null) {
                $lines[] = ['y' => $e['y'], 'size' => $e['size'], 'frags' => []];
                $target = count($lines) - 1;
            }
            $lines[$target]['frags'][] = ['x' => $e['x'], 't' => $e['t'], 'size' => $e['size']];
        }

        $out = [];
        foreach ($lines as $line) {
            if (isset($line['page'])) { $out[] = ['text' => '', 'size' => 0, 'heading' => false, 'colgap' => false]; continue; }
            usort($line['frags'], fn($a, $b) => $a['x'] <=> $b['x']);
            $text = ''; $endX = null; $maxSize = 0.0; $colgap = false;
            foreach ($line['frags'] as $f) {
                if ($endX !== null) {
                    $gap = $f['x'] - $endX;
                    // salto orizzontale ampio = probabile miscuglio di colonne
                    if ($gap > max(30, ($f['size'] ?: $line['size']) * 3)) $colgap = true;
                    $threshold = max(1.0, ($f['size'] ?: $line['size']) * 0.14);
                    if ($gap > $threshold && $text !== '' && !str_ends_with($text, ' ')) {
                        $text .= ' ';
                    }
                }
                $text .= $f['t'];
                $maxSize = max($maxSize, $f['size']);
                // stima larghezza: ~0.5em per carattere (sufficiente per gli spazi)
                $endX = $f['x'] + mb_strlen($f['t']) * ($f['size'] ?: $maxSize ?: 10) * 0.45;
            }
            $text = trim(preg_replace('/[ \t]+/', ' ', $text));
            if ($text === '') continue;
            $out[] = ['text' => $text, 'size' => $line['size'], 'heading' => false, 'colgap' => $colgap];
        }
        // heading = riga con font significativamente più grande del corpo
        foreach ($out as &$l) {
            $l['heading'] = $l['size'] >= $bodySize * 1.35 && $l['size'] > 0;
        }
        return $out;
    }

    private static function bodySize(array $events): float {
        $sizes = [];
        foreach ($events as $e) {
            if (isset($e['size']) && $e['size'] > 0) {
                $k = (string) round($e['size'], 1);
                $sizes[$k] = ($sizes[$k] ?? 0) + mb_strlen($e['t']);
            }
        }
        if (!$sizes) return 10.0;
        arsort($sizes);
        return (float) array_key_first($sizes);
    }

    private static function buildText(array $lines): string {
        $lines = array_map(fn($l) => $l['text'], $lines);
        // collassa righe vuote consecutive
        $out = [];
        foreach ($lines as $l) {
            if ($l === '' && end($out) === '') continue;
            $out[] = $l;
        }
        return trim(implode("\n", $out));
    }

    private static function toMarkdown(array $lines): string {
        $out = [];
        foreach ($lines as $l) {
            if ($l['text'] === '') { $out[] = ''; continue; }
            $out[] = $l['heading'] ? '## ' . ltrim($l['text'], '# ') : $l['text'];
        }
        // collassa righe vuote consecutive
        $res = [];
        foreach ($out as $l) {
            if ($l === '' && end($res) === '') continue;
            $res[] = $l;
        }
        return trim(implode("\n", $res));
    }
}
