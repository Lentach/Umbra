import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/link_preview_service.dart';
import 'package:fireplace/services/link_preview_thumb.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/message/text_message_content.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import '../support/messaging_shell.dart';

/// The web as the reader meets it: 404 at every address it does not know.
class _Web {
  final Map<String, FutureOr<http.StreamedResponse> Function()> answers = {};

  /// Every address asked for, in order.
  final List<String> asked = [];

  final List<_Client> clients = [];

  T run<T>(T Function() body) => http.runWithClient(body, () {
    final client = _Client(this);
    clients.add(client);
    return client;
  });

  Future<Map<String, String?>?> preview(String text) =>
      run(() => LinkPreviewService.fetchPreview(text));

  /// [page] at [address], in pieces of [pieceBytes]. Tells how many of them
  /// were taken so far. They come in one buffer, used again for each: who keeps
  /// a piece has to copy it.
  int Function() page(
    String address,
    String page, {
    int? pieceBytes,
    String type = 'text/html; charset=utf-8',
    int status = 200,
  }) => bytes(
    address,
    utf8.encode(page),
    pieceBytes: pieceBytes,
    type: type,
    status: status,
  );

  int Function() bytes(
    String address,
    List<int> body, {
    required String type,
    int? pieceBytes,
    int status = 200,
  }) {
    var taken = 0;
    final size = pieceBytes ?? max(body.length, 1);
    Stream<List<int>> pieces() async* {
      final buffer = Uint8List(size);
      for (var at = 0; at < body.length; at += size) {
        taken++;
        final length = min(size, body.length - at);
        buffer.setRange(0, length, body, at);
        yield Uint8List.sublistView(buffer, 0, length);
      }
    }

    answers[address] = () => http.StreamedResponse(
      pieces(),
      status,
      headers: {'content-type': type},
    );
    return () => taken;
  }

  void redirect(String address, String location) =>
      answers[address] = () => http.StreamedResponse(
        const Stream.empty(),
        302,
        headers: {'location': location},
      );
}

class _Client extends http.BaseClient {
  _Client(this.web);

  final _Web web;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (closed) throw http.ClientException('Client is already closed.');
    // As dart:io does: what stands behind the # is not sent, and redirects are
    // followed when the request says so.
    var url = request.url.removeFragment();
    for (var hop = 0; ; hop++) {
      web.asked.add('$url');
      final answer = web.answers['$url'];
      if (answer == null) {
        return http.StreamedResponse(const Stream.empty(), 404);
      }
      final response = await answer();
      final location = response.headers['location'];
      if (!request.followRedirects ||
          location == null ||
          hop == request.maxRedirects) {
        return response;
      }
      url = url.resolve(location);
    }
  }

  @override
  void close() => closed = true;
}

/// Every connection goes to [port] on this machine.
class _ToThisMachine extends HttpOverrides {
  _ToThisMachine(this.port);

  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (_, _, _) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, port);
}

String og(String name, String value) =>
    '<meta property="og:$name" content="$value">';

/// [unit] over and over, [length] characters.
String filled(String unit, int length) =>
    (unit * (length ~/ unit.length + 1)).substring(0, length);

String addressOf(String start, int length) =>
    start + filled('a', length - start.length);

/// The link card in the app, by the same rules as the server's reader
/// (`backend/src/link-preview/link-preview.service.spec.ts`).
void main() {
  const link = 'https://example.com/page';
  const longest = 4096;

  late _Web web;
  setUp(() => web = _Web());

  /// The title of the card when [link] answers with [page].
  Future<String?> titleOf(String page) async {
    web.page(link, page);
    return (await web.preview(link))?['title'];
  }

  group('a page', () {
    // [what it holds, the page, the title, the address of the image]
    final pages = <(String, String, String?, String?)>[
      ('property first', og('title', 'A'), 'A', null),
      ('content first', '<meta content="A" property="og:title">', 'A', null),
      ('single quotes', "<meta property='og:title' content='A'>", 'A', null),
      ('a > in the value', og('title', 'A > B'), 'A > B', null),
      ('a < in the value', og('title', 'I <3 B'), 'I <3 B', null),
      (
        'a < in the value, content first',
        '<meta content="I <3 B" property="og:title">',
        'I <3 B',
        null,
      ),
      (
        'upper case',
        '<META PROPERTY="OG:TITLE" CONTENT="A"></HEAD>',
        'A',
        null,
      ),
      (
        'a tag over several lines, closed with a slash',
        '<meta\n  property="og:title"\n\tcontent="A"\n/>',
        'A',
        null,
      ),
      (
        'other attributes around them',
        '<meta data-rh="true" property="og:title" id=x content="A" lang="pl">',
        'A',
        null,
      ),
      (
        'no space after a value',
        '<meta id="x"property="og:title" content="A">',
        'A',
        null,
      ),
      (
        'slashes between the names',
        '<meta/property="og:title"/content="A"/>',
        'A',
        null,
      ),
      (
        'a quote too many',
        '<meta property="og:title""content="A">',
        'A',
        null,
      ),
      for (final blank in ['\u00a0', '\u2003', '\u3000', '\ufeff'])
        (
          'blank ${blank.codeUnitAt(0)} between the names',
          '<meta${blank}property="og:title"${blank}content="A">',
          'A',
          null,
        ),
      ('two og:title tags', og('title', 'A') + og('title', 'B'), 'A', null),
      ('a title that ends like a code', og('title', 'AT&T'), 'AT&T', null),
      (
        'an empty og:title, then a filled one',
        og('title', '') + og('title', 'B'),
        'B',
        null,
      ),
      (
        'an empty og:title, then a title',
        '${og('title', '')}<title>B</title>',
        'B',
        null,
      ),
      (
        'a title before og:title',
        '<title>B</title>${og('title', 'A')}',
        'A',
        null,
      ),
      ('a title with attributes', '<TITLE lang="pl">A</TITLE>', 'A', null),
      (
        'an empty title, then a filled one',
        '<title></title><title>B</title>',
        'B',
        null,
      ),
      (
        'a title that holds a tag',
        '<title>A<b>B</b></title><title>C</title>',
        'C',
        null,
      ),
      ('a title without an end', '<title>A', null, null),
      ('a title of spaces only', '<title> \n </title>', null, null),
      ('spaces around the title', '<title>\n  A \n</title>', 'A', null),
      (
        'the image before the title',
        og('image', 'https://a.example/i.png') + og('title', 'A'),
        'A',
        'https://a.example/i.png',
      ),
      (
        'two og:image tags',
        og('image', 'https://a.example/1.png') +
            og('image', 'https://a.example/2.png') +
            og('title', 'A'),
        'A',
        'https://a.example/1.png',
      ),
      (
        'a tag that has both attributes twice',
        '<meta property="og:title" property="og:image" content="A" '
            'content="B">',
        'A',
        null,
      ),
      (
        'names that only begin like the right ones',
        '<meta property2="og:image" property="og:title" contents="B" '
            'content="A">',
        'A',
        null,
      ),
      (
        'a tag whose name only begins with meta',
        '<metadata property="og:title" content="X"></metadata><title>A</title>',
        'A',
        null,
      ),
      (
        'a relative image, content first',
        '<meta content="/i.png" property="og:image">${og('title', 'A')}',
        'A',
        'https://example.com/i.png',
      ),
      (
        'spaces around the address of the image',
        og('title', 'A') + og('image', ' https://a.example/Img.png\n'),
        'A',
        'https://a.example/Img.png',
      ),
      (
        'og names it does not read',
        og('title:alt', 'X') + og('image:width', '5') + og('title', 'A'),
        'A',
        null,
      ),
      (
        'the property outside a tag',
        '<meta name="x"> property="og:title" content="X"> <title>A</title>',
        'A',
        null,
      ),
      (
        'an apostrophe',
        '<meta property="og:title" content="Don\'t look up">',
        "Don't look up",
        null,
      ),
      (
        'an apostrophe, content first',
        '<meta content="Don\'t look up" property="og:title">',
        "Don't look up",
        null,
      ),
      (
        'double quotes in single ones',
        "<meta property='og:title' content='The \"A\"'>",
        'The "A"',
        null,
      ),
    ];
    for (final (what, page, title, image) in pages) {
      test('with $what', () async {
        expect(await titleOf(page), title);
        expect(web.asked, [link, ?image]);
      });
    }

    test('without a title or an image has no card', () async {
      web.page(link, '<head><meta name="other" content="x"></head>');
      expect(await web.preview(link), isNull);
    });

    test('that is no HTML has no card', () async {
      web.page(link, '<title>A</title>', type: 'application/json');
      expect(await web.preview(link), isNull);
    });

    test('that is not found has no card', () async {
      web.page(link, '<title>Not found</title>', status: 404);
      expect(await web.preview(link), isNull);
    });

    test('has a card with its picture and the link as written', () async {
      final picture = img.Image(width: 400, height: 300);
      web
        ..page(link, og('title', 'A') + og('image', '/i.png'))
        ..bytes(
          'https://example.com/i.png',
          img.encodePng(picture),
          type: 'image/png',
          pieceBytes: 100,
        );

      final card = await web.preview('see $link#part please');

      expect(card?.keys, unorderedEquals(['url', 'title', 'img']));
      expect(card?['url'], '$link#part');
      expect(card?['title'], 'A');
      expect(LinkPreviewThumb.decode(card?['img']), isNotNull);
    });
  });

  // [the page, bytes per piece, the title]
  final large = <(String Function(), int?, String?)>[
    (() => filled('<meta ', 200000), null, null),
    (() => filled('<title', 400000), null, null),
    (() => '${filled('<title', 400000)}><b>', null, null),
    (() => '<meta ${filled('property="og:title" ', 780000)}', null, null),
    (
      () => '<meta ${filled('property="og:title" ', 780000)}content="',
      null,
      null,
    ),
    (
      () =>
          '<script>${filled('var a = 1;\n', 700000)}</script>'
          '<title>A</title>',
      64,
      'A',
    ),
    // No title when the head ends: the reading goes on.
    (() => '</head>${filled('x', 980000)}<title>A</title>', 64, 'A'),
    (() => '${filled('</head>', 980000)}<title>A</title>', 64, 'A'),
    (() => og('title', filled('&#', 900000)), null, filled('&#', 200)),
  ];
  for (final (i, (page, pieceBytes, title)) in large.indexed) {
    test('reads large page ${i + 1}', () async {
      web.page(link, page(), pieceBytes: pieceBytes);

      final watch = Stopwatch()..start();
      final card = await web.preview(link);

      expect(watch.elapsedMilliseconds, lessThan(1500));
      expect(card?['title'], title);
    });
  }

  group('reads', () {
    test('to the end of the head, also across two pieces', () async {
      const head = '<head><title>A</title></head>';
      // The first piece ends after "</head", the second begins with ">".
      final taken = web.page(link, head + filled('x', 5000), pieceBytes: 28);

      expect((await web.preview(link))?['title'], 'A');
      expect(taken(), 2);
    });

    test('on after the end of a head without a title', () async {
      final taken = web.page(
        link,
        '<head></head><title>A</title>${filled('x', 5000)}',
        pieceBytes: 1000,
      );

      expect((await web.preview(link))?['title'], 'A');
      expect(taken(), 6);
    });

    test('1 MB of a page', () async {
      final taken = web.page(
        link,
        '<title>A</title>${filled('x', 2000000)}',
        pieceBytes: 1000,
      );

      expect((await web.preview(link))?['title'], 'A');
      expect(taken(), 1001);
    });

    for (final (what, answer) in <(String, void Function(Socket phone))>[
      (
        'after 1 MB of a page',
        (phone) => phone
          ..write('HTTP/1.1 200 OK\r\ncontent-type: text/html\r\n\r\n')
          ..write('<title>A</title>')
          ..addStream(
            Stream.fromIterable(
              Iterable.generate(1 << 40, (_) => Uint8List(10000)),
            ),
          ).ignore(),
      ),
      (
        'after an answer that is no page',
        (phone) => phone.write(
          'HTTP/1.1 101 A\r\nconnection: upgrade\r\nupgrade: a\r\n\r\n',
        ),
      ),
    ]) {
      test('and leaves a real connection $what', () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        final left = Completer<void>();
        server.listen((phone) {
          void end([Object? _]) {
            phone.destroy();
            if (!left.isCompleted) left.complete();
          }

          phone.done.then(end, onError: end).ignore();
          phone.listen(null, onError: end, onDone: end);
          answer(phone);
        });

        await HttpOverrides.runWithHttpOverrides(
          () => LinkPreviewService.fetchPreview('http://example.com/'),
          _ToThisMachine(server.port),
        );
        await left.future.timeout(const Duration(seconds: 3));
      });
    }

    /// A page of 1.5 MB with each text at its byte.
    String pageWith(List<(int, String)> texts) => texts
        .fold('<head>', (page, at) => page.padRight(at.$1, 'x') + at.$2)
        .padRight(1500000, 'x');
    final video = pageWith([
      (838500, '<title>A - YouTube</title>'),
      (839000, og('title', 'A')),
      (840600, og('image', 'https://a.example/i.png')),
      (848700, '</head>'),
    ]);
    final channel = pageWith([
      (826000, '</head>'),
      (880200, '<title>A - YouTube</title>'),
      (880700, og('title', 'A')),
      (881100, og('image', 'https://a.example/i.png')),
    ]);
    for (final (what, page, pieceBytes) in [
      ('a video', video, 16384),
      ('a channel', channel, 16384),
      // One piece holds the end of the head AND the title, but not the image.
      ('a channel in large pieces', channel, 110100),
    ]) {
      test('title and image of $what', () async {
        web.page(link, page, pieceBytes: pieceBytes);

        expect((await web.preview(link))?['title'], 'A');
        expect(web.asked, [link, 'https://a.example/i.png']);
      });
    }
  });

  group('letters', () {
    for (final (what, letter) in [
      ('a two-byte letter', 'ó'),
      ('an emoji', '😀'),
    ]) {
      test('$what across two pieces', () async {
        web.page(link, og('title', letter), pieceBytes: 1);
        expect((await web.preview(link))?['title'], letter);
      });
    }

    // [the header, the bytes of "Zażółć" there, the title]
    final latin2 = [0x5a, 0x61, 0xbf, 0xf3, 0xb3, 0xe6];
    for (final (type, letters, title) in [
      ('text/html; charset=utf-8', utf8.encode('Zażółć'), 'Zażółć'),
      ('text/html;Charset="UTF-8"', latin1.encode('Köln'), 'K\uFFFDln'),
      ('text/html', utf8.encode('Zażółć'), 'Zażółć'),
      ('text/html; charset=utf8', utf8.encode('Zażółć'), 'Zażółć'),
      ('text/html; charset=iso-8859-1', latin1.encode('Köln'), 'Köln'),
      ('text/html', latin1.encode('Köln'), 'Köln'),
      // As before: the app does not know this one and reads it as Latin-1.
      ('text/html; charset=iso-8859-2', latin2, 'Za¿ó³æ'),
      ('text/html; charset=utf-8', latin1.encode('Köln'), 'K\uFFFDln'),
    ]) {
      test('$type, ${letters.length} bytes', () async {
        web.bytes(link, [
          ...ascii.encode('<title>'),
          ...letters,
          ...ascii.encode('</title>'),
        ], type: type);
        expect((await web.preview(link))?['title'], title);
      });
    }

    test('stay when the reading ends inside one', () async {
      // 26 bytes, then two for each letter: byte 1,000,001 is the first half of
      // one.
      const start = '<title>Zażółć</title>x';
      web.page(
        link,
        start + filled('ó', 600000),
        pieceBytes: 1000001,
        type: 'text/html',
      );
      expect((await web.preview(link))?['title'], 'Zażółć');
    });
  });

  for (final (where, page) in <(String, String Function(String))>[
    ('og:title', (title) => og('title', title)),
    ('title', (title) => '<title>$title</title>'),
  ]) {
    group('codes in $where', () {
      for (final (code, letters) in [
        ('&#039;', "'"),
        ('&#x27;', "'"),
        ('&#X27;', "'"),
        ('&amp;', '&'),
        ('&quot;', '"'),
        ('&#8217;', '’'),
        ('&#128;', '€'),
        ('&#146;', '’'),
        ('&#159;', 'Ÿ'),
        ('&#160;', '\u00a0'),
        ('&#128512;', '😀'),
        ('&#0;', '\uFFFD'),
        ('&#1114112;', '\uFFFD'),
        // 65 more than 64 bits can hold; 65 is an A.
        ('&#18446744073709551681;', '\uFFFD'),
        ('&oacute;', 'ó'),
        ('&lstrok;', 'ł'),
        ('&frac12;', '½'),
        ('&amp;#039;', '&#039;'),
        ('&foo; &copy &amp;', '&foo; &copy &'),
      ]) {
        test('$code is $letters', () async {
          expect(await titleOf(page('A${code}B')), 'A${letters}B');
        });
      }
    });
  }

  group('a title', () {
    test('has at most 200 characters', () async {
      expect(await titleOf(og('title', filled('a', 300))), filled('a', 200));
    });

    test('is cut after its codes became letters', () async {
      expect(await titleOf(og('title', '&#039;' * 300)), "'" * 200);
    });

    testWidgets('can be drawn, also with half a character', (tester) async {
      for (final (title, shown) in [
        ('A&#xD800;B', 'A\uFFFDB'),
        ('${filled('a', 199)}😀', '${filled('a', 199)}\uFFFD'),
      ]) {
        final card = await tester.runAsync(() async {
          web.page(link, og('title', title));
          return web.preview(link);
        });
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: RpgTheme.themeDataLight,
            home: Scaffold(
              body: TextMessageContent(
                message: MessageModel(
                  id: 1,
                  content: link,
                  senderId: 1,
                  senderUsername: 'alice',
                  conversationId: 1,
                  createdAt: DateTime(2026, 5, 23),
                  linkPreviewUrl: card?['url'],
                  linkPreviewTitle: card?['title'],
                ),
                isMine: true,
                textColor: Colors.black,
                isDark: false,
                maxWidth: 280,
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text(shown), findsOneWidget);
      }
    });
  });

  group('an address', () {
    test('of an image is read without codes', () async {
      web.page(link, og('image', 'https://a.example/i.png?a=1&copy=2&amp;b=3'));
      await web.preview(link);
      expect(web.asked, [link, 'https://a.example/i.png?a=1&copy=2&b=3']);
    });

    for (final (i, image) in [
      'https://127.0.0.&#49;/i.png',
      'https://&#108;ocalhost/i.png',
      '&#104;ttp://a.example/i.png',
      'https://99999999999999999999/i.png',
      'data:image/png;base64,AAAA',
      addressOf('https://a.example/', longest + 1),
      // Too long only when it is seen from the page.
      addressOf('/', longest),
    ].indexed) {
      test('of an image is left out: ${i + 1}', () async {
        expect(await titleOf(og('title', 'A') + og('image', image)), 'A');
        expect(web.asked, [link]);
      });
    }

    test('of an image is measured after its codes became letters', () async {
      final image = addressOf('https://a.example/?a&b', longest);
      web.page(link, og('image', image.replaceAll('&', '&amp;')));
      await web.preview(link);
      expect(web.asked, [link, image]);
    });

    for (final (i, address) in [
      'http://127.0.0.1/a',
      'https://192.168.0.1/a',
      'http://localhost:8080/a',
      'https://99999999999999999999/a',
    ].indexed) {
      test('in a text is left out: ${i + 1}', () async {
        web.page(address, '<title>A</title>');
        expect(await web.preview('see $address'), isNull);
        expect(web.asked, isEmpty);
      });
    }

    test('has at most 4096 characters', () async {
      final longestLink = addressOf('https://example.com/', longest);
      final tooLong = addressOf('https://example.com/', longest + 1);
      web
        ..page(longestLink, '<title>A</title>')
        ..page(tooLong, '<title>A</title>');

      expect(await web.preview(tooLong), isNull);
      expect(web.asked, isEmpty);
      expect((await web.preview(longestLink))?['title'], 'A');
    });
  });

  group('a page behind redirects', () {
    test('is read at its last address, its image too', () async {
      web
        ..redirect(link, 'http://b.example/x/y')
        ..redirect('http://b.example/x/y', 'z')
        ..page('http://b.example/x/z', og('title', 'A') + og('image', 'i.png'))
        ..redirect('http://c.example/', 'https://c.example/x/')
        ..page(
          'https://c.example/x/',
          og('title', 'C') + og('image', 'i.png'),
        );

      expect(await web.preview(link), {'url': link, 'title': 'A', 'img': null});
      expect(web.asked, [link, 'http://b.example/x/y', 'http://b.example/x/z']);
      web.asked.clear();
      expect((await web.preview('http://c.example/'))?['title'], 'C');
      expect(web.asked.last, 'https://c.example/x/i.png');
    });

    test('is read behind 5 of them, not behind 6', () async {
      for (var i = 0; i < 6; i++) {
        web.redirect('https://a.example/$i', '/${i + 1}');
      }
      web.page('https://a.example/6', '<title>A</title>');

      expect((await web.preview('https://a.example/1'))?['title'], 'A');
      web.asked.clear();
      expect(await web.preview('https://a.example/0'), isNull);
      expect(web.asked, hasLength(6));
    });

    test('ends at an address behind four others', () async {
      for (var i = 0; i < 4; i++) {
        web.redirect('https://a.example/$i', '/${i + 1}');
      }
      web
        ..redirect('https://a.example/4', 'http://127.0.0.1/a')
        ..page('http://127.0.0.1/a', '<title>A</title>');

      expect(await web.preview('https://a.example/0'), isNull);
      expect(web.asked, hasLength(5));
    });

    for (final (i, location) in [
      'http://127.0.0.1/a',
      'https://192.168.0.1/a',
      '//[::1]/a',
      'http://[64:ff9b::a00:1]/a',
      'http://2130706433/a',
      'http://user@localhost/a',
      'ftp://b.example/a',
      'http:///a',
      'http://[::1/a',
      addressOf('https://b.example/', longest + 1),
      // Too long only when it is seen from the page.
      addressOf('/', longest),
      // Short once it is seen from the page.
      '../' * (longest ~/ 2),
    ].indexed) {
      test('ends at address ${i + 1}', () async {
        web
          ..redirect(link, 'https://b.example/x/')
          ..redirect('https://b.example/x/', location);
        for (final last in [
          location,
          'https://[::1]/a',
          'https://b.example/',
          'https://b.example$location',
        ]) {
          web.page(last, '<title>A</title>');
        }

        expect(await web.preview(link), isNull);
        expect(web.asked, [link, 'https://b.example/x/']);
      });
    }
  });

  group('a picture behind redirects', () {
    const picture = 'https://a.example/0';
    setUp(() => web.page(link, og('title', 'A') + og('image', picture)));

    test('is asked for behind 3 of them, not behind 4', () async {
      for (var i = 0; i < 4; i++) {
        web.redirect('https://a.example/$i', '/${i + 1}');
      }
      await web.preview(link);
      expect(web.asked.last, 'https://a.example/3');
      expect(web.asked, hasLength(5));
    });

    for (final (i, location) in [
      'https://127.0.0.1/a',
      'http://a.example/2',
    ].indexed) {
      test('ends at address ${i + 1}', () async {
        web
          ..redirect(picture, '/1')
          ..redirect('https://a.example/1', location);
        expect((await web.preview(link))?['title'], 'A');
        expect(web.asked, [link, picture, 'https://a.example/1']);
      });
    }

    test('is read up to 2 MB', () async {
      final taken = web.bytes(
        picture,
        Uint8List(3 * 1024 * 1024),
        type: 'image/png',
        pieceBytes: 1024,
      );
      await web.preview(link);
      expect(taken(), 2 * 1024 + 1);
    });
  });

  // YouTube often answers a page with a bot check: no tags, no picture, and
  // the title " - YouTube". Its card address (oEmbed) answers every time.
  group('a YouTube link', () {
    const video = 'https://www.youtube.com/watch?v=abc';
    const picture = 'https://i.ytimg.com/vi/abc/hqdefault.jpg';
    const botCheck = '<title> - YouTube</title>';
    final tags =
        og('title', 'A channel') + og('image', 'https://yt3.ggpht.com/a.jpg');

    String cardAddress(String link) =>
        'https://www.youtube.com/oembed?format=json&url='
        '${Uri.encodeComponent(link)}';

    /// The card address answers [card] about [link], the page [page].
    void answers(String link, Object? card, String page) => web
      ..page(cardAddress(link), jsonEncode(card), type: 'application/json')
      ..page(link, page);

    for (final link in [
      video,
      'https://youtube.com/shorts/abc',
      'https://m.youtube.com/watch?v=abc',
      'https://music.youtube.com/watch?v=abc&list=x',
      'https://youtu.be/abc?t=42',
    ]) {
      test('gets its card from the card address: $link', () async {
        answers(link, {
          'title': "Don't &amp; stop",
          'thumbnail_url': picture,
        }, '');

        expect(await web.preview('see $link'), {
          'url': link,
          'title': "Don't &amp; stop", // JSON holds letters, never codes
          'img': null,
        });
        expect(web.asked, [cardAddress(link), picture]);
      });
    }

    for (final (what, card) in <(String, Object?)>[
      ('no title', {'thumbnail_url': picture}),
      ('no picture', {'title': 'A'}),
      ('a title that is no text', {'title': 7, 'thumbnail_url': picture}),
      ('nothing', null),
      ('a list', <String>['A']),
      (
        'a picture at an address that is left out',
        {'title': 'A', 'thumbnail_url': 'https://127.0.0.1/a.jpg'},
      ),
    ]) {
      test('gets its card from the page: $what', () async {
        answers(video, card, tags);

        expect((await web.preview(video))?['title'], 'A channel');
        expect(web.asked, [
          cardAddress(video),
          video,
          'https://yt3.ggpht.com/a.jpg',
        ]);
      });
    }

    for (final (what, answer)
        in <(String, FutureOr<http.StreamedResponse> Function())>[
          (
            'not found (a channel)',
            () => http.StreamedResponse(const Stream.empty(), 404),
          ),
          (
            'no JSON',
            () => http.StreamedResponse(
              Stream.value(utf8.encode('<html>')),
              200,
            ),
          ),
          ('no connection', () => throw http.ClientException('reset')),
        ]) {
      test('gets its card from the page: $what', () async {
        web.page(video, tags);
        web.answers[cardAddress(video)] = answer;
        expect((await web.preview(video))?['title'], 'A channel');
      });
    }

    test('gets its card from behind redirects of the card address', () async {
      answers('https://youtu.be/new', {
        'title': 'A',
        'thumbnail_url': picture,
      }, tags);
      web.redirect(cardAddress(video), cardAddress('https://youtu.be/new'));
      expect((await web.preview(video))?['title'], 'A');
    });

    for (final (i, location) in [
      'https://127.0.0.1/oembed',
      // One that never ends: asked for 6 times.
      cardAddress(video),
    ].indexed) {
      test('gets its card from the page: redirect ${i + 1}', () async {
        web
          ..page(video, tags)
          ..page(
            'https://127.0.0.1/oembed',
            jsonEncode({'title': 'A', 'thumbnail_url': picture}),
            type: 'application/json',
          )
          ..redirect(cardAddress(video), location);

        expect((await web.preview(video))?['title'], 'A channel');
        expect(web.asked, [
          for (var n = 0; n < (i == 0 ? 1 : 6); n++) cardAddress(video),
          video,
          'https://yt3.ggpht.com/a.jpg',
        ]);
      });
    }

    test('gets its card from an answer of up to 64 KB', () async {
      String answer(int length) {
        final card = {'title': 'A', 'thumbnail_url': picture, 'html': ''};
        final rest = length - jsonEncode(card).length;
        return jsonEncode({...card, 'html': 'x' * rest});
      }

      web
        ..page(video, tags)
        ..page(cardAddress(video), answer(64 * 1024), pieceBytes: 1000);
      expect((await web.preview(video))?['title'], 'A');
      web.page(cardAddress(video), answer(64 * 1024 + 1));
      expect((await web.preview(video))?['title'], 'A channel');
    });

    test('gets its card from the page: a long link', () async {
      // Short enough itself, but not in the card address.
      final link = '$video${'&' * 2000}';
      web.page(link, tags);
      expect((await web.preview(link))?['title'], 'A channel');
      expect(web.asked.first, link);
    });

    test('gets no card from the bot check', () async {
      web.page(video, botCheck);
      expect(await web.preview(video), isNull);
    });

    for (final signs in ['.', ')!', ",'*", '?:;', '…”’»', '),']) {
      test('is asked about without the signs behind it: $signs', () async {
        const link = 'https://youtu.be/a_b-_';
        web.page(link, tags);

        final card = await web.preview('see $link$signs');

        expect(card?['url'], '$link$signs');
        expect(web.asked.take(2), [cardAddress(link), link]);
      });
    }

    for (final written in ['$video#t=30', '$video.#t=30', '$video#t=30).']) {
      test('is asked about without the part from # on: $written', () async {
        web.page(video, tags);

        final card = await web.preview(written);

        expect(card?['url'], written);
        expect(web.asked.take(2), [cardAddress(video), video]);
      });
    }

    for (final link in [
      'https://notyoutube.com/a',
      'https://youtube.com.example.com/a',
      'https://youtu.be.example.com/a',
    ]) {
      test('is not a link to $link', () async {
        web.page(link, botCheck);
        expect((await web.preview(link))?['title'], '- YouTube');
        expect(web.asked, [link]);
      });
    }

    test('has a title of at most 200 characters, all of them whole', () async {
      final long = '${'A' * 199}😀';
      answers(video, {'title': long, 'thumbnail_url': picture}, '');
      expect((await web.preview(video))?['title'], '${'A' * 199}\uFFFD');
    });
  });

  group('waits', () {
    /// Runs [body] in fake time; `card()` is the answer once there is one.
    void inFakeTime(
      String link,
      void Function(
        FakeAsync clock,
        ({bool done, Map<String, String?>? card}) Function() answer,
      )
      body,
    ) => fakeAsync((clock) {
      var done = false;
      Map<String, String?>? card;
      unawaited(
        web.preview(link).then((c) {
          done = true;
          card = c;
        }),
      );
      body(clock, () => (done: done, card: card));
    });

    Future<http.StreamedResponse> later(
      Duration wait,
      http.StreamedResponse Function() answer,
    ) => Future.delayed(wait, answer);

    /// A page that has begun and never ends.
    http.StreamedResponse endless() => http.StreamedResponse(
      Stream.periodic(
        const Duration(milliseconds: 100),
        (i) => ascii.encode(i == 0 ? '<title>A</title>' : 'x'),
      ),
      200,
      headers: {'content-type': 'text/html'},
    );

    test('5 seconds for a page, all in all', () {
      web
        ..redirect('https://a.example/1', '/2')
        ..answers[link] = (() => later(
          const Duration(seconds: 2),
          () => http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': 'https://a.example/1'},
          ),
        ))
        ..answers['https://a.example/2'] = (() =>
            later(const Duration(seconds: 2), endless));

      inFakeTime(link, (clock, answer) {
        clock.elapse(const Duration(milliseconds: 4999));
        expect(answer().done, isFalse);
        expect(web.asked, hasLength(3));
        expect(web.clients.where((c) => c.closed), isEmpty);

        clock.elapse(const Duration(milliseconds: 1));
        expect(answer(), (done: true, card: null));
        expect(web.clients.where((c) => !c.closed), isEmpty);
      });
    });

    const video = 'https://youtu.be/abc';
    final cardAddress =
        'https://www.youtube.com/oembed?format=json&url='
        '${Uri.encodeComponent(video)}';

    test('2 seconds for the card address, then reads the page', () {
      web
        ..page(video, og('title', 'A') + og('image', 'https://a.example/i.png'))
        ..answers[cardAddress] = (() =>
            Completer<http.StreamedResponse>().future);

      inFakeTime(video, (clock, answer) {
        clock.elapse(const Duration(milliseconds: 1999));
        expect(web.asked, [cardAddress]);
        clock.elapse(const Duration(milliseconds: 1));
        expect(answer().card?['title'], 'A');
        expect(web.clients.where((c) => !c.closed), isEmpty);
      });
    });

    test('5 seconds for a YouTube link, card address and page', () {
      web
        ..answers[cardAddress] = endless
        ..answers[video] = endless;

      inFakeTime(video, (clock, answer) {
        clock.elapse(const Duration(milliseconds: 4999));
        expect(web.asked, [cardAddress, video]);
        expect(answer().done, isFalse);
        clock.elapse(const Duration(milliseconds: 1));
        expect(answer(), (done: true, card: null));
        expect(web.clients.where((c) => !c.closed), isEmpty);
      });
    });

    test('3 seconds more for the picture', () {
      web
        ..page(link, og('title', 'A') + og('image', '/i.png'))
        ..answers['https://example.com/i.png'] = (() =>
            Completer<http.StreamedResponse>().future);

      inFakeTime(link, (clock, answer) {
        clock.elapse(const Duration(milliseconds: 2999));
        expect(web.asked, hasLength(2));
        expect(answer().done, isFalse);
        clock.elapse(const Duration(milliseconds: 1));
        expect(answer().card, {'url': link, 'title': 'A', 'img': null});
        expect(web.clients.where((c) => !c.closed), isEmpty);
      });
    });

    test('no longer than it reads', () async {
      expect(await titleOf('<title>A</title>'), 'A');
      expect(web.clients.where((c) => !c.closed), isEmpty);
    });
  });

  test('writes no address', () async {
    final lines = <String?>[];
    final print = debugPrint;
    addTearDown(() => debugPrint = print);
    debugPrint = (line, {wrapWidth}) => lines.add(line);
    const picture = 'https://a.example/i.png';
    for (final address in [link, picture]) {
      web.answers[address] = () =>
          throw http.ClientException('reset', Uri.parse(address));
    }

    await web.preview(link);
    web.page(link, og('image', picture));
    await web.preview(link);

    expect(lines, hasLength(2));
    expect(lines.join(), isNot(contains('example')));
  });

  // The whole way of a message, from the composer to the friend.
  group('a text with a link is sent', () {
    const bob = 2;
    const chat = 10;

    for (final (what, answer)
        in <(String, FutureOr<http.StreamedResponse> Function()?)>[
          ('a page that is not there', null),
          ('no connection', () => throw http.ClientException('reset')),
          (
            'half a page',
            () => http.StreamedResponse(
              Stream.error(http.ClientException('reset')),
              200,
              headers: {'content-type': 'text/html'},
            ),
          ),
          ('no answer', () => Completer<http.StreamedResponse>().future),
        ]) {
      test('without a card: $what', () {
        fakeAsync((clock) {
          MessagingShell? shell;
          unawaited(MessagingShell.start().then((s) => shell = s));
          clock.elapse(const Duration(seconds: 1));
          unawaited((shell!..friend(bob, chat: chat)).openChat(chat));
          clock.elapse(const Duration(seconds: 1));
          if (answer != null) web.answers[link] = answer;

          web.run(() => shell!.messaging.sendMessage('look $link'));
          clock.elapse(const Duration(seconds: 6));

          expect(web.asked, [link]);
          expect(shell!.sentTo(bob), ['look $link']);
          shell!.dispose();
        });
      });
    }
  });
}
