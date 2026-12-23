import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart' show XmlDefaultEntityMapping;

import 'link_preview_thumb.dart';

/// What a page says about itself: its title and the address of its picture.
typedef _Card = ({String? title, String? image});

/// Client-side link preview fetcher.
/// Used for E2E encrypted messages where the server cannot read content.
///
/// It reads a page by the same rules as the server's reader, the one the web
/// app asks (`backend/src/link-preview/link-preview.service.ts`): what changes
/// in one belongs in the other. One thing differs, the charset (see
/// [_textOf]): the server takes every page for UTF-8.
class LinkPreviewService {
  static final _urlRegex = RegExp(
    r'https?://[^\s<>"{}|\\^`\[\]]+',
    caseSensitive: false,
  );

  /// Whether [host] names this device, its network, or another address no
  /// public site lives at: loopback, private, link-local, CGNAT, unspecified,
  /// multicast and reserved IPv4; IPv6 loopback, unspecified, IPv4-mapped or
  /// -compatible, NAT64, ULA, link-local and multicast; and any numeric IPv4
  /// form other than a plain dotted quad (`2130706433`, `0x7f.1`,
  /// `0177.0.0.1`), which resolvers read as an address the dotted check never
  /// sees.
  /// A DNS name is judged by its text only: one that RESOLVES to a private
  /// address is not caught here.
  @visibleForTesting
  static bool isPrivateHost(String host) {
    var h = host.toLowerCase();
    if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
    final zone = h.indexOf('%');
    if (zone != -1) h = h.substring(0, zone);
    if (h.endsWith('.')) h = h.substring(0, h.length - 1);
    if (h.isEmpty) return true;
    if (h == 'localhost' || h.endsWith('.localhost')) return true;
    if (h.contains(':')) return _isPrivateIpv6(h);
    final labels = h.split('.');
    final numeric = RegExp(r'^(0x[0-9a-f]*|\d+)$');
    if (!labels.every(numeric.hasMatch)) return false;
    final octets = <int>[];
    for (final label in labels) {
      // A hex or zero-led (octal) part, or a short form: not a plain quad.
      if (label.startsWith('0x') ||
          (label.length > 1 && label.startsWith('0'))) {
        return true;
      }
      // A number no `int` holds is no octet either.
      octets.add(int.tryParse(label) ?? 256);
    }
    if (octets.length != 4 || octets.any((o) => o > 255)) return true;
    return _isPrivateIpv4(octets);
  }

  static bool _isPrivateIpv4(List<int> o) {
    final a = o[0];
    final b = o[1];
    return a == 0 || // this network
        a == 10 ||
        a == 127 ||
        (a == 100 && b >= 64 && b <= 127) || // CGNAT
        (a == 169 && b == 254) || // link-local
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 192 && b == 0 && o[2] == 0) || // IETF protocol assignments
        (a == 198 && (b == 18 || b == 19)) || // benchmarking
        a >= 224; // multicast, reserved, broadcast
  }

  static bool _isPrivateIpv6(String h) {
    // `::` first (unspecified, loopback, IPv4-compatible/-mapped) or a
    // zero first hextet (the same, written out): reserved space.
    if (h.startsWith(':')) return true;
    final first = int.tryParse(h.split(':').first, radix: 16);
    if (first == null) return true;
    return first == 0 ||
        first == 0x64 || // NAT64: an IPv4 address inside
        (first >= 0xfc00 && first <= 0xfdff) || // ULA
        (first >= 0xfe80 && first <= 0xfeff) || // link-local, old site-local
        first >= 0xff00; // multicast
  }

  /// The longest address this service handles; real ones stay well below it.
  static const int _maxAddressLength = 4096;

  /// [address], seen from [base], if this service may open it: http or https,
  /// and no [isPrivateHost]. Else null.
  static Uri? _openable(String address, [Uri? base]) {
    if (address.length > _maxAddressLength) return null;
    final parsed = Uri.tryParse(address);
    if (parsed == null) return null;
    final uri = base == null ? parsed : base.resolveUri(parsed);
    return (uri.isScheme('http') || uri.isScheme('https')) &&
            !isPrivateHost(uri.host) &&
            uri.toString().length <= _maxAddressLength
        ? uri
        : null;
  }

  /// [_openable] for a picture: https only.
  static Uri? _openablePicture(String address, [Uri? base]) {
    final uri = _openable(address, base);
    return uri != null && uri.isScheme('https') ? uri : null;
  }

  /// SSRF protection: only HTTPS, no private IPs.
  /// [pageUrl] used to resolve relative imageUrl (e.g. /image.png).
  static bool isSafeImageUrl(String? imageUrl, [String? pageUrl]) {
    if (imageUrl == null || imageUrl.isEmpty) return false;
    try {
      final page = pageUrl == null ? null : Uri.parse(pageUrl);
      return _openablePicture(imageUrl.trim(), page) != null;
    } on Object catch (_) {
      return false;
    }
  }

  /// First URL in [text], or null. Same regex the preview paths use.
  static String? extractFirstUrl(String text) =>
      _urlRegex.firstMatch(text)?.group(0);

  /// URL without its `#fragment`. Fragments can carry secrets (Anti-Quantum
  /// Note decryption keys, magic-link tokens) and are never needed to fetch
  /// a preview — HTTP never transmits them. NEVER send a fragment to the
  /// link-preview proxy.
  static String stripFragment(String url) {
    final hashIndex = url.indexOf('#');
    return hashIndex == -1 ? url : url.substring(0, hashIndex);
  }

  /// How long a page may take, its redirects and its body together.
  static const Duration _pageBudget = Duration(seconds: 5);

  /// How much of a page is read at most. YouTube's tags end near 880,000.
  static const int _maxPageBytes = 1_000_000;

  static const int _maxRedirects = 5;

  /// Extract first URL from text, fetch OG metadata, return preview or null.
  /// Always null on the web, where the server reads the page.
  static Future<Map<String, String?>?> fetchPreview(String text) async {
    // Around all of it: so the web build leaves the reader and its table out.
    if (!kIsWeb) {
      final url = extractFirstUrl(text);
      if (url == null) return null;
      final card = await _within(
        _pageBudget,
        (client) => _readLink(client, stripFragment(url)),
      );
      if (card == null) return null;

      final (:title, :image) = card;
      final img = image == null ? null : await fetchThumbnail(image, url);
      if (title == null && img == null) return null;

      // Never `imageUrl` (C1): the receiver fetches nothing from the page's
      // host; it renders only the thumbnail made here.
      return {'url': url, 'title': title, 'img': img};
    }
    return null;
  }

  /// What [work] finds within [budget], or null, on any failure too. It gets a
  /// client of its own, which is closed at the end.
  static Future<_Card?> _within(
    Duration budget,
    Future<_Card?> Function(http.Client client) work,
  ) async {
    final client = http.Client();
    try {
      return await work(client).timeout(budget);
    } on Object catch (e) {
      debugPrint('[LinkPreviewService] No card: ${e.runtimeType}');
      return null;
    } finally {
      client.close();
    }
  }

  static Future<_Card?> _readLink(http.Client client, String link) =>
      _youTubeHosts.contains(_openable(link)?.host)
      ? _readYouTube(client, link)
      : _readPage(client, link);

  static const _youTubeHosts = {
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'music.youtube.com',
    'youtu.be',
  };

  /// What follows a link in a sentence. No YouTube link ends in one of these.
  static const _afterALink = ".,;:!?)'*…”’»";

  /// YouTube's address for link cards (oEmbed): a small JSON about a link.
  static const _youTubeCardAddress =
      'https://www.youtube.com/oembed?format=json&url=';

  /// That JSON has less than 1 KB and comes within 0.1 s.
  static const int _maxYouTubeCardBytes = 64 * 1024;
  static const Duration _youTubeCardBudget = Duration(seconds: 2);

  /// The card of a YouTube link. YouTube often answers a page with a bot check
  /// that has no tags and the title " - YouTube"; its card address answers
  /// every time, but does not know channels. So the page comes second, and
  /// counts only with a picture.
  static Future<_Card?> _readYouTube(http.Client client, String link) async {
    var end = link.length;
    while (_afterALink.contains(link[end - 1])) {
      end--;
    }
    final asked = link.substring(0, end);

    final card = await _within(
      _youTubeCardBudget,
      (client) => _askYouTube(client, asked),
    );
    if (card != null) return card;
    final page = await _readPage(client, asked);
    return page?.image == null ? null : page;
  }

  /// What YouTube's card address says about [link].
  static Future<_Card?> _askYouTube(http.Client client, String link) async {
    final answer = await _get(
      client,
      _youTubeCardAddress + Uri.encodeComponent(link),
      openable: _openable,
      maxRedirects: _maxRedirects,
    );
    if (answer == null) return null;
    final body = BytesBuilder();
    await for (final piece in answer.response.stream) {
      body.add(piece);
      if (body.length > _maxYouTubeCardBytes) return null;
    }
    return switch (jsonDecode(utf8.decode(body.takeBytes()))) {
      {'title': final String title, 'thumbnail_url': final String image}
          when isSafeImageUrl(image) =>
        (title: _toTitle(title), image: image),
      _ => null,
    };
  }

  static Future<_Card?> _readPage(http.Client client, String link) async {
    final answer = await _get(
      client,
      link,
      openable: _openable,
      maxRedirects: _maxRedirects,
    );
    if (answer == null) return null;
    final (:response, :address) = answer;
    final contentType = response.headers['content-type'] ?? '';
    if (!contentType.contains('text/html')) return null;

    // Read until </head> if a title came before it, else on to the end of the
    // page or [_maxPageBytes]: some pages put their tags behind the head.
    // The pieces are copied: each is a view of the whole buffer it came in.
    final page = BytesBuilder();
    var tail = ''; // `</head>` may lie across two pieces
    var headEnded = false;
    await for (final piece in response.stream) {
      page.add(piece);
      if (!headEnded) {
        final latest = tail + latin1.decode(piece);
        tail = latest.substring(latest.length < 6 ? 0 : latest.length - 6);
        headEnded = latest.contains('</head>');
        if (headEnded) {
          final text = _textOf(page.toBytes(), contentType);
          final head = text.substring(0, text.indexOf('</head>'));
          if (_titleOf(head, _readOgTags(head)) != null) break;
        }
      }
      if (page.length > _maxPageBytes) break;
    }
    final text = _textOf(page.takeBytes(), contentType);
    final og = _readOgTags(text);
    final image = og.image;
    return (
      title: _titleOf(text, og),
      image: image == null
          ? null
          : _openablePicture(_decodeCodes(image).trim(), address)?.toString(),
    );
  }

  /// GET [start] and on through its redirects, at most [maxRedirects] of them;
  /// each address goes through [openable] first. The final answer and the
  /// address it came from, or null when that is no 200.
  static Future<({http.StreamedResponse response, Uri address})?> _get(
    http.Client client,
    String start, {
    required Uri? Function(String address, [Uri? base]) openable,
    required int maxRedirects,
  }) async {
    var address = openable(start);
    for (var hop = 0; address != null && hop <= maxRedirects; hop++) {
      final response = await client.send(
        http.Request('GET', address)
          ..followRedirects = false
          ..headers['User-Agent'] = 'Mozilla/5.0 (compatible; Umbra/1.0)',
      );
      final location = response.headers['location'];
      if (response.statusCode < 300 ||
          response.statusCode >= 400 ||
          location == null) {
        if (response.statusCode == 200) {
          return (response: response, address: address);
        }
        // Closing the client does not end every answer nobody reads (a 101).
        response.stream.listen(null).cancel().ignore();
        return null;
      }
      address = openable(location, address);
    }
    return null;
  }

  /// The largest og:image this build downloads.
  static const int kMaxImageDownloadBytes = 2 * 1024 * 1024;

  /// The whole og:image leg — every hop, the body and the scaling — gets this
  /// long, so a slow host never holds the send for more than the page's 5 s
  /// plus this.
  static const Duration kImageBudget = Duration(seconds: 3);

  /// [rawImageUrl] (resolved against [pageUrl]) fetched from this device and
  /// scaled into a base64 JPEG thumbnail, or null on ANY failure — a preview
  /// without an image, never a failed send. HTTPS and [isSafeImageUrl] only
  /// (every redirect hop too), `image/*` only, streamed and abandoned past
  /// [kMaxImageDownloadBytes], and ONE overall deadline of [budget]: on
  /// expiry the download stops and the client is closed.
  static Future<String?> fetchThumbnail(
    String rawImageUrl,
    String pageUrl, {
    http.Client? client,
    Duration budget = kImageBudget,
  }) async {
    if (!isSafeImageUrl(rawImageUrl, pageUrl)) return null;
    final c = client ?? http.Client();
    var expired = false;
    try {
      return await _downloadThumbnail(
        rawImageUrl,
        pageUrl,
        c,
        () => expired,
      ).timeout(
        budget,
        onTimeout: () {
          expired = true;
          debugPrint('[LinkPreviewService] Thumbnail deadline passed');
          return null;
        },
      );
    } on Object catch (e) {
      debugPrint('[LinkPreviewService] Thumbnail failed: ${e.runtimeType}');
      return null;
    } finally {
      // A caller's client is the caller's; ours is closed so a stalled
      // socket is torn down at the deadline.
      if (client == null) c.close();
    }
  }

  static Future<String?> _downloadThumbnail(
    String rawImageUrl,
    String pageUrl,
    http.Client c,
    bool Function() expired,
  ) async {
    final answer = await _get(
      c,
      Uri.parse(pageUrl).resolve(rawImageUrl.trim()).toString(),
      openable: _openablePicture,
      maxRedirects: 3,
    );
    if (answer == null) return null;
    final response = answer.response;
    final type = (response.headers['content-type'] ?? '').toLowerCase();
    if (!type.trimLeft().startsWith('image/')) return null;
    if ((response.contentLength ?? 0) > kMaxImageDownloadBytes) return null;
    final bytes = BytesBuilder();
    await for (final chunk in response.stream) {
      if (expired()) return null;
      bytes.add(chunk);
      if (bytes.length > kMaxImageDownloadBytes) return null;
    }
    if (expired()) return null;
    return LinkPreviewThumb.scale(bytes.takeBytes());
  }

  /// [page] as text, by the charset its header names. For a name Dart does not
  /// know, or none: UTF-8 when the bytes are that, else Latin-1.
  static String _textOf(Uint8List page, String contentType) {
    final name = _charset.firstMatch(contentType)?[1];
    final named = name == null ? null : Encoding.getByName(name);
    if (named == utf8) return utf8.decode(page, allowMalformed: true);
    if (named == null) {
      final text = StringBuffer();
      try {
        // Not closed: the reading may have ended inside a letter.
        utf8.decoder
            .startChunkedConversion(StringConversionSink.fromStringSink(text))
            .add(page);
        return text.toString();
      } on FormatException {
        // No UTF-8.
      }
    }
    return latin1.decode(page);
  }

  static final _charset = RegExp(
    'charset=["\']?([^\\s;,"\']+)',
    caseSensitive: false,
  );

  /// The title of the page: its `og:title`, else its `<title>`.
  static String? _titleOf(String html, _Card og) {
    final title = og.title ?? _readTitleTag(html);
    return title == null ? null : _toTitle(_decodeCodes(title));
  }

  /// The first filled `og:title` and `og:image` of the page, as written there.
  /// Reads it once from front to back: a tag is walked to its end, and the
  /// search goes on there.
  static _Card _readOgTags(String html) {
    String? title;
    String? image;
    var at = 0;
    while (title == null || image == null) {
      at = html.indexOf('<', at) + 1;
      if (at == 0) break;
      if (!_isAt(html, at, 'meta')) continue;
      at += 4;
      if (at < html.length && !_isBetweenNames(html.codeUnitAt(at))) continue;

      String? property;
      String? content;
      while (at < html.length && html.codeUnitAt(at) != _tagEnd) {
        final start = at;
        while (at < html.length &&
            html.codeUnitAt(at) != _tagEnd &&
            !_isBetweenNames(html.codeUnitAt(at))) {
          at++;
        }
        if (at == start) {
          at++;
          continue;
        }
        final nameEnd = at;
        String? value;
        if (html.startsWith('="', at) || html.startsWith("='", at)) {
          final end = html.indexOf(html[at + 1], at + 2);
          if (end != -1) {
            value = html.substring(at + 2, end);
            at = end + 1;
          }
        }
        if (_isName(html, start, nameEnd, 'property')) {
          property ??= value?.toLowerCase();
        } else if (_isName(html, start, nameEnd, 'content')) {
          content ??= value;
        }
      }
      if (content == null || content.isEmpty) continue;
      if (property == 'og:title') {
        title ??= content;
      } else if (property == 'og:image') {
        image ??= content;
      }
    }
    return (title: title, image: image);
  }

  /// The text of the first `<title>` that holds text and nothing else.
  static String? _readTitleTag(String html) {
    var at = 0;
    while (true) {
      at = html.indexOf('<', at) + 1;
      if (at == 0) return null;
      if (!_isAt(html, at, 'title')) continue;
      final open = html.indexOf('>', at);
      final close = open == -1 ? -1 : html.indexOf('<', open);
      if (close == -1) return null;
      if (close > open + 1 && _isAt(html, close, '</title>')) {
        return html.substring(open + 1, close);
      }
      at = close;
    }
  }

  static const int _tagEnd = 0x3e; // >

  /// What stands between the names in a tag: blanks of any kind and `/ = " '`.
  static bool _isBetweenNames(int c) =>
      c == 0x20 ||
      (c >= 0x09 && c <= 0x0d) ||
      c == 0x2f ||
      c == 0x3d ||
      c == 0x22 ||
      c == 0x27 ||
      (c >= 0xa0 && _isWideBlank(c));

  /// A blank outside ASCII.
  static bool _isWideBlank(int c) =>
      c == 0xa0 ||
      c == 0x1680 ||
      (c >= 0x2000 && c <= 0x200a) ||
      c == 0x2028 ||
      c == 0x2029 ||
      c == 0x202f ||
      c == 0x205f ||
      c == 0x3000 ||
      c == 0xfeff;

  /// Whether [text], in small letters, stands at [at], in any letters.
  static bool _isAt(String html, int at, String text) {
    if (at + text.length > html.length) return false;
    for (var i = 0; i < text.length; i++) {
      if (_small(html.codeUnitAt(at + i)) != text.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// Whether all from [start] to [end] is [name], in any letters.
  static bool _isName(String html, int start, int end, String name) =>
      end - start == name.length && _isAt(html, start, name);

  static int _small(int c) => c >= 0x41 && c <= 0x5a ? c + 0x20 : c;

  /// [text] as a title. Through UTF-8: half a character (`&#xD800;`, an emoji
  /// cut at the 200th) becomes U+FFFD. The app cannot draw a text that holds
  /// one.
  static String? _toTitle(String text) {
    final title = text.trim();
    if (title.isEmpty) return null;
    return utf8.decode(
      utf8.encode(title.length > 200 ? title.substring(0, 200) : title),
    );
  }

  /// [text] with the letters for every HTML code that ends in `;`; the rest
  /// stays. They fit in its place: no code is shorter than its letters.
  static String _decodeCodes(String text) {
    if (!text.contains('&')) return text;
    final units = Uint16List(text.length);
    var length = 0;
    var at = 0;
    while (at < text.length) {
      final unit = text.codeUnitAt(at++);
      if (unit == _codeStart) {
        var end = at;
        while (end < text.length && _isInCode(text.codeUnitAt(end))) {
          end++;
        }
        final letters = end < text.length && text.codeUnitAt(end) == _codeEnd
            ? _lettersOf(text.substring(at, end))
            : null;
        if (letters != null) {
          for (final letter in letters.codeUnits) {
            units[length++] = letter;
          }
          at = end + 1;
          continue;
        }
      }
      units[length++] = unit;
    }
    return String.fromCharCodes(units, 0, length);
  }

  static const int _codeStart = 0x26; // &
  static const int _codeEnd = 0x3b; // ;

  /// `#`, a digit or a letter.
  static bool _isInCode(int c) =>
      c == 0x23 ||
      (c >= 0x30 && c <= 0x39) ||
      (_small(c) >= 0x61 && _small(c) <= 0x7a);

  /// Every name HTML knows, with its letters.
  static const _codeNames = XmlDefaultEntityMapping.html5();

  /// What the numbers 128 to 159 stand for in HTML.
  static const _windowsLetters =
      '€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f\u0090‘’“”•–—˜™š›œ\u009džŸ';

  /// The letters behind [code], what stands between `&` and `;`: a name, or a
  /// number after `#` or `#x`. Null when it is neither.
  static String? _lettersOf(String code) {
    if (!code.startsWith('#')) return _codeNames.entities[code];
    final hex = code.length > 1 && _small(code.codeUnitAt(1)) == 0x78;
    final digits = code.substring(hex ? 2 : 1);
    if (digits.isEmpty) return null;
    final radix = hex ? 16 : 10;
    var number = 0;
    for (final c in digits.codeUnits) {
      final digit = c <= 0x39 ? c - 0x30 : _small(c) - 0x57;
      if (digit < 0 || digit >= radix) return null;
      number = number * radix + digit;
      if (number > 0x10ffff) number = 0x110000;
    }
    if (number == 0 || number > 0x10ffff) return '\uFFFD';
    return number >= 0x80 && number < 0xa0
        ? _windowsLetters[number - 0x80]
        : String.fromCharCode(number);
  }
}
