import 'dart:typed_data';

/// [bytes] with the real length written into the header of a FRAGMENTED MP4
/// that does not carry it, else [bytes] itself.
///
/// A browser's MediaRecorder (Chrome's `audio/mp4`, every 200 ms with
/// record_web) writes `moov` before it knows the length: `mvhd` says 0 and
/// `tkhd`/`mdhd` the first fragment only (~0.2 s), with no `mehd`. Web Audio
/// decodes the whole file anyway, but ExoPlayer takes the track's length
/// from `tkhd`: a web voice note then showed 0:00/0:00 on Android and its
/// position never moved while it played (F2 of the 0.2.128 baseline).
///
/// The length is the end of the last sample: each fragment's `tfdt` start
/// plus its `trun` sample durations (the `tfhd` or `trex` default when the
/// run names none). It is written in place into `mvhd`, `tkhd` and `mdhd`,
/// so no size and no offset moves; a field already longer is kept. Only a
/// file with exactly one track is touched, and anything this cannot read is
/// returned unchanged: a voice note is never refused or broken here.
Uint8List withFragmentedMp4Duration(Uint8List bytes) {
  try {
    return _patch(bytes) ?? bytes;
  } on Object {
    // The bytes come from another device: a field read past a short or
    // malformed box is a RangeError on the VM and an ArgumentError under
    // dart2js. Such a file is passed on untouched.
    return bytes;
  }
}

typedef _Box = ({String type, int start, int body, int end});

/// A 64-bit field as two 32-bit halves: dart2js has no `getUint64` (it
/// throws `UnsupportedError` on the web, where voice notes are recorded).
/// Exact for every length this writes; a huge value read here is no length
/// (a box size fails the bounds check, a duration is simply overwritten).
int _getUint64(ByteData data, int at) =>
    data.getUint32(at) * 0x100000000 + data.getUint32(at + 4);

void _setUint64(ByteData data, int at, int value) {
  data
    ..setUint32(at, value ~/ 0x100000000)
    ..setUint32(at + 4, value % 0x100000000);
}

List<_Box> _boxes(ByteData data, int from, int to) {
  final out = <_Box>[];
  var at = from;
  while (at + 8 <= to) {
    var size = data.getUint32(at);
    var header = 8;
    if (size == 1) {
      size = _getUint64(data, at + 8);
      header = 16;
    } else if (size == 0) {
      size = to - at;
    }
    if (size < header || at + size > to) return const [];
    out.add((
      type: String.fromCharCodes(
        data.buffer.asUint8List(
          data.offsetInBytes + at + 4,
          4,
        ),
      ),
      start: at,
      body: at + header,
      end: at + size,
    ));
    at += size;
  }
  return out;
}

_Box? _child(ByteData data, _Box parent, String type) => _boxes(
  data,
  parent.body,
  parent.end,
).where((b) => b.type == type).firstOrNull;

int _version(ByteData data, _Box box) => data.getUint8(box.body);

int _flags(ByteData data, _Box box) => data.getUint32(box.body) & 0xFFFFFF;

/// The longest length and the largest timescale this writes: a day of 48 kHz
/// audio, and timescales far past any audio rate. Their product stays below
/// 2^53, where dart2js integers stop being exact; past them it is no
/// recording.
const int _maxLength = 1 << 32;
const int _maxTimescale = 1 << 20;

/// [box] holds its timescale at [scaleAt] and the duration after it.
bool _holds(ByteData data, _Box box, int scaleAt) =>
    scaleAt + (_version(data, box) == 1 ? 12 : 8) <= box.end;

/// Offset of a full box's timescale; its duration follows it.
int _timescaleAt(ByteData data, _Box box) =>
    box.body + (_version(data, box) == 1 ? 20 : 12);

int _readLength(ByteData data, int at, {required bool wide}) =>
    wide ? _getUint64(data, at) : data.getUint32(at);

/// Writes [value] at [at] when it is longer than what is there: true when
/// it wrote, false when the field already holds it, null when it cannot be
/// held (a 32-bit field).
bool? _raise(ByteData data, int at, int value, {required bool wide}) {
  if (value <= _readLength(data, at, wide: wide)) return false;
  if (!wide && value > 0xFFFFFFFF) return null;
  wide ? _setUint64(data, at, value) : data.setUint32(at, value);
  return true;
}

Uint8List? _patch(Uint8List bytes) {
  final input = ByteData.sublistView(bytes);
  final top = _boxes(input, 0, bytes.length);
  if (top.isEmpty || top.first.type != 'ftyp') return null;
  final moov = top.where((b) => b.type == 'moov').firstOrNull;
  if (moov == null) return null;
  final traks = _boxes(
    input,
    moov.body,
    moov.end,
  ).where((b) => b.type == 'trak').toList();
  final mvhd = _child(input, moov, 'mvhd');
  final mvex = _child(input, moov, 'mvex');
  if (traks.length != 1 || mvhd == null || mvex == null) return null;
  if (_child(input, mvex, 'mehd') != null) return null;
  final trak = traks.single;
  final tkhd = _child(input, trak, 'tkhd');
  final mdia = _child(input, trak, 'mdia');
  final mdhd = mdia == null ? null : _child(input, mdia, 'mdhd');
  final trex = _child(input, mvex, 'trex');
  if (tkhd == null || mdhd == null) return null;
  final trexDuration = trex == null ? 0 : input.getUint32(trex.body + 12);

  var end = 0;
  var next = 0;
  for (final moof in top.where((b) => b.type == 'moof')) {
    for (final traf in _boxes(
      input,
      moof.body,
      moof.end,
    ).where((b) => b.type == 'traf')) {
      final tfhd = _child(input, traf, 'tfhd');
      if (tfhd == null) return null;
      final tfhdFlags = _flags(input, tfhd);
      var cursor = tfhd.body + 8;
      if (tfhdFlags & 0x01 != 0) cursor += 8;
      if (tfhdFlags & 0x02 != 0) cursor += 4;
      final fallback = tfhdFlags & 0x08 != 0
          ? input.getUint32(cursor)
          : trexDuration;
      final tfdt = _child(input, traf, 'tfdt');
      var time = tfdt == null
          ? next
          : _readLength(
              input,
              tfdt.body + 4,
              wide: _version(input, tfdt) == 1,
            );
      for (final trun in _boxes(
        input,
        traf.body,
        traf.end,
      ).where((b) => b.type == 'trun')) {
        final flags = _flags(input, trun);
        final count = input.getUint32(trun.body + 4);
        var at = trun.body + 8;
        if (flags & 0x01 != 0) at += 4;
        if (flags & 0x04 != 0) at += 4;
        final stride =
            [
              0x100,
              0x200,
              0x400,
              0x800,
            ].where((f) => flags & f != 0).length *
            4;
        if (at + count * stride > trun.end) return null;
        if (flags & 0x100 == 0) {
          // No per-sample durations: no loop over a count the file names.
          time += count * fallback;
        } else {
          for (var i = 0; i < count; i++) {
            time += input.getUint32(at);
            at += stride;
          }
        }
        if (time > _maxLength) return null;
      }
      next = time;
      if (time > end) end = time;
    }
  }
  if (end == 0) return null;
  if (!_holds(input, mvhd, _timescaleAt(input, mvhd)) ||
      !_holds(input, mdhd, _timescaleAt(input, mdhd)) ||
      tkhd.body + (_version(input, tkhd) == 1 ? 36 : 24) > tkhd.end) {
    return null;
  }

  final mediaScaleAt = _timescaleAt(input, mdhd);
  final mediaScale = input.getUint32(mediaScaleAt);
  final movieScaleAt = _timescaleAt(input, mvhd);
  final movieScale = input.getUint32(movieScaleAt);
  if (mediaScale == 0 ||
      movieScale == 0 ||
      mediaScale > _maxTimescale ||
      movieScale > _maxTimescale) {
    return null;
  }
  final movieLength = (end * movieScale + mediaScale - 1) ~/ mediaScale;

  final out = Uint8List.fromList(bytes);
  final data = ByteData.sublistView(out);
  final tkhdWide = _version(data, tkhd) == 1;
  final wrote = [
    _raise(
      data,
      mediaScaleAt + 4,
      end,
      wide: _version(data, mdhd) == 1,
    ),
    _raise(
      data,
      movieScaleAt + 4,
      movieLength,
      wide: _version(data, mvhd) == 1,
    ),
    _raise(data, tkhd.body + (tkhdWide ? 28 : 20), movieLength, wide: tkhdWide),
  ];
  if (wrote.contains(null) || !wrote.contains(true)) return null;
  return out;
}
