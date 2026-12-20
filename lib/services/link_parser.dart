import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class ParsedPinResult {
  ParsedPinResult({
    this.point,
    this.name = '',
    this.address = '',
    this.phone = '',
    this.codAmount = 0,
    this.note = '',
    this.sourceUrl = '',
  });

  final LatLng? point;
  final String name;
  final String address;
  final String phone;
  final double codAmount;
  final String note;
  final String sourceUrl;
}

class PlaceSearchHit {
  PlaceSearchHit({
    required this.title,
    required this.subtitle,
    required this.point,
  });

  final String title;
  final String subtitle;
  final LatLng point;
}

class ParsedBatchOrder {
  ParsedBatchOrder({
    this.orderNumber,
    required this.title,
    required this.address,
    this.note = '',
    this.phone = '',
    this.codAmount = 0,
  });

  final int? orderNumber;
  final String title;
  final String address;
  final String note;
  final String phone;
  final double codAmount;
}

/// Parses location links & chat messages from Facebook, Messenger, Google Maps,
/// geo: URIs, and raw coordinates. Follows short redirects (maps.app.goo.gl)
/// and extracts Thai phone numbers + COD amounts automatically.
class LinkParser {
  static final _urlRegex = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);
  static final _geoRegex = RegExp(r'geo:([^\s<>"]+)', caseSensitive: false);
  static final _phoneRegex = RegExp(
    r'(?:\+66|0)[\s.-]?[689]\d[\s.-]?\d{3}[\s.-]?\d{4}|0[2-7][\s.-]?\d{3}[\s.-]?\d{3,4}',
  );
  static final _paidRegex = RegExp(
    r'(?<!ยังไม่)(?<!รอ)(?:โอนแล้ว|จ่ายแล้ว|ชำระแล้ว|ไม่เก็บเงิน|ไม่มีปลายทาง)',
  );
  static final _codPrefixRegex = RegExp(
    r'(?:cod|เก็บปลายทาง|จ่ายปลายทาง|ปลายทาง|ยอดเก็บ|เก็บเงิน|ยอดรวม|รวมทั้งหมด|รวม|ราคา|ยอด|ค่าสินค้า|ทั้งสิ้น)\s*[:=]?\s*([\d,]+(?:\.\d{1,2})?)',
    caseSensitive: false,
  );
  static final _codSuffixRegex = RegExp(
    r'([\d,]+(?:\.\d{1,2})?)\s*(?:บาท|บ\.|บ(?=\s|$)|฿|\.-)',
  );
  static final _codStripRegex = RegExp(
    r'(?:(?:cod|เก็บปลายทาง|จ่ายปลายทาง|ปลายทาง|ยอดเก็บ|เก็บเงิน|ยอดรวม|รวมทั้งหมด|รวม|ราคา|ยอด|ค่าสินค้า|ทั้งสิ้น)\s*[:=]?\s*[\d,]+(?:\.\d{1,2})?\s*(?:บาท|บ\.|บ(?=\s|$)|฿|\.-)?|[\d,]+(?:\.\d{1,2})?\s*(?:บาท|บ\.|บ(?=\s|$)|฿|\.-))',
    caseSensitive: false,
  );
  static final _phoneLabelStripRegex = RegExp(
    r'(?:เบอร์โทร|เบอร์|โทร\.?|tel\.?)\s*[:=]?\s*',
    caseSensitive: false,
  );
  static final _leadingNameRegex = RegExp(
    r'^(?:ชื่อ\s*[:=]?\s*)?((?:คุณ|พี่|น้อง|นาย|นางสาว|น\.ส\.|นาง|เจ๊|เฮีย|ป้า|ลุง|ร้าน)\s*[^\s,0-9]{1,24})',
  );
  static final _addressStartRegex = RegExp(
    r'^(?:\d+/\d+|บ้านเลขที่|เลขที่|หมู่บ้าน|หมู่|ม\.|ซอย|ซ\.|ถนน|ถ\.|ต\.|อ\.|จ\.|แขวง|เขต|อาคาร|ตึก|คอนโด)',
  );
  static final _bang3d4dRegex = RegExp(r'!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)');
  static final _atCoordRegex = RegExp(r'/@(-?\d+\.\d+),(-?\d+\.\d+)');
  static final _queryCoordRegex = RegExp(
    r'[?&](?:q|query|ll|destination|center|daddr|sll)=(-?\d+\.\d+)(?:,|%2C|\+|\s)+(-?\d+\.\d+)',
    caseSensitive: false,
  );
  static final _rawCoordRegex =
      RegExp(r'(-?\d{1,2}\.\d{4,})\s*[,\s]\s*(-?\d{1,3}\.\d{4,})');
  static final _placePathRegex = RegExp(r'/maps/place/([^/@?]+)');
  static final _ogTitleRegex = RegExp(
    r'''<meta\s+[^>]*property=["']og:title["'][^>]*content=["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _ogTitleAltRegex = RegExp(
    r'''<meta\s+[^>]*content=["']([^"']+)["'][^>]*property=["']og:title["']''',
    caseSensitive: false,
  );
  static final _ogImageCenterRegex =
      RegExp(r'center=(-?\d+\.\d+)(?:%2C|,)(-?\d+\.\d+)', caseSensitive: false);

  static String normalizeThaiDigits(String input) {
    const thai = '๐๑๒๓๔๕๖๗๘๙';
    var out = input;
    for (var i = 0; i < 10; i++) {
      out = out.replaceAll(thai[i], '$i');
    }
    return out;
  }

  static String extractPhone(String text) {
    final norm = normalizeThaiDigits(text);
    final m = _phoneRegex.firstMatch(norm);
    if (m == null) return '';
    var digits = m.group(0)!.replaceAll(RegExp(r'[^\d+]'), '');
    if (digits.startsWith('+66')) {
      digits = '0${digits.substring(3)}';
    }
    return digits;
  }

  static double extractCod(String text) {
    final norm = normalizeThaiDigits(text);
    if (_paidRegex.hasMatch(norm) &&
        !RegExp(r'เก็บปลายทาง|จ่ายปลายทาง|cod', caseSensitive: false)
            .hasMatch(norm)) {
      return 0;
    }

    final m1 = _codPrefixRegex.firstMatch(norm);
    if (m1 != null) {
      final v = double.tryParse(m1.group(1)!.replaceAll(',', '')) ?? 0;
      if (v > 0 && v < 1000000) return v;
    }
    final m2 = _codSuffixRegex.firstMatch(norm);
    if (m2 != null) {
      final v = double.tryParse(m2.group(1)!.replaceAll(',', '')) ?? 0;
      if (v > 0 && v < 1000000) return v;
    }

    // Fallback: bare price number (on its own line or at the very end of text),
    // carefully excluding phone numbers, coordinates, house slashes, address numbers,
    // quantities, and 5-digit Thai postal codes.
    var stripped = norm
        .replaceAll(_urlRegex, ' ')
        .replaceAll(_geoRegex, ' ')
        .replaceAll(_phoneRegex, ' ')
        .replaceAll(_rawCoordRegex, ' ')
        .replaceAll(RegExp(r'\b\d+/\d+\b'), ' ')
        .replaceAll(
          RegExp(
              r'(?:บ้านเลขที่|เลขที่|หมู่|ม\.|ซอย|ซ\.|ชั้น|ห้อง|ตึก|อาคาร|กม\.|แยก)\s*\d+'),
          ' ',
        )
        .replaceAll(
          RegExp(r'\b\d+\s*(?:ชิ้น|กล่อง|ชุด|แพ็ค|ถุง|ขวด|ตัว|อัน|ใบ|ลัง|กระปุก|ซอง)\b'),
          ' ',
        );

    // Check standalone line with a price (e.g. "350" or "1,250")
    final lines = stripped
        .split(RegExp(r'[\n\r]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    for (final line in lines.reversed) {
      final standalone = RegExp(r'^([\d,]+)$').firstMatch(line);
      if (standalone != null) {
        final rawNum = standalone.group(1)!;
        final v = double.tryParse(rawNum.replaceAll(',', '')) ?? 0;
        final isSafe = rawNum.contains(',')
            ? (v >= 20 && v < 100000)
            : (v >= 20 && v <= 9999);
        if (isSafe) return v;
      }
    }

    // Check trailing bare price at the end of the last line (e.g. "... ลาดพร้าว 350")
    if (lines.isNotEmpty) {
      final tail = RegExp(r'(?:^|\s)([\d,]+)$').firstMatch(lines.last);
      if (tail != null) {
        final rawNum = tail.group(1)!;
        final v = double.tryParse(rawNum.replaceAll(',', '')) ?? 0;
        final isSafe = rawNum.contains(',')
            ? (v >= 20 && v < 100000)
            : (v >= 20 && v <= 9999);
        if (isSafe) return v;
      }
    }
    return 0;
  }

  static String unwrapFacebookRedirect(String url) {
    try {
      final uri = Uri.parse(url);
      if ((uri.host.toLowerCase().contains('facebook.com')) &&
          uri.path.startsWith('/l.php')) {
        final inner = uri.queryParameters['u'];
        if (inner != null && inner.isNotEmpty) return inner;
      }
    } catch (_) {}
    return url;
  }

  static LatLng? extractCoordsFromUrl(String url) {
    final decoded = _decodeSafe(url);

    // 1. Exact pin marker !3dLAT!4dLNG (most accurate in Google Maps URLs)
    final allBang = _bang3d4dRegex.allMatches(decoded).toList();
    if (allBang.isNotEmpty) {
      final m = allBang.last;
      final pt = _tryLatLng(m.group(1), m.group(2));
      if (pt != null) return pt;
    }

    // 2. Query parameter q= / ll= / destination=
    final qm = _queryCoordRegex.firstMatch(url);
    if (qm != null) {
      final pt = _tryLatLng(qm.group(1), qm.group(2));
      if (pt != null) return pt;
    }

    // 3. /@lat,lng
    final atm = _atCoordRegex.firstMatch(decoded);
    if (atm != null) {
      final pt = _tryLatLng(atm.group(1), atm.group(2));
      if (pt != null) return pt;
    }

    return null;
  }

  static (LatLng?, String) parseGeoUri(String geoStr) {
    LatLng? pt;
    var label = '';
    try {
      final body = geoStr.substring(4); // strip "geo:"
      final parts = body.split('?');
      final coords = parts[0].split(',');
      if (coords.length >= 2) {
        final cand = _tryLatLng(coords[0], coords[1]);
        if (cand != null && !(cand.latitude == 0 && cand.longitude == 0)) {
          pt = cand;
        }
      }
      if (parts.length > 1) {
        final qMatch = RegExp(r'(?:^|&)q=([^&]+)').firstMatch(parts[1]);
        if (qMatch != null) {
          final qVal = _decodeSafe(qMatch.group(1)!).replaceAll('+', ' ');
          final paren = RegExp(r'\((.+)\)').firstMatch(qVal);
          if (paren != null) label = paren.group(1)!.trim();
          final qCoord = RegExp(r'(-?\d+\.\d+)\s*,\s*(-?\d+\.\d+)').firstMatch(qVal);
          if (qCoord != null) {
            final cand = _tryLatLng(qCoord.group(1), qCoord.group(2));
            if (cand != null) pt = cand;
          } else if (label.isEmpty) {
            label = qVal.trim();
          }
        }
      }
    } catch (_) {}
    return (pt, label);
  }

  /// Synchronous offline parse (fast, used for tests and instant preview).
  static ParsedPinResult parseOffline(String rawInput) {
    final text = rawInput.trim();
    final phone = extractPhone(text);
    final cod = extractCod(text);
    LatLng? point;
    var placeName = '';
    var sourceUrl = '';

    final geoMatch = _geoRegex.firstMatch(text);
    if (geoMatch != null) {
      sourceUrl = geoMatch.group(0)!;
      final (pt, lbl) = parseGeoUri(sourceUrl);
      point = pt;
      if (lbl.isNotEmpty) placeName = lbl;
    }

    if (point == null) {
      final urlMatch = _urlRegex.firstMatch(text);
      if (urlMatch != null) {
        sourceUrl = unwrapFacebookRedirect(
          urlMatch.group(0)!.replaceAll(RegExp(r'[.,)\]]+$'), ''),
        );
        point = extractCoordsFromUrl(sourceUrl);
        final uName = _extractPlaceNameFromUrl(sourceUrl);
        if (uName.isNotEmpty) placeName = uName;
      }
    }

    if (point == null) {
      final rawMatch = _rawCoordRegex.firstMatch(text);
      if (rawMatch != null) {
        point = _tryLatLng(rawMatch.group(1), rawMatch.group(2));
      }
    }

    final (parsedName, parsedAddress) = _splitNameAndAddress(text, cod);
    final displayName = placeName.isNotEmpty && !_looksLikeCoords(placeName)
        ? placeName
        : (parsedName.isNotEmpty
            ? parsedName
            : (parsedAddress.isNotEmpty ? _truncate(parsedAddress, 48) : ''));

    return ParsedPinResult(
      point: point,
      name: displayName,
      address: parsedAddress.isNotEmpty ? parsedAddress : displayName,
      phone: phone,
      codAmount: cod,
      note: '',
      sourceUrl: sourceUrl,
    );
  }

  static (String, String) _splitNameAndAddress(String rawText, double cod) {
    final norm = normalizeThaiDigits(rawText);
    var cleaned = norm
        .replaceAll(_urlRegex, '')
        .replaceAll(_geoRegex, '')
        .replaceAll(_phoneRegex, '')
        .replaceAll(_codStripRegex, '')
        .replaceAll(_phoneLabelStripRegex, '');

    // Remove standalone bare price if matched via fallback
    if (cod > 0) {
      final intStr = cod.round().toString();
      final formatted = intStr.replaceAllMapped(
        RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
        (m) => '${m[1]},',
      );
      cleaned = cleaned.replaceAll(
        RegExp('(?:^|\\s)(?:${RegExp.escape(formatted)}|${RegExp.escape(intStr)})(?=\\s|\$)'),
        ' ',
      );
    }

    final lines = cleaned
        .split(RegExp(r'[\n\r]+'))
        .map((l) => l
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim()
            .replaceAll(RegExp(r'^[,:\-|]+|[,:\-|]+$'), '')
            .trim())
        .where((l) => l.isNotEmpty)
        .toList();

    if (lines.isEmpty) return ('', '');

    if (lines.length >= 2) {
      // Check if any line has an explicit Thai honorific / name prefix
      for (var i = 0; i < lines.length; i++) {
        if (_leadingNameRegex.hasMatch(lines[i]) && lines[i].length <= 40) {
          final name = lines[i].replaceFirst(RegExp(r'^ชื่อ\s*[:=]?\s*'), '').trim();
          final rest = [...lines]..removeAt(i);
          return (name, rest.join(' '));
        }
      }
      // Otherwise if line 1 is short & not an address, treat it as customer name
      if (lines.first.length <= 32 && !_addressStartRegex.hasMatch(lines.first)) {
        return (lines.first, lines.skip(1).join(' '));
      }
      return (_truncate(lines.first, 40), lines.join(' '));
    }

    // Single line: check leading Thai honorific (e.g. "คุณสมชาย หมู่บ้าน...")
    final single = lines.first;
    final m = _leadingNameRegex.firstMatch(single);
    if (m != null) {
      final name = m.group(1)!.trim();
      final rest = single.substring(m.end).trim().replaceFirst(RegExp(r'^[,:\-|]+'), '').trim();
      return (name, rest.isNotEmpty ? rest : single);
    }
    return ('', single);
  }

  /// Full async parse: resolves short links (maps.app.goo.gl / goo.gl / l.facebook.com)
  /// and geocodes place name via Nominatim if needed.
  static Future<ParsedPinResult> parseAsync(String rawInput) async {
    final base = parseOffline(rawInput);
    if (base.point != null) return base;

    var point = base.point;
    var placeName = base.name;
    var sourceUrl = base.sourceUrl;

    if (sourceUrl.startsWith('http')) {
      final (finalUrl, html) = await _resolveRedirectAndFetch(sourceUrl);
      point = extractCoordsFromUrl(finalUrl) ?? _extractCoordsFromHtml(html);

      final urlTitle = _extractPlaceNameFromUrl(finalUrl);
      final htmlTitle = _extractOgTitle(html);
      if (urlTitle.isNotEmpty) {
        placeName = urlTitle;
      } else if (htmlTitle.isNotEmpty) {
        placeName = htmlTitle;
      }
    }

    if (point == null && sourceUrl.isNotEmpty && placeName.isNotEmpty) {
      final hits = await searchPlaces(placeName, limit: 1);
      if (hits.isNotEmpty) {
        point = hits.first.point;
      }
    }

    final (parsedName, parsedAddress) =
        _splitNameAndAddress(rawInput.trim(), base.codAmount);
    final finalName = parsedName.isNotEmpty
        ? parsedName
        : (placeName.isNotEmpty && !_looksLikeCoords(placeName)
            ? placeName
            : (parsedAddress.isNotEmpty
                ? _truncate(parsedAddress, 48)
                : (point != null
                    ? 'จุดส่ง (${point.latitude.toStringAsFixed(4)}, ${point.longitude.toStringAsFixed(4)})'
                    : 'จุดส่งใหม่')));

    return ParsedPinResult(
      point: point,
      name: finalName,
      address: parsedAddress.isNotEmpty ? parsedAddress : finalName,
      phone: base.phone,
      codAmount: base.codAmount,
      note: '',
      sourceUrl: sourceUrl,
    );
  }

  static Future<(String, String)> _resolveRedirectAndFetch(String startUrl) async {
    var currentUrl = startUrl;
    var html = '';
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 7)
      ..userAgent =
          'Mozilla/5.0 (Linux; Android 15; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
    try {
      for (var hop = 0; hop < 8; hop++) {
        final uri = Uri.parse(currentUrl);
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        req.headers.set('Accept-Language', 'th-TH,th;q=0.9,en;q=0.8');
        final res = await req.close().timeout(const Duration(seconds: 8));
        if (res.statusCode >= 300 && res.statusCode < 400) {
          final loc = res.headers.value(HttpHeaders.locationHeader);
          await res.drain<void>();
          if (loc == null || loc.isEmpty) break;
          final next = uri.resolve(loc).toString();
          currentUrl = unwrapFacebookRedirect(next);
          if (extractCoordsFromUrl(currentUrl) != null) {
            return (currentUrl, '');
          }
        } else {
          if (res.statusCode >= 200 && res.statusCode < 300) {
            final bytes = <int>[];
            await for (final chunk in res) {
              bytes.addAll(chunk);
              if (bytes.length > 140000) break;
            }
            html = utf8.decode(bytes, allowMalformed: true);
          } else {
            await res.drain<void>();
          }
          break;
        }
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    return (currentUrl, html);
  }

  static LatLng? _extractCoordsFromHtml(String html) {
    if (html.isEmpty) return null;
    for (final rx in [_bang3d4dRegex, _ogImageCenterRegex, _atCoordRegex]) {
      final m = rx.firstMatch(html);
      if (m != null) {
        final pt = _tryLatLng(m.group(1), m.group(2));
        if (pt != null) return pt;
      }
    }
    return null;
  }

  static String _extractPlaceNameFromUrl(String url) {
    final m = _placePathRegex.firstMatch(url);
    if (m != null) {
      final raw = _decodeSafe(m.group(1)!).replaceAll('+', ' ').trim();
      if (raw.isNotEmpty && !_looksLikeCoords(raw)) return raw;
    }
    try {
      final uri = Uri.parse(url);
      final q = uri.queryParameters['q'] ?? uri.queryParameters['query'] ?? '';
      if (q.isNotEmpty && !_looksLikeCoords(q)) return q.trim();
    } catch (_) {}
    return '';
  }

  static String _extractOgTitle(String html) {
    if (html.isEmpty) return '';
    final raw = _ogTitleRegex.firstMatch(html)?.group(1) ??
        _ogTitleAltRegex.firstMatch(html)?.group(1) ??
        '';
    final cleaned = raw
        .replaceAll('· Google Maps', '')
        .replaceAll('- Google Maps', '')
        .replaceAll('Google Maps', '')
        .replaceAll('&amp;', '&')
        .replaceAll('&#39;', "'")
        .replaceAll('&quot;', '"')
        .trim();
    return cleaned.isNotEmpty && !_looksLikeCoords(cleaned) ? cleaned : '';
  }

  /// Free OpenStreetMap Nominatim place search (Thailand prioritized).
  static Future<List<PlaceSearchHit>> searchPlaces(String query,
      {int limit = 6}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
        'format': 'json',
        'limit': '$limit',
        'countrycodes': 'th',
        'accept-language': 'th',
        'q': q,
      });
      final res = await http.get(
        uri,
        headers: {'User-Agent': 'DeliveryNavigatorPro/4.0 (Android)'},
      ).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return [];
      final list = jsonDecode(res.body) as List;
      return list.map((e) {
        final m = e as Map<String, dynamic>;
        final display = (m['display_name'] as String? ?? '').trim();
        final parts = display.split(',');
        final title = parts.isNotEmpty ? parts.first.trim() : display;
        final sub = parts.length > 1
            ? parts.skip(1).take(3).map((s) => s.trim()).join(', ')
            : '';
        return PlaceSearchHit(
          title: title,
          subtitle: sub,
          point: LatLng(
            double.parse(m['lat'] as String),
            double.parse(m['lon'] as String),
          ),
        );
      }).toList();
    } catch (_) {
      return [];
    }
  }

  static LatLng? _tryLatLng(String? latStr, String? lngStr) {
    if (latStr == null || lngStr == null) return null;
    final lat = double.tryParse(latStr.trim());
    final lng = double.tryParse(lngStr.trim());
    if (lat == null || lng == null) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    return LatLng(lat, lng);
  }

  static bool _looksLikeCoords(String s) =>
      RegExp(r'^\s*-?\d{1,2}\.\d+\s*,\s*-?\d{1,3}\.\d+\s*$').hasMatch(s);

  static String _decodeSafe(String s) {
    try {
      return Uri.decodeComponent(s);
    } catch (_) {
      return s;
    }
  }

  static String _truncate(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  /// Parses multiple customer orders pasted at once (e.g. numbered "13. ...", "14. ..."
  /// from Facebook/Messenger, or blank-line separated blocks).
  static List<ParsedBatchOrder> parseBatchOrders(String rawInput) {
    final norm = normalizeThaiDigits(rawInput.trim());
    if (norm.isEmpty) return [];

    final lines = norm.split(RegExp(r'\r?\n'));
    // Match lines starting with "13." or "14. " but NOT times like "16.00" or coords "13.75"
    final numberedHeader = RegExp(r'^\s*(\d{1,3})\.(?!\d)\s*(.*)$');

    final numberedBlocks = <(int, List<String>)>[];
    int? currentNum;
    List<String>? currentLines;

    for (final line in lines) {
      final m = numberedHeader.firstMatch(line);
      if (m != null) {
        final numVal = int.tryParse(m.group(1)!);
        if (numVal != null && numVal >= 1 && numVal <= 300) {
          if (currentNum != null && currentLines != null) {
            numberedBlocks.add((currentNum, currentLines));
          }
          currentNum = numVal;
          currentLines = [m.group(2)!.trim()];
          continue;
        }
      }
      if (currentLines != null) {
        currentLines.add(line);
      }
    }
    if (currentNum != null && currentLines != null) {
      numberedBlocks.add((currentNum, currentLines));
    }

    if (numberedBlocks.isNotEmpty) {
      return numberedBlocks
          .map((b) => _buildBatchOrder(b.$1, b.$2.join('\n')))
          .where((o) =>
              o.title.isNotEmpty || o.phone.isNotEmpty || o.codAmount > 0)
          .toList();
    }

    // Fallback: split by blank lines if multi-block, else split by lines
    final blankSplit = norm
        .split(RegExp(r'\r?\n\s*\r?\n'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (blankSplit.length >= 2) {
      return blankSplit.map((b) => _buildBatchOrder(null, b)).toList();
    }

    return lines
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .map((l) => _buildBatchOrder(null, l))
        .toList();
  }

  static ParsedBatchOrder _buildBatchOrder(int? orderNum, String blockText) {
    final phone = extractPhone(blockText);
    final cod = extractCod(blockText);

    // Clean phone, explicit COD tags, URLs, and standalone trailing price line
    var cleaned = blockText
        .replaceAll(_urlRegex, '')
        .replaceAll(_geoRegex, '')
        .replaceAll(_phoneRegex, '')
        .replaceAll(_codStripRegex, '')
        .replaceAll(_phoneLabelStripRegex, '');

    final rawLines = cleaned
        .split(RegExp(r'\r?\n'))
        .map((l) => l.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((l) => l.isNotEmpty)
        .toList();

    // Remove standalone bare price line at the end if matched
    if (cod > 0 && rawLines.isNotEmpty) {
      final intStr = cod.round().toString();
      final formatted = intStr.replaceAllMapped(
        RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
        (m) => '${m[1]},',
      );
      final last = rawLines.last;
      if (last == intStr || last == formatted) {
        rawLines.removeLast();
      } else {
        rawLines[rawLines.length - 1] = last
            .replaceFirst(
              RegExp(
                  '(?:^|\\s)(?:${RegExp.escape(formatted)}|${RegExp.escape(intStr)})\$'),
              '',
            )
            .trim();
        if (rawLines.last.isEmpty) rawLines.removeLast();
      }
    }

    final prefix = orderNum != null ? '$orderNum. ' : '';
    final fullAddress = rawLines.join(' ').trim();
    final firstLine = rawLines.isNotEmpty ? rawLines.first : '';
    final restNote =
        rawLines.length > 1 ? rawLines.skip(1).join(' • ').trim() : '';

    final baseTitle = firstLine.isNotEmpty
        ? _truncate(firstLine, 46)
        : (fullAddress.isNotEmpty ? _truncate(fullAddress, 46) : 'ออเดอร์');

    return ParsedBatchOrder(
      orderNumber: orderNum,
      title: '$prefix$baseTitle',
      address: '$prefix${fullAddress.isNotEmpty ? fullAddress : baseTitle}',
      note: restNote,
      phone: phone,
      codAmount: cod,
    );
  }
}
