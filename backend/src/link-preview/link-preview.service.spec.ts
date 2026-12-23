import { LinkPreviewService, MAX_URL_LENGTH } from './link-preview.service';

describe('LinkPreviewService', () => {
  let service: LinkPreviewService;
  let fetchMock: jest.Mock;

  beforeEach(() => {
    service = new LinkPreviewService();
    fetchMock = jest.fn();
    service.fetchImpl = fetchMock as unknown as typeof fetch;
  });

  function mockFetchResponse(html: string, ok = true, pieceBytes = Infinity) {
    const bytes = new TextEncoder().encode(html);
    const chunks: Uint8Array[] = [];
    for (let at = 0; at < bytes.length; at += pieceBytes) {
      chunks.push(bytes.subarray(at, at + pieceBytes));
    }
    let readIndex = 0;
    const piecesRead = () => readIndex;
    fetchMock.mockResolvedValue({
      status: ok ? 200 : 500,
      ok,
      headers: {
        get: (key: string) => (key === 'content-type' ? 'text/html' : null),
      },
      body: {
        getReader: () => ({
          read: () => {
            if (readIndex < chunks.length) {
              const value = chunks[readIndex++];
              return Promise.resolve({ done: false, value });
            }
            return Promise.resolve({ done: true, value: new Uint8Array(0) });
          },
          cancel: jest.fn(),
        }),
      },
    });
    return piecesRead;
  }

  describe('fetchPreview', () => {
    it('returns null when text has no URL', async () => {
      const result = await service.fetchPreview('hello world');
      expect(result).toBeNull();
      expect(fetchMock).not.toHaveBeenCalled();
    });

    it('extracts title and imageUrl from og:meta', async () => {
      const html =
        '<head><meta property="og:title" content="Test Page"/><meta property="og:image" content="https://example.com/img.png"/></head>';
      mockFetchResponse(html);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result).toEqual({
        url: 'https://example.com/page',
        title: 'Test Page',
        imageUrl: 'https://example.com/img.png',
      });
      expect(fetchMock).toHaveBeenCalledWith(
        'https://example.com/page',
        expect.objectContaining({
          headers: { 'User-Agent': 'Mozilla/5.0 (compatible; ChatBot/1.0)' },
        }),
      );
    });

    it('resolves relative og:image URL against page URL', async () => {
      const html =
        '<head><meta property="og:title" content="Rel"/><meta property="og:image" content="/images/thumb.png"/></head>';
      mockFetchResponse(html);

      const result = await service.fetchPreview('https://example.com/article');

      expect(result?.imageUrl).toBe('https://example.com/images/thumb.png');
    });

    it('rejects http og:image (SSRF protection)', async () => {
      const html =
        '<head><meta property="og:title" content="X"/><meta property="og:image" content="http://evil.com/img.png"/></head>';
      mockFetchResponse(html);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.imageUrl).toBeNull();
      expect(result?.title).toBe('X');
    });

    it('rejects private IP in og:image (SSRF protection)', async () => {
      const html =
        '<head><meta property="og:title" content="X"/><meta property="og:image" content="https://192.168.1.1/img.png"/></head>';
      mockFetchResponse(html);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.imageUrl).toBeNull();
    });

    it('returns null when response is not ok', async () => {
      mockFetchResponse('<head></head>', false);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result).toBeNull();
    });

    it('returns null when content-type is not text/html', async () => {
      fetchMock.mockResolvedValue({
        status: 200,
        ok: true,
        headers: { get: () => 'application/json' },
        body: {
          getReader: () => ({
            read: () =>
              Promise.resolve({ done: true, value: new Uint8Array(0) }),
            cancel: jest.fn(),
          }),
        },
      });

      const result = await service.fetchPreview('https://example.com/api');

      expect(result).toBeNull();
    });

    it('extracts title from <title> when og:title missing', async () => {
      const html = '<head><title>Fallback Title</title></head>';
      mockFetchResponse(html);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe('Fallback Title');
      expect(result?.imageUrl).toBeNull();
    });

    it('returns null when neither title nor imageUrl present', async () => {
      const html = '<head><meta name="other" content="x"/></head>';
      mockFetchResponse(html);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result).toBeNull();
    });

    const og = (name: string, value: string) =>
      `<meta property="og:${name}" content="${value}">`;

    // [what the page holds, the page, the title, the image]
    const pages: [string, string, string | null, string | null][] = [
      ['property first', og('title', 'A'), 'A', null],
      ['content first', '<meta content="A" property="og:title">', 'A', null],
      ['single quotes', "<meta property='og:title' content='A'>", 'A', null],
      ['a > in the value', og('title', 'A > B'), 'A > B', null],
      ['a < in the value', og('title', 'I <3 B'), 'I <3 B', null],
      [
        'a < in the value, content first',
        '<meta content="I <3 B" property="og:title">',
        'I <3 B',
        null,
      ],
      [
        'upper case',
        '<META PROPERTY="OG:TITLE" CONTENT="A"></HEAD>',
        'A',
        null,
      ],
      [
        'a tag over several lines, closed with a slash',
        '<meta\n  property="og:title"\n\tcontent="A"\n/>',
        'A',
        null,
      ],
      [
        'other attributes around them',
        '<meta data-rh="true" property="og:title" id=x content="A" lang="pl">',
        'A',
        null,
      ],
      [
        'no space after a value',
        '<meta id="x"property="og:title" content="A">',
        'A',
        null,
      ],
      ['two og:title tags', og('title', 'A') + og('title', 'B'), 'A', null],
      [
        'an empty og:title, then a filled one',
        og('title', '') + og('title', 'B'),
        'B',
        null,
      ],
      [
        'an empty og:title, then a title',
        og('title', '') + '<title>B</title>',
        'B',
        null,
      ],
      [
        'a title before og:title',
        '<title>B</title>' + og('title', 'A'),
        'A',
        null,
      ],
      ['a title with attributes', '<TITLE lang="pl">A</TITLE>', 'A', null],
      [
        'an empty title, then a filled one',
        '<title></title><title>B</title>',
        'B',
        null,
      ],
      [
        'a title that holds a tag',
        '<title>A<b>B</b></title><title>C</title>',
        'C',
        null,
      ],
      ['a title without an end', '<title>A', null, null],
      [
        'the image before the title',
        og('image', 'https://a.example/i.png') + og('title', 'A'),
        'A',
        'https://a.example/i.png',
      ],
      [
        'two og:image tags',
        og('image', 'https://a.example/1.png') +
          og('image', 'https://a.example/2.png') +
          og('title', 'A'),
        'A',
        'https://a.example/1.png',
      ],
      [
        'a tag that has both attributes twice',
        '<meta property="og:title" property="og:image" content="A" content="B">',
        'A',
        null,
      ],
      [
        'a tag whose name only begins with meta',
        '<metadata property="og:title" content="X"></metadata><title>A</title>',
        'A',
        null,
      ],
      [
        'a relative image, content first',
        '<meta content="/i.png" property="og:image">' + og('title', 'A'),
        'A',
        'https://example.com/i.png',
      ],
      [
        'og names it does not read',
        og('title:alt', 'X') + og('image:width', '5') + og('title', 'A'),
        'A',
        null,
      ],
      [
        'the property outside a tag',
        '<meta name="x"> property="og:title" content="X"> <title>A</title>',
        'A',
        null,
      ],
    ];

    test.each(pages)('reads %s', async (_what, html, title, imageUrl) => {
      mockFetchResponse(html);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title ?? null).toBe(title);
      expect(result?.imageUrl ?? null).toBe(imageUrl);
    });

    test.each([
      [
        'an apostrophe',
        `<meta property="og:title" content="Don't look up">`,
        "Don't look up",
      ],
      [
        'an apostrophe, content first',
        `<meta content="Don't look up" property="og:title">`,
        "Don't look up",
      ],
      [
        'double quotes in single ones',
        `<meta property='og:title' content='The "A"'>`,
        'The "A"',
      ],
    ])('keeps the whole title with %s', async (_what, html, title) => {
      mockFetchResponse(html);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe(title);
    });

    const filled = (unit: string, bytes: number) =>
      unit.repeat(Math.ceil(bytes / unit.length));

    // [the page, bytes per piece, the title]
    test.each([
      [filled('<meta ', 200_000), Infinity, null],
      [filled('<title', 400_000), Infinity, null],
      ['<meta ' + filled('property="og:title" ', 780_000), Infinity, null],
      [
        '<meta ' + filled('property="og:title" ', 780_000) + 'content="',
        Infinity,
        null,
      ],
      [
        `<script>${filled('var a = 1;\n', 700_000)}</script><title>A</title>`,
        8,
        'A',
      ],
      // No title when the head ends, so the reading goes on for a long time.
      [`</head>${filled('x', 980_000)}<title>A</title>`, 16, 'A'],
      [`${filled('</head>', 980_000)}<title>A</title>`, 16, 'A'],
    ] as [string, number, string | null][])(
      'reads large page %#',
      async (html, pieceBytes, title) => {
        mockFetchResponse(html, true, pieceBytes);

        const started = performance.now();
        const result = await service.fetchPreview('https://example.com/page');

        expect(performance.now() - started).toBeLessThan(1000);
        expect(result?.title ?? null).toBe(title);
      },
      60_000,
    );

    it('stops reading at the end of the head, also across two pieces', async () => {
      const head = '<head><title>A</title></head>';
      const piecesRead = mockFetchResponse(head + filled('x', 5000), true, 28); // "</head" and ">"

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe('A');
      expect(piecesRead()).toBe(2);
    });

    it('reads on after the end of a head without a title', async () => {
      const piecesRead = mockFetchResponse(
        '<head></head><title>A</title>' + filled('x', 5000),
        true,
        1000,
      );
      expect(
        (await service.fetchPreview('https://example.com/page'))?.title,
      ).toBe('A');
      expect(piecesRead()).toBe(6);
    });

    /** A page of 1.5 MB with each text at its byte. */
    const pageWith = (...texts: [number, string][]) =>
      texts
        .reduce((page, [at, text]) => page.padEnd(at, 'x') + text, '<head>')
        .padEnd(1_500_000, 'x');
    const video = pageWith(
      [838_500, '<title>A - YouTube</title>'],
      [839_000, og('title', 'A')],
      [840_600, og('image', 'https://a.example/i.png')],
      [848_700, '</head>'],
    );
    const channel = pageWith(
      [826_000, '</head>'],
      [880_200, '<title>A - YouTube</title>'],
      [880_700, og('title', 'A')],
      [881_100, og('image', 'https://a.example/i.png')],
    );

    test.each([
      ['a video', video, 16_384],
      ['a channel', channel, 16_384],
      // One piece holds the end of the head AND the title, but not the image.
      ['a channel in large pieces', channel, 110_100],
    ])('reads title and image of %s', async (_what, html, pieceBytes) => {
      mockFetchResponse(html, true, pieceBytes);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe('A');
      expect(result?.imageUrl).toBe('https://a.example/i.png');
    });

    test.each([
      ['a two-byte letter', 'ó'],
      ['an emoji', '😀'],
    ])('keeps %s that lies across two pieces', async (_what, letter) => {
      mockFetchResponse(og('title', letter), true, 1);

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe(letter);
    });

    describe.each([
      ['og:title', (title: string) => og('title', title)],
      ['title', (title: string) => `<title>${title}</title>`],
    ])('codes in %s', (_where, page) => {
      test.each([
        ['&#039;', "'"],
        ['&#x27;', "'"],
        ['&amp;', '&'],
        ['&quot;', '"'],
        ['&#8217;', '’'],
        ['&#146;', '’'],
        ['&oacute;', 'ó'],
        ['&amp;#039;', '&#039;'],
        ['&foo; &copy &amp;', '&foo; &copy &'],
      ])('reads %s as %s', async (code, letters) => {
        mockFetchResponse(page(`A${code}B`));

        const result = await service.fetchPreview('https://example.com/page');

        expect(result?.title).toBe(`A${letters}B`);
      });
    });

    it('fetches the image at the address without codes', async () => {
      mockFetchResponse(
        og('image', 'https://a.example/i.png?a=1&copy=2&amp;b=3'),
      );
      const image = 'https://a.example/i.png?a=1&copy=2&b=3';

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.imageUrl).toBe(image);
      expect(fetchMock).toHaveBeenLastCalledWith(image, expect.anything());
    });

    test.each([
      'https://127.0.0.&#49;/i.png',
      'https://&#108;ocalhost/i.png',
      '&#104;ttp://a.example/i.png',
    ])('refuses the image address %s', async (image) => {
      mockFetchResponse(og('title', 'A') + og('image', image));

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe('A');
      expect(result?.imageUrl).toBeNull();
      expect(fetchMock).toHaveBeenCalledTimes(1);
    });

    it('stops reading after 1 MB', async () => {
      const piecesRead = mockFetchResponse(
        '<title>A</title>' + filled('x', 2_000_000),
        true,
        100_000,
      );

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe('A');
      expect(piecesRead()).toBe(11);
    });

    it('cuts a title at 200 characters', async () => {
      mockFetchResponse(og('title', filled('a', 300)));

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe(filled('a', 200));
    });

    it('counts the 200 characters after the codes became letters', async () => {
      mockFetchResponse(og('title', '&#039;'.repeat(300)));

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe("'".repeat(200));
    });

    // The app cannot draw a text with half a character in it.
    test.each([
      ['a code for half a character', 'A&#xD800;B', 'A\uFFFDB'],
      [
        'an emoji cut at the 200th',
        filled('a', 199) + '😀',
        filled('a', 199) + '\uFFFD',
      ],
    ])('leaves no half behind: %s', async (_what, title, expected) => {
      mockFetchResponse(og('title', title));

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.title).toBe(expected);
    });

    const address = (start: string, length: number) =>
      start + filled('a', length - start.length);

    test.each([
      ['https://a.example/', 'takes', MAX_URL_LENGTH],
      ['https://a.example/', 'leaves out', MAX_URL_LENGTH + 1],
      ['/', 'leaves out', MAX_URL_LENGTH + 1],
    ])(
      'an image at %s…: %s one of %d characters',
      async (start, what, length) => {
        const image = address(start, length);
        mockFetchResponse(og('title', 'A') + og('image', image));

        const result = await service.fetchPreview('https://example.com/page');

        expect(result?.title).toBe('A');
        expect(result?.imageUrl).toBe(what === 'takes' ? image : null);
      },
    );

    it('measures an image address after the codes became letters', async () => {
      const image = address('https://a.example/?a&b', MAX_URL_LENGTH);
      mockFetchResponse(og('image', image.replaceAll('&', '&amp;')));

      const result = await service.fetchPreview('https://example.com/page');

      expect(result?.imageUrl).toBe(image);
    });

    it('fetches no link that is longer than an address may be', async () => {
      mockFetchResponse('<title>A</title>');
      const start = 'https://example.com/';

      expect(
        await service.fetchPreview(address(start, MAX_URL_LENGTH + 1)),
      ).toBeNull();
      expect(fetchMock).not.toHaveBeenCalled();
      expect(
        (await service.fetchPreview(address(start, MAX_URL_LENGTH)))?.title,
      ).toBe('A');
    });
  });

  // YouTube often answers a page with a bot check: no tags, no picture, and
  // the title " - YouTube". Its card address (oEmbed) answers every time.
  describe('a YouTube link', () => {
    const video = 'https://www.youtube.com/watch?v=abc';
    const picture = 'https://i.ytimg.com/vi/abc/hqdefault.jpg';
    const botCheck = '<title> - YouTube</title>';
    const tags =
      '<meta property="og:title" content="A channel">' +
      '<meta property="og:image" content="https://yt3.ggpht.com/a.jpg">';

    /** The card address answers [card] with [status], all else [page]. */
    function youTubeAnswers(card: unknown, page: string, status = 200) {
      fetchMock.mockImplementation((url: string) =>
        Promise.resolve(
          url.startsWith('https://www.youtube.com/oembed?')
            ? new Response(JSON.stringify(card), { status })
            : new Response(page, { headers: { 'content-type': 'text/html' } }),
        ),
      );
    }
    const fetched = () => fetchMock.mock.calls.map(([url]: [string]) => url);

    it.each([
      video,
      'https://youtube.com/shorts/abc',
      'https://m.youtube.com/watch?v=abc',
      'https://music.youtube.com/watch?v=abc&list=x',
      'https://youtu.be/abc?t=42',
    ])('gets its card from the card address: %s', async (link) => {
      youTubeAnswers({ title: "Don't &amp; stop", thumbnail_url: picture }, '');

      expect(await service.fetchPreview(`see ${link}`)).toEqual({
        url: link,
        title: "Don't &amp; stop", // JSON holds letters, never codes
        imageUrl: picture,
      });
      expect(fetched()).toEqual([
        `https://www.youtube.com/oembed?format=json&url=${encodeURIComponent(link)}`,
        picture,
      ]);
    });

    it.each([
      ['no title', { thumbnail_url: picture }],
      ['no picture', { title: 'A' }],
      ['a title that is no text', { title: 7, thumbnail_url: picture }],
      ['nothing', null],
      [
        'a picture at a private address',
        {
          title: 'A',
          thumbnail_url: 'https://127.0.0.1/a.jpg',
        },
      ],
      [
        'an answer without an end',
        {
          title: 'A'.repeat(70_000),
          thumbnail_url: picture,
        },
      ],
    ])('gets its card from the page: %s', async (_what, card) => {
      youTubeAnswers(card, tags);

      const result = await service.fetchPreview(video);

      expect(result?.title).toBe('A channel');
      expect(result?.imageUrl).toBe('https://yt3.ggpht.com/a.jpg');
    });

    it.each([
      [
        'not found (a channel)',
        () => new Response('Not Found', { status: 404 }),
      ],
      ['no JSON', () => new Response('<html>')],
      ['no connection', () => Promise.reject(new Error('reset'))],
    ])('gets its card from the page: %s', async (_what, answer) => {
      youTubeAnswers(null, tags);
      fetchMock.mockImplementationOnce(answer);
      expect((await service.fetchPreview(video))?.title).toBe('A channel');
    });

    it('waits 2 seconds for the card address, then reads the page', async () => {
      jest.useFakeTimers();
      try {
        youTubeAnswers(null, tags);
        fetchMock.mockImplementationOnce(
          (_url: string, { signal }: { signal: AbortSignal }) =>
            new Promise((_answer, reject) => {
              signal.onabort = () => reject(new Error('aborted'));
            }),
        );
        const result = service.fetchPreview(video);
        await jest.advanceTimersByTimeAsync(1999);
        expect(fetched()).toHaveLength(1);
        await jest.advanceTimersByTimeAsync(1);
        expect((await result)?.title).toBe('A channel');
      } finally {
        jest.useRealTimers();
      }
    });

    it('gets no card from the bot check', async () => {
      youTubeAnswers('Unauthorized', botCheck, 401);
      expect(await service.fetchPreview(video)).toBeNull();
    });

    it.each(['.', ')!', ",'*", '?:;', '…”’»'])(
      'is asked about without the signs after it in a sentence: %s',
      async (signs) => {
        youTubeAnswers('Not Found', tags, 404);
        const link = 'https://youtu.be/a_b-_';

        const result = await service.fetchPreview(`see ${link}${signs}`);

        expect(result?.url).toBe(link + signs);
        expect(fetched().slice(0, 2)).toEqual([
          `https://www.youtube.com/oembed?format=json&url=${encodeURIComponent(link)}`,
          link,
        ]);
      },
    );

    it.each(['https://notyoutube.com/a', 'https://youtube.com.example.com/a'])(
      'is not a link to %s',
      async (link) => {
        youTubeAnswers({ title: 'A', thumbnail_url: picture }, botCheck);
        expect((await service.fetchPreview(link))?.title).toBe('- YouTube');
        expect(fetched()).toEqual([link]);
      },
    );

    it('has a title of at most 200 characters, without half an emoji', async () => {
      const long = `${'A'.repeat(199)}\u{1F600}`;
      youTubeAnswers({ title: long, thumbnail_url: picture }, '');
      expect((await service.fetchPreview(video))?.title).toBe(
        `${'A'.repeat(199)}\uFFFD`,
      );
    });
  });
});
