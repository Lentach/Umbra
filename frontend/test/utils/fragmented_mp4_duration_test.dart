import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/utils/fragmented_mp4_duration.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> _u32(int v) => [v >> 24 & 255, v >> 16 & 255, v >> 8 & 255, v & 255];

List<int> _u64(int v) => [..._u32(v ~/ 0x100000000), ..._u32(v & 0xFFFFFFFF)];

List<int> _box(String type, List<int> body) => [
  ..._u32(body.length + 8),
  ...ascii.encode(type),
  ...body,
];

List<int> _full(String type, int version, int flags, List<int> body) =>
    _box(type, [version, ..._u32(flags).sublist(1), ...body]);

/// One fragment: its first sample's time and its sample durations.
typedef _Fragment = ({int start, List<int> durations});

/// A file laid out as Chrome's MediaRecorder writes `audio/mp4` (one AAC
/// track at 48 kHz, version-1 headers, `tfhd` default-base-is-moof, `tfdt`
/// v1, `trun` with per-sample durations and sizes) holding [fragments], its
/// header claiming [movie] ms (`mvhd`), [track] ms (`tkhd`) and [media]
/// samples (`mdhd`). [perSample] false: the `trun` names no durations and
/// the `tfhd` default does, the first fragment's first duration.
Uint8List _recording(
  List<_Fragment> fragments, {
  required int movie,
  required int track,
  required int media,
  bool perSample = true,
  bool withMehd = false,
  int version = 1,
  int? sampleCount,
  bool sizes = true,
}) {
  // Version 0 headers: 32-bit times and durations (`tkhd` duration at
  // body+20, timescales at body+12, `tfdt` 32-bit).
  List<int> time(int v) => version == 1 ? _u64(v) : _u32(v);
  final moov = _box('moov', [
    ..._full('mvhd', version, 0, [
      ...time(0),
      ...time(0),
      ..._u32(1000),
      ...time(movie),
      ...List.filled(80, 0),
    ]),
    ..._box('trak', [
      ..._full('tkhd', version, 3, [
        ...time(0),
        ...time(0),
        ..._u32(1),
        ..._u32(0),
        ...time(track),
        ...List.filled(52, 0),
      ]),
      ..._box('mdia', [
        ..._full('mdhd', version, 0, [
          ...time(0),
          ...time(0),
          ..._u32(48000),
          ...time(media),
          0x55,
          0xC4,
          0,
          0,
        ]),
      ]),
    ]),
    ..._box('mvex', [
      if (withMehd) ..._full('mehd', 1, 0, _u64(movie)),
      ..._full('trex', 0, 0, [
        ..._u32(1),
        ..._u32(1),
        ..._u32(0),
        ..._u32(0),
        ..._u32(0),
      ]),
    ]),
  ]);
  final defaultDuration = fragments.first.durations.first;
  return Uint8List.fromList([
    ..._box('ftyp', [...ascii.encode('mp42'), ..._u32(1)]),
    ...moov,
    for (final (i, f) in fragments.indexed) ...[
      ..._box('moof', [
        ..._full('mfhd', 0, 0, _u32(i + 1)),
        ..._box('traf', [
          ..._full('tfhd', 0, perSample ? 0x20020 : 0x20028, [
            ..._u32(1),
            if (!perSample) ..._u32(defaultDuration),
            ..._u32(0x02000000),
          ]),
          ..._full('tfdt', version, 0, time(f.start)),
          ..._full(
            'trun',
            1,
            0x001 | (perSample ? 0x100 : 0) | (sizes ? 0x200 : 0),
            [
              ..._u32(sampleCount ?? f.durations.length),
              ..._u32(0),
              for (final d in f.durations) ...[
                if (perSample) ..._u32(d),
                if (sizes) ..._u32(4),
              ],
            ],
          ),
        ]),
      ]),
      ..._box('mdat', List.filled(4 * f.durations.length, 7)),
    ],
  ]);
}

/// Offset of the first [type] tag in [bytes].
int _find(Uint8List bytes, String type) {
  final tag = ascii.encode(type);
  for (var i = 0; i + 4 <= bytes.length; i++) {
    if (bytes[i] == tag[0] &&
        bytes[i + 1] == tag[1] &&
        bytes[i + 2] == tag[2] &&
        bytes[i + 3] == tag[3]) {
      return i;
    }
  }
  throw StateError('no $type');
}

void main() {
  // Three fragments of 47 AAC frames, as Chrome writes them every ~200 ms:
  // durations jitter around 1024 (1027, 1022), and they end at
  // 2 * 48 128 + 47 * 1024 = 144 384 samples = 3 008 ms.
  final jitter = [1027, 1021, ...List.filled(45, 1024)];
  final fragments = <_Fragment>[
    (start: 0, durations: jitter),
    (start: 48128, durations: List.filled(47, 1024)),
    (start: 96256, durations: List.filled(47, 1024)),
  ];

  test('a browser recording gets its whole length in mvhd, tkhd and mdhd, '
      'and nothing else moves', () {
    final recorded = _recording(fragments, movie: 0, track: 234, media: 234);
    final before = Uint8List.fromList(recorded);

    final fixed = withFragmentedMp4Duration(recorded);

    expect(
      fixed,
      _recording(fragments, movie: 3008, track: 3008, media: 144384),
    );
    expect(recorded, before, reason: 'the input is never written');
  });

  test('the tfhd default duration counts when a run names none', () {
    final even = <_Fragment>[
      (start: 0, durations: List.filled(47, 1024)),
      (start: 48128, durations: List.filled(47, 1024)),
    ];
    expect(
      withFragmentedMp4Duration(
        _recording(even, movie: 0, track: 234, media: 234, perSample: false),
      ),
      _recording(
        even,
        movie: 2006,
        track: 2006,
        media: 96256,
        perSample: false,
      ),
    );
  });

  test('version-0 headers (32-bit fields) get the length too', () {
    expect(
      withFragmentedMp4Duration(
        _recording(fragments, movie: 0, track: 234, media: 234, version: 0),
      ),
      _recording(
        fragments,
        movie: 3008,
        track: 3008,
        media: 144384,
        version: 0,
      ),
    );
  });

  test('a run naming an absurd sample count with no durations is passed on '
      'untouched, and at once', () {
    final hostile = _recording(
      [
        (start: 0, durations: const [1024]),
      ],
      movie: 0,
      track: 234,
      media: 234,
      perSample: false,
      sizes: false,
      sampleCount: 0xFFFFFFFF,
    );
    final clock = Stopwatch()..start();
    expect(withFragmentedMp4Duration(hostile), same(hostile));
    expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('a header box too short for its duration is passed on untouched', () {
    final recorded = _recording(fragments, movie: 0, track: 234, media: 234);
    // Shrink `mdhd` (and its parents) so the duration falls outside it.
    final bytes = Uint8List.fromList(recorded);
    final data = ByteData.sublistView(bytes);
    for (final name in ['moov', 'trak', 'mdia', 'mdhd']) {
      final at = _find(bytes, name) - 4;
      data.setUint32(at, data.getUint32(at) - 12);
    }
    // Remove the 12 bytes after `mdhd`'s new end, keeping every offset valid.
    final mdhdEnd =
        _find(bytes, 'mdhd') -
        4 +
        data.getUint32(
          _find(bytes, 'mdhd') - 4,
        );
    final cut = Uint8List.fromList([
      ...bytes.sublist(0, mdhdEnd),
      ...bytes.sublist(mdhdEnd + 12),
    ]);
    expect(withFragmentedMp4Duration(cut), same(cut));
  });

  test('a header that already holds the length is left as it is', () {
    final whole = _recording(
      fragments,
      movie: 3008,
      track: 3008,
      media: 144384,
    );
    expect(withFragmentedMp4Duration(whole), same(whole));
    final mehd = _recording(
      fragments,
      movie: 0,
      track: 234,
      media: 234,
      withMehd: true,
    );
    expect(withFragmentedMp4Duration(mehd), same(mehd));
  });

  test('anything it cannot read comes back untouched, never a throw', () {
    final recorded = _recording(fragments, movie: 0, track: 234, media: 234);
    final cut = Uint8List.sublistView(recorded, 0, recorded.length - 300);
    final webm = Uint8List.fromList([
      0x1A,
      0x45,
      0xDF,
      0xA3,
      ...List.filled(64, 0),
    ]);
    for (final bytes in [cut, webm, Uint8List(0)]) {
      expect(withFragmentedMp4Duration(bytes), same(bytes));
    }
  });
}
