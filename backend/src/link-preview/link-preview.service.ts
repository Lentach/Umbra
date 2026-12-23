import { Injectable, Logger } from '@nestjs/common';
import { decode } from 'html-entities';
import { lookup as dnsLookup } from 'node:dns';
import type { LookupFunction } from 'node:net';
import { isIP } from 'node:net';
import { Agent, fetch as undiciFetch } from 'undici';

// ---------------------------------------------------------------------------
// SSRF defence: every outbound hostname is validated at two layers.
//  1. URL-literal layer: WHATWG URL normalizes exotic IPv4 spellings
//     (decimal `2130706433`, hex `0x7f000001`, octal `0177.0.0.1`) into dotted
//     quads, so `isPrivateIp` on the parsed hostname catches them all.
//  2. DNS layer (resolve-and-pin): the undici Agent below runs a custom
//     `lookup` at CONNECT time — the very addresses the socket will dial are
//     validated, and a hostname whose DNS answer includes ANY private address
//     is refused. Because validation and connection use the same resolution,
//     DNS-rebinding (public answer during a pre-check, private answer during
//     connect) cannot bypass it.
// ---------------------------------------------------------------------------

function ipv4ToBytes(ip: string): number[] | null {
  const parts = ip.split('.');
  if (parts.length !== 4) return null;
  const bytes: number[] = [];
  for (const part of parts) {
    if (!/^\d{1,3}$/.test(part)) return null;
    const n = Number(part);
    if (n > 255) return null;
    bytes.push(n);
  }
  return bytes;
}

function ipv6ToBytes(ip: string): number[] | null {
  const zoneIdx = ip.indexOf('%');
  if (zoneIdx !== -1) ip = ip.slice(0, zoneIdx);
  const halves = ip.split('::');
  if (halves.length > 2) return null;

  const parseGroups = (s: string): number[] | null => {
    if (s === '') return [];
    const groups: number[] = [];
    for (const g of s.split(':')) {
      if (g.includes('.')) {
        // Embedded IPv4 tail, e.g. ::ffff:127.0.0.1
        const v4 = ipv4ToBytes(g);
        if (!v4) return null;
        groups.push((v4[0] << 8) | v4[1], (v4[2] << 8) | v4[3]);
      } else {
        if (!/^[0-9a-f]{1,4}$/i.test(g)) return null;
        groups.push(parseInt(g, 16));
      }
    }
    return groups;
  };

  const left = parseGroups(halves[0]);
  const right = halves.length === 2 ? parseGroups(halves[1]) : [];
  if (!left || !right) return null;
  const fill = 8 - left.length - right.length;
  if (halves.length === 2 ? fill < 1 : fill !== 0) return null;
  const groups =
    halves.length === 2
      ? [...left, ...new Array<number>(fill).fill(0), ...right]
      : left;
  if (groups.length !== 8) return null;
  const bytes: number[] = [];
  for (const g of groups) bytes.push(g >> 8, g & 0xff);
  return bytes;
}

function isPrivateV4Bytes(b: number[]): boolean {
  if (b[0] === 0) return true; // 0.0.0.0/8 "this network"
  if (b[0] === 10) return true; // 10/8 RFC 1918
  if (b[0] === 100 && (b[1] & 0xc0) === 64) return true; // 100.64/10 CGNAT
  if (b[0] === 127) return true; // loopback
  if (b[0] === 169 && b[1] === 254) return true; // link-local / cloud metadata
  if (b[0] === 172 && (b[1] & 0xf0) === 16) return true; // 172.16/12 RFC 1918
  if (b[0] === 192 && b[1] === 0 && b[2] === 0) return true; // 192.0.0/24 IETF
  if (b[0] === 192 && b[1] === 168) return true; // 192.168/16 RFC 1918
  if (b[0] === 198 && (b[1] & 0xfe) === 18) return true; // 198.18/15 benchmark
  if (b[0] >= 224) return true; // multicast + reserved + broadcast
  return false;
}

/** True when `ip` is a syntactically valid IP that must never be fetched. */
export function isPrivateIp(ip: string): boolean {
  const family = isIP(ip);
  if (family === 4) {
    const b = ipv4ToBytes(ip);
    return b ? isPrivateV4Bytes(b) : true;
  }
  if (family === 6) {
    const b = ipv6ToBytes(ip);
    if (!b) return true;
    // IPv4-mapped ::ffff:0:0/96 — validate the embedded IPv4
    if (
      b.slice(0, 10).every((x) => x === 0) &&
      b[10] === 0xff &&
      b[11] === 0xff
    ) {
      return isPrivateV4Bytes(b.slice(12));
    }
    // NAT64 well-known prefix 64:ff9b::/96 — validate the embedded IPv4
    if (
      b[0] === 0x00 &&
      b[1] === 0x64 &&
      b[2] === 0xff &&
      b[3] === 0x9b &&
      b.slice(4, 12).every((x) => x === 0)
    ) {
      return isPrivateV4Bytes(b.slice(12));
    }
    // :: (unspecified) and ::1 (loopback)
    if (b.slice(0, 15).every((x) => x === 0) && b[15] <= 1) return true;
    if ((b[0] & 0xfe) === 0xfc) return true; // fc00::/7 ULA
    if (b[0] === 0xfe && (b[1] & 0xc0) === 0x80) return true; // fe80::/10 link-local
    return false;
  }
  return false; // not an IP literal — DNS layer decides
}

/** True when the (already URL-normalized) hostname must never be fetched. */
function isBlockedHostname(hostname: string): boolean {
  // Node's URL parser wraps IPv6 addresses in brackets (e.g. '[::1]')
  const host = hostname.startsWith('[') ? hostname.slice(1, -1) : hostname;
  if (isIP(host)) return isPrivateIp(host);
  const lower = host.toLowerCase();
  return lower === 'localhost' || lower.endsWith('.localhost');
}

/** The longest address this service handles; real ones stay well below it. */
export const MAX_URL_LENGTH = 4096;

/** Every address goes through here: null when it is no URL, or too long. */
function parseUrl(url: string, base?: string): URL | null {
  return url.length <= MAX_URL_LENGTH ? URL.parse(url, base) : null;
}

/** True only for safe HTTPS URLs pointing to public hosts */
function isSafeImageUrl(url: string): boolean {
  const parsed = parseUrl(url);
  return parsed?.protocol === 'https:' && !isBlockedHostname(parsed.hostname);
}

/** True only for http(s) URLs whose host is public — gates every fetch hop. */
function isFetchableUrl(url: string): boolean {
  const parsed = parseUrl(url);
  return (
    (parsed?.protocol === 'http:' || parsed?.protocol === 'https:') &&
    !isBlockedHostname(parsed.hostname)
  );
}

/**
 * DNS lookup used by the outbound Agent at connect time. Resolves ALL
 * addresses and refuses the connection when any answer is private — the
 * socket then dials only addresses this function returned (resolve-and-pin).
 * Exported for tests.
 */
export function ssrfSafeLookup(
  hostname: string,
  options: { all?: boolean } & Record<string, unknown>,
  callback: (
    err: NodeJS.ErrnoException | null,
    address?: string | { address: string; family: number }[],
    family?: number,
  ) => void,
): void {
  dnsLookup(hostname, { ...options, all: true }, (err, addresses) => {
    if (err) return callback(err);
    const list = Array.isArray(addresses) ? addresses : [];
    if (list.length === 0) {
      const e: NodeJS.ErrnoException = new Error(
        `No address records for ${hostname}`,
      );
      e.code = 'ENOTFOUND';
      return callback(e);
    }
    if (list.some((a) => isPrivateIp(a.address))) {
      const e: NodeJS.ErrnoException = new Error(
        `Refusing to connect: ${hostname} resolves to a private address`,
      );
      e.code = 'ECONNREFUSED';
      return callback(e);
    }
    if (options?.all) return callback(null, list);
    callback(null, list[0].address, list[0].family);
  });
}

// net's LookupFunction type demands a mandatory address arg in the callback;
// our implementation follows the (options.all ? addresses[] : address, family)
// contract the socket actually invokes — the shape is unexpressible verbatim.
const pinnedLookup = ssrfSafeLookup as unknown as LookupFunction;

const ssrfSafeAgent = new Agent({ connect: { lookup: pinnedLookup } });

/** fetch that can only connect to publicly-routable addresses. Exported so a
 *  test can drive it end-to-end and prove undici actually honors the pinned
 *  DNS lookup (a fail-open would otherwise pass a lookup-only unit test). */
export const ssrfSafeFetch: typeof fetch = ((input: string, init: object) =>
  undiciFetch(input, {
    ...init,
    dispatcher: ssrfSafeAgent,
  })) as unknown as typeof fetch;

const MAX_REDIRECTS = 5;

/** One step inside a tag: a name with its quoted value, what lies between, or the end. */
const TAG_TOKEN = /([^\s/>="']+)(?:=(?:"([^"]*)"|'([^']*)'))?|[\s/="']+|>/y;

/**
 * The first filled `og:title` and `og:image` of the page. Reads it once from
 * front to back: a tag is walked to its end, and the search goes on from there.
 */
function readOgTags(html: string): { title?: string; image?: string } {
  const found: { title?: string; image?: string } = {};
  const tagStart = /<meta(?=[\s/])/gi;
  while (tagStart.exec(html)) {
    let property: string | undefined;
    let content: string | undefined;
    TAG_TOKEN.lastIndex = tagStart.lastIndex;
    for (
      let token = TAG_TOKEN.exec(html);
      token && token[0] !== '>';
      token = TAG_TOKEN.exec(html)
    ) {
      tagStart.lastIndex = TAG_TOKEN.lastIndex;
      const name = token[1]?.toLowerCase();
      const value = token[2] ?? token[3];
      if (name === 'property') property ??= value?.toLowerCase();
      else if (name === 'content') content ??= value;
    }
    if (!content) continue;
    if (property === 'og:title') found.title ??= content;
    else if (property === 'og:image') found.image ??= content;
    if (found.title && found.image) break;
  }
  return found;
}

/** The text of the first `<title>` that holds text and nothing else. */
function readTitleTag(html: string): string | null {
  const tagStart = /<title/gi;
  while (tagStart.exec(html)) {
    const open = html.indexOf('>', tagStart.lastIndex);
    const close = html.indexOf('<', open + 1);
    if (open === -1 || close === -1) return null;
    const text = html.slice(open + 1, close);
    if (text && /^<\/title>/i.test(html.slice(close, close + 8))) return text;
    tagStart.lastIndex = close;
  }
  return null;
}

/** One pass over every HTML code that ends in `;`; other text stays. */
const HTML_CODES = { level: 'html5', scope: 'strict' } as const;

interface Card {
  title: string | null;
  imageUrl: string | null;
}

/**
 * [text] as a title. Through a Buffer: half a character (`&#xD800;`, an emoji
 * cut at the 200th) becomes U+FFFD. The app cannot draw a text that holds one.
 */
function toTitle(text: string): string {
  return Buffer.from(text.trim().substring(0, 200)).toString();
}

function parseOgMeta(html: string, pageUrl: string): Card {
  const og = readOgTags(html);
  const title = og.title ?? readTitleTag(html);
  const rawImageUrl = og.image ? decode(og.image, HTML_CODES) : null;

  const resolved = rawImageUrl?.startsWith('http')
    ? rawImageUrl
    : rawImageUrl && parseUrl(rawImageUrl.trim(), pageUrl)?.href;
  const imageUrl = resolved && isSafeImageUrl(resolved) ? resolved : null;

  return { title: title ? toTitle(decode(title, HTML_CODES)) : null, imageUrl };
}

const YOUTUBE = /^((www|m|music)\.)?youtube\.com$|^youtu\.be$/;

/** What follows a link in a sentence. No YouTube link ends in one of these. */
const AFTER_A_LINK = ".,;:!?)'*…”’»";

/** YouTube's address for link cards (oEmbed): a small JSON about a link. */
const YOUTUBE_CARD = 'https://www.youtube.com/oembed?format=json&url=';

/** That JSON has less than 1 KB and comes within 0.1 s. */
const MAX_CARD_BYTES = 64 * 1024;
const CARD_TIMEOUT_MS = 2000;

/** How much of a page is read at most. YouTube's tags end near 880,000. */
const MAX_PAGE_BYTES = 1_000_000;

/** The largest og:image the server downloads for a web sender (C1). */
export const MAX_IMAGE_BYTES = 512 * 1024;

/** How long the og:image download may take, on top of the page's 5 s. */
const IMAGE_TIMEOUT_MS = 5000;

export interface LinkPreview {
  url: string;
  title: string | null;
  /** Kept for web clients ≤0.2.88; new clients never send it on. */
  imageUrl: string | null;
  /**
   * The validated og:image itself, base64 (C1): the web client scales it
   * into the envelope's `img` thumbnail so no receiver ever fetches it.
   * Absent when there is no image or it could not be fetched safely.
   */
  imageData?: string;
}

@Injectable()
export class LinkPreviewService {
  private readonly logger = new Logger(LinkPreviewService.name);

  /**
   * Outbound fetch. Public only as a test-injection seam; production always
   * keeps the default, which routes through the pinned-DNS SSRF agent.
   */
  fetchImpl: typeof fetch = ssrfSafeFetch;

  /**
   * GET [startUrl] following redirects manually so every hop is
   * SSRF-validated by [isAllowed]. fetch's own `redirect: 'follow'` would
   * silently chase a 3xx into a private/metadata host without re-checking
   * it — the classic open-redirect SSRF bypass. Hostname literals are
   * checked here; hostnames that RESOLVE to private addresses are refused by
   * ssrfSafeLookup at connect time (DNS pinned). Null on a non-2xx final
   * answer, a bad Location or too many redirects.
   */
  private async fetchFollowingRedirects(
    startUrl: string,
    isAllowed: (url: string) => boolean,
    signal: AbortSignal,
  ): Promise<{ response: Response; finalUrl: string } | null> {
    let currentUrl = startUrl;
    for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
      if (!isAllowed(currentUrl)) return null;

      const response = await this.fetchImpl(currentUrl, {
        signal,
        redirect: 'manual',
        headers: { 'User-Agent': 'Mozilla/5.0 (compatible; ChatBot/1.0)' },
      });

      if (response.status >= 300 && response.status < 400) {
        const location = response.headers.get('location');
        if (!location) return null;
        const next = parseUrl(location, currentUrl);
        if (!next) return null;
        currentUrl = next.href;
        continue; // re-validated at the top of the loop before the next fetch
      }

      if (!response.ok) return null;
      return { response, finalUrl: currentUrl };
    }
    return null; // too many redirects
  }

  /**
   * The og:image at [imageUrl], base64, or null: HTTPS and non-private on
   * every hop, `image/*` only, at most [MAX_IMAGE_BYTES] (streamed, aborted
   * past the cap), within [IMAGE_TIMEOUT_MS]. Never throws.
   */
  async fetchImage(imageUrl: string): Promise<string | null> {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), IMAGE_TIMEOUT_MS);
    try {
      const fetched = await this.fetchFollowingRedirects(
        imageUrl,
        isSafeImageUrl,
        controller.signal,
      );
      if (!fetched) return null;
      const { response } = fetched;
      const contentType = (
        response.headers.get('content-type') ?? ''
      ).toLowerCase();
      if (!contentType.trim().startsWith('image/')) return null;
      const declared = Number(response.headers.get('content-length'));
      if (Number.isFinite(declared) && declared > MAX_IMAGE_BYTES) return null;

      const image = await this.readBody(response, MAX_IMAGE_BYTES);
      return image && image.toString('base64');
    } catch (err) {
      const reason = err instanceof Error ? err.message : String(err);
      this.logger.debug(`Link preview image fetch failed: ${reason}`);
      return null;
    } finally {
      clearTimeout(timeout);
    }
  }

  /** The whole body, or null when it is longer than [max] bytes. */
  private async readBody(
    response: Response,
    max: number,
  ): Promise<Buffer | null> {
    const reader = response.body?.getReader();
    if (!reader) return null;
    const chunks: Uint8Array[] = [];
    let total = 0;
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > max) {
        reader.cancel().catch(() => undefined);
        return null;
      }
      chunks.push(value);
    }
    return Buffer.concat(chunks);
  }

  /**
   * The card of a YouTube link. YouTube often answers a page with a bot check
   * that has no tags and the title " - YouTube"; its card address answers every
   * time, but does not know channels. So the page comes second, and counts only
   * with a picture.
   */
  private async readYouTubeCard(
    url: string,
    signal: AbortSignal,
  ): Promise<Card | null> {
    let end = url.length;
    while (AFTER_A_LINK.includes(url[end - 1])) end--;
    const link = url.slice(0, end);

    const card = await this.askYouTube(link);
    if (card) return card;
    const page = await this.readPage(link, signal);
    return page?.imageUrl ? page : null;
  }

  /** What the card address says about [url], or null. Never throws. */
  private async askYouTube(url: string): Promise<Card | null> {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), CARD_TIMEOUT_MS);
    try {
      const fetched = await this.fetchFollowingRedirects(
        YOUTUBE_CARD + encodeURIComponent(url),
        isFetchableUrl,
        controller.signal,
      );
      const body =
        fetched && (await this.readBody(fetched.response, MAX_CARD_BYTES));
      if (!body) return null;
      const card = JSON.parse(body.toString()) as Record<string, unknown>;
      const { title, thumbnail_url: imageUrl } = card;
      return typeof title === 'string' &&
        typeof imageUrl === 'string' &&
        isSafeImageUrl(imageUrl)
        ? { title: toTitle(title), imageUrl }
        : null;
    } catch {
      return null;
    } finally {
      clearTimeout(timeout);
    }
  }

  private async readPage(
    url: string,
    signal: AbortSignal,
  ): Promise<Card | null> {
    const fetched = await this.fetchFollowingRedirects(
      url,
      isFetchableUrl,
      signal,
    );
    if (!fetched) return null;
    const { response, finalUrl } = fetched;

    const contentType = response.headers.get('content-type') ?? '';
    if (!contentType.includes('text/html')) return null;

    // Read until </head> if a title came before it, else on to the end of the
    // page or MAX_PAGE_BYTES: some pages put their tags behind the head.
    const reader = response.body?.getReader();
    if (!reader) return null;
    const pieces: string[] = [];
    let tail = ''; // `</head>` may lie across two pieces
    let headEnded = false;
    let totalBytes = 0;
    const decoder = new TextDecoder();
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      totalBytes += value.byteLength;
      const piece = decoder.decode(value, { stream: true });
      pieces.push(piece);
      if (!headEnded) {
        const latest = tail + piece;
        tail = latest.slice(-6);
        headEnded = latest.includes('</head>');
        if (headEnded) {
          // Only here, not at every piece: that would read it all each time.
          const text = pieces.join('');
          const head = text.slice(0, text.indexOf('</head>'));
          if (parseOgMeta(head, finalUrl).title) break;
        }
      }
      if (totalBytes > MAX_PAGE_BYTES) break;
    }
    reader.cancel();

    const page = parseOgMeta(pieces.join(''), finalUrl);
    return page.title || page.imageUrl ? page : null;
  }

  async fetchPreview(text: string): Promise<LinkPreview | null> {
    const startUrl = text.match(/https?:\/\/[^\s<>"{}|\\^`[\]]+/i)?.[0] ?? null;
    if (!startUrl) return null;

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 5000);
    let card: Card | null;
    try {
      card = YOUTUBE.test(parseUrl(startUrl)?.hostname ?? '')
        ? await this.readYouTubeCard(startUrl, controller.signal)
        : await this.readPage(startUrl, controller.signal);
    } catch (err) {
      this.logger.debug(
        `Link preview fetch failed for ${startUrl}: ${err.message}`,
      );
      return null;
    } finally {
      clearTimeout(timeout);
    }

    if (!card) return null;

    const imageData = card.imageUrl
      ? await this.fetchImage(card.imageUrl)
      : null;
    // Preview is for the link as written in the message (startUrl).
    return {
      url: startUrl,
      ...card,
      ...(imageData ? { imageData } : {}),
    };
  }
}
