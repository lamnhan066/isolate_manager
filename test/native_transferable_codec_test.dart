@TestOn('vm')
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:isolate_manager/src/utils/native_transferable_codec.dart';
import 'package:test/test.dart';

({T result, List<String> logs}) _capturePrints<T>(T Function() body) {
  final logs = <String>[];
  late T result;
  runZoned<dynamic>(
    () => result = body(),
    zoneSpecification: ZoneSpecification(
      print: (_, _, _, line) => logs.add(line),
    ),
  );
  return (result: result, logs: logs);
}

class _NonListTemplateNode extends NativeTransferList {
  _NonListTemplateNode() : super(const <Object?>[], const <Object?>[]);

  @override
  Object? get template => 'not-a-list';
}

class _NonMapTemplateNode extends NativeTransferMap {
  _NonMapTemplateNode() : super(const <Object?, Object?>{}, const <Object?>[]);

  @override
  Object? get template => 'not-a-map';
}

class _NonSetTemplateNode extends NativeTransferSet {
  _NonSetTemplateNode() : super(<Object?>{}, const <Object?>[]);

  @override
  Object? get template => 'not-a-set';
}

NativeTransferEnvelope _refEnvelope(
  NativeTransferRef ref, {
  int packetLength = 4,
}) => NativeTransferEnvelope(
  ref,
  <TransferableTypedData>[
    TransferableTypedData.fromList(<TypedData>[Uint8List(packetLength)]),
  ],
);

void main() {
  group('native transferable codec', () {
    test('encode/decode round-trip for targeted Uint8List view', () {
      final source = Uint8List.fromList(List<int>.generate(16, (i) => i));
      final view = Uint8List.view(source.buffer, 4, 6);
      final payload = <String, Object?>{
        'bytes': view,
        'untouched': Uint8List.fromList(<int>[100, 101]),
      };

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      expect(encoded, isA<NativeTransferEnvelope>());
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<Object?, Object?>;

      final decodedBytes = decoded['bytes'] as Uint8List?;
      expect(decodedBytes, isNotNull);
      expect(decodedBytes, orderedEquals(view));
      expect(decodedBytes!.lengthInBytes, 6);
      expect(decoded['untouched'], isA<Uint8List>());
    });

    test('no transferables keeps payload identity', () {
      final payload = <String, Object?>{'bytes': Uint8List(8)};
      final encoded = encodeNativeTransferPayload(payload);
      expect(identical(encoded, payload), isTrue);
    });

    test('non-matching transferables keep payload identity', () {
      final payload = <String, Object?>{'bytes': Uint8List(8)};
      final other = Uint8List(4);

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[other.buffer],
      );
      expect(identical(encoded, payload), isTrue);
    });

    test('supports TransferableTypedData in transferables list', () {
      final packet = TransferableTypedData.fromList([
        Uint8List.fromList(<int>[7, 8, 9]),
      ]);
      final payload = <String, Object?>{'packet': packet};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[packet],
      );
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<Object?, Object?>;

      final decodedPacket = decoded['packet'] as TransferableTypedData?;
      expect(decodedPacket, isNotNull);
      expect(
        Uint8List.view(decodedPacket!.materialize()),
        orderedEquals(<int>[7, 8, 9]),
      );
    });

    test('accepts Uint8List directly in transferables (not .buffer)', () {
      final source = Uint8List.fromList(<int>[10, 20, 30, 40]);
      final payload = <String, Object?>{'bytes': source};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source], // Uint8List, not source.buffer
      );
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<Object?, Object?>;

      final decodedBytes = decoded['bytes'] as Uint8List?;
      expect(decodedBytes, isNotNull);
      expect(decodedBytes, orderedEquals(source));
    });

    test('encodes List payload containing targeted Uint8List', () {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final payload = <Object?>[source, 'hello', 99];

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded) as List;

      expect(decoded[0] as Uint8List, orderedEquals(source));
      expect(decoded[1], 'hello');
      expect(decoded[2], 99);
    });

    test('encodes Map with non-string keys', () {
      final source = Uint8List.fromList(<int>[5, 6, 7]);
      final payload = <Object?, Object?>{1: source, 'label': 'ok'};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<Object?, Object?>;

      expect(decoded[1] as Uint8List?, orderedEquals(source));
      expect(decoded['label'], 'ok');
    });

    test('deduplicates packet when same buffer referenced twice', () {
      final source = Uint8List.fromList(<int>[10, 20, 30, 40]);
      final view1 = Uint8List.view(source.buffer, 0, 2);
      final view2 = Uint8List.view(source.buffer, 2, 2);
      final payload = <String, Object?>{'a': view1, 'b': view2};

      final encoded =
          encodeNativeTransferPayload(
                payload,
                transferables: <Object>[source.buffer],
              )
              as NativeTransferEnvelope;

      // Both views share the same buffer → only 1 packet in envelope
      expect(encoded.packets.length, 1);

      final decoded =
          decodeNativeTransferPayload(encoded) as Map<Object?, Object?>;
      expect(decoded['a'] as Uint8List?, orderedEquals(<int>[10, 20]));
      expect(decoded['b'] as Uint8List?, orderedEquals(<int>[30, 40]));
    });

    test('two views sharing one buffer preserve shared buffer and offsets', () {
      final source = Uint8List.fromList(<int>[10, 20, 30, 40]);
      final view1 = Uint8List.view(source.buffer, 0, 3);
      final view2 = Uint8List.view(source.buffer, 1, 3);
      final payload = <String, Object?>{'a': view1, 'b': view2};

      final encoded =
          encodeNativeTransferPayload(
                payload,
                transferables: <Object>[source.buffer],
              )
              as NativeTransferEnvelope;
      expect(encoded.packets.length, 1);

      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;
      final a = decoded['a']! as Uint8List;
      final b = decoded['b']! as Uint8List;

      expect(a.buffer, b.buffer);
      expect(a.offsetInBytes, 0);
      expect(b.offsetInBytes, 1);
      expect(a, orderedEquals(<int>[10, 20, 30]));
      expect(b, orderedEquals(<int>[20, 30, 40]));

      // Views alias the same materialized buffer.
      a[1] = 99;
      expect(b[0], 99);
    });

    test('deduplicates packet when same TTD referenced twice', () {
      final packet = TransferableTypedData.fromList([
        Uint8List.fromList(<int>[1, 2, 3]),
      ]);
      final payload = <String, Object?>{'p1': packet, 'p2': packet};

      final encoded =
          encodeNativeTransferPayload(payload, transferables: <Object>[packet])
              as NativeTransferEnvelope;

      // Same TTD referenced twice → only 1 packet
      expect(encoded.packets.length, 1);
    });

    test(
      'decode: duplicate TransferableTypedData refs decode to same instance',
      () {
        final packet = TransferableTypedData.fromList([
          Uint8List.fromList(<int>[7, 8, 9]),
        ]);
        final payload = <String, Object?>{'p1': packet, 'p2': packet};

        final encoded =
            encodeNativeTransferPayload(
                  payload,
                  transferables: <Object>[packet],
                )
                as NativeTransferEnvelope;
        expect(encoded.packets.length, 1);

        final decoded =
            decodeNativeTransferPayload(encoded) as Map<String, Object?>;
        final first = decoded['p1']! as TransferableTypedData;
        final second = decoded['p2']! as TransferableTypedData;

        expect(identical(first, second), isTrue);
        expect(
          Uint8List.view(first.materialize()),
          orderedEquals(<int>[7, 8, 9]),
        );
        expect(first.materialize, throwsArgumentError);
      },
    );

    test('skips TransferableTypedData not in targetTransferables', () {
      final packet = TransferableTypedData.fromList([
        Uint8List.fromList(<int>[1, 2]),
      ]);
      final other = TransferableTypedData.fromList([
        Uint8List.fromList(<int>[3, 4]),
      ]);
      final payload = <String, Object?>{'p': packet};

      // other is in transferables, but packet is in the payload — no match
      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[other],
      );
      expect(identical(encoded, payload), isTrue);
    });

    test('skips ByteBuffer in payload not in targetBuffers', () {
      final buf1 = Uint8List.fromList(<int>[1, 2]).buffer;
      final buf2 = Uint8List.fromList(<int>[3, 4]).buffer;
      final payload = <String, Object?>{'b': buf1};

      // buf2 is in transferables, buf1 is in payload — no match
      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[buf2],
      );
      expect(identical(encoded, payload), isTrue);
    });

    test('unknown transferable type makes target sets empty → identity', () {
      final payload = <String, Object?>{'x': 1};

      final captured = _capturePrints(
        () => encodeNativeTransferPayload(
          payload,
          transferables: <Object>['not a buffer or TTD'],
        ),
      );
      expect(identical(captured.result, payload), isTrue);
      expect(
        captured.logs,
        contains(contains('Ignoring unsupported transferable')),
      );
    });

    test(
      'unsupported transferable is ignored while valid sibling transfers',
      () {
        final source = Uint8List.fromList(<int>[1, 2, 3]);
        final payload = <String, Object?>{'bytes': source};

        final captured = _capturePrints(
          () => encodeNativeTransferPayload(
            payload,
            transferables: <Object>['junk', source.buffer],
          ),
        );
        expect(captured.result, isA<NativeTransferEnvelope>());
        expect(
          captured.logs,
          contains(contains('Ignoring unsupported transferable')),
        );

        final decoded =
            decodeNativeTransferPayload(captured.result)
                as Map<String, Object?>;
        expect(decoded['bytes']! as Uint8List, orderedEquals(<int>[1, 2, 3]));
      },
    );

    test('decode: non-envelope payload returns as-is', () {
      expect(decodeNativeTransferPayload('hello'), 'hello');
      expect(decodeNativeTransferPayload(42), 42);
      expect(decodeNativeTransferPayload(null), null);
      expect(decodeNativeTransferPayload(<int>[1, 2]), <int>[1, 2]);
    });

    test('user map containing marker keys is returned unchanged', () {
      final envelopeShaped = <String, Object?>{
        '__im_native_transfer_envelope__': true,
        'payload': 'raw',
        'packets': 'not-a-list',
      };
      final refShaped = <String, Object?>{
        '__im_native_transfer_ref__': true,
        't': 'u8',
        'i': 0,
        'o': 0,
        'l': 1,
      };

      expect(
        identical(decodeNativeTransferPayload(envelopeShaped), envelopeShaped),
        isTrue,
      );
      expect(
        identical(decodeNativeTransferPayload(refShaped), refShaped),
        isTrue,
      );
    });

    test(
      'marker-shaped user maps inside a transferred payload stay unchanged',
      () {
        final source = Uint8List.fromList(<int>[1, 2, 3]);
        final envelopeShaped = <String, Object?>{
          '__im_native_transfer_envelope__': true,
          'payload': 'raw',
          'packets': 'not-a-list',
        };
        final refShaped = <String, Object?>{
          '__im_native_transfer_ref__': true,
          't': 'u8',
          'i': 0,
          'o': 0,
          'l': 1,
        };
        final payload = <String, Object?>{
          'bytes': source,
          'envelope': envelopeShaped,
          'ref': refShaped,
        };

        final encoded = encodeNativeTransferPayload(
          payload,
          transferables: <Object>[source.buffer],
        );
        final decoded =
            decodeNativeTransferPayload(encoded) as Map<String, Object?>;

        expect(decoded['bytes']! as Uint8List, orderedEquals(<int>[1, 2, 3]));
        expect(decoded['envelope'], same(envelopeShaped));
        expect(decoded['ref'], same(refShaped));
      },
    );

    test('decode: nested List in payload is traversed', () {
      final source = Uint8List.fromList(<int>[9, 8, 7]);
      final payload = <String, Object?>{
        'items': [source, 'text', 123],
      };

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<Object?, Object?>;

      final items = decoded['items'] as List<Object?>?;
      expect(items, isNotNull);
      expect(items![0] as Uint8List?, orderedEquals(source));
      expect(items[1], 'text');
      expect(items[2], 123);
    });

    test('decode: nested Map with non-string keys is traversed', () {
      final source = Uint8List.fromList(<int>[3, 2, 1]);
      final payload = <Object?, Object?>{42: source, 'str': 'val'};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<Object?, Object?>;

      expect(decoded[42] as Uint8List?, orderedEquals(source));
      expect(decoded['str'], 'val');
    });

    test('preserves List<Uint8List> root container type', () {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final untouched = Uint8List.fromList(<int>[4, 5]);
      final payload = <Uint8List>[source, untouched];

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded);

      expect(decoded, isA<List<Uint8List>>());
      final list = decoded as List<Uint8List>;
      expect(list[0], orderedEquals(<int>[1, 2, 3]));
      expect(list[1], same(untouched));
    });

    test('preserves Map<String, Uint8List> container type', () {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final untouched = Uint8List.fromList(<int>[4, 5]);
      final payload = <String, Uint8List>{'a': source, 'b': untouched};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded);

      expect(decoded, isA<Map<String, Uint8List>>());
      final map = decoded as Map<String, Uint8List>;
      expect(map['a'], orderedEquals(<int>[1, 2, 3]));
      expect(map['b'], same(untouched));
    });

    test('preserves Map<String, List<int>> with targeted Uint8List value', () {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final plain = <int>[7, 8];
      final payload = <String, List<int>>{'bytes': source, 'plain': plain};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded);

      expect(decoded, isA<Map<String, List<int>>>());
      final map = decoded as Map<String, List<int>>;
      expect(map['bytes'], orderedEquals(<int>[1, 2, 3]));
      expect(map['plain'], same(plain));
    });

    test('preserves List<List<int>> with targeted Uint8List element', () {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final plain = <int>[4, 5];
      final payload = <List<int>>[source, plain];

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded);

      expect(decoded, isA<List<List<int>>>());
      final list = decoded as List<List<int>>;
      expect(list[0], orderedEquals(<int>[1, 2, 3]));
      expect(list[1], same(plain));
    });

    test('keeps untouched List<int> and Int32List inside changed parent', () {
      final source = Uint8List.fromList(<int>[1, 2]);
      final ints = <int>[3, 4, 5];
      final i32 = Int32List.fromList(<int>[6, 7, 8]);
      final payload = <String, Object?>{
        'bytes': source,
        'ints': ints,
        'i32': i32,
      };

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;

      expect(decoded['bytes'], orderedEquals(<int>[1, 2]));
      expect(decoded['ints'], same(ints));
      expect(decoded['i32'], same(i32));
      expect(decoded['i32'], isA<Int32List>());
    });

    test('does not over-narrow List<Object> element type', () {
      final source = Uint8List.fromList(<int>[1, 2]);
      final payload = <Object>[source, 123];

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded);

      expect(decoded, isA<List<Object>>());
      final list = decoded as List<Object>;
      expect(list[0], orderedEquals(<int>[1, 2]));
      list.add('s');
      expect(list.last, 's');
    });

    test('round-trips root-level targeted Uint8List', () {
      final source = Uint8List.fromList(<int>[9, 8, 7]);

      final encoded = encodeNativeTransferPayload(
        source,
        transferables: <Object>[source.buffer],
      );
      expect(encoded, isA<NativeTransferEnvelope>());

      final decoded = decodeNativeTransferPayload(encoded);
      expect(decoded, isA<Uint8List>());
      expect(decoded as Uint8List, orderedEquals(<int>[9, 8, 7]));
    });

    test('cyclic list with targeted bytes round-trips', () {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final cycle = <Object?>[source];
      cycle.add(cycle);

      final encoded = encodeNativeTransferPayload(
        cycle,
        transferables: <Object>[source.buffer],
      );
      expect(encoded, isA<NativeTransferEnvelope>());

      final decoded = decodeNativeTransferPayload(encoded) as List<Object?>;
      expect(decoded[0]! as Uint8List, orderedEquals(<int>[1, 2, 3]));
      expect(identical(decoded[1], decoded), isTrue);
    });

    test('cyclic map with targeted bytes round-trips', () {
      final source = Uint8List.fromList(<int>[4, 5, 6]);
      final cycle = <String, Object?>{'bytes': source};
      cycle['self'] = cycle;

      final encoded = encodeNativeTransferPayload(
        cycle,
        transferables: <Object>[source.buffer],
      );
      expect(encoded, isA<NativeTransferEnvelope>());

      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;
      expect(decoded['bytes']! as Uint8List, orderedEquals(<int>[4, 5, 6]));
      expect(identical(decoded['self'], decoded), isTrue);
    });

    test('mutually cyclic containers round-trip', () {
      final source = Uint8List.fromList(<int>[7, 8]);
      final a = <Object?>[source];
      final b = <Object?>[a];
      a.add(b);

      final encoded = encodeNativeTransferPayload(
        a,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded) as List<Object?>;

      expect(decoded[0]! as Uint8List, orderedEquals(<int>[7, 8]));
      final decodedB = decoded[1]! as List<Object?>;
      expect(identical(decodedB[0], decoded), isTrue);
    });

    test('shared container is decoded once', () {
      final source = Uint8List.fromList(<int>[1, 2]);
      final shared = <Object?>[source];
      final payload = <Object?>[shared, shared];

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded) as List<Object?>;

      expect(identical(decoded[0], decoded[1]), isTrue);
      final decodedShared = decoded[0]! as List<Object?>;
      expect(decodedShared[0]! as Uint8List, orderedEquals(<int>[1, 2]));
    });

    test('shared targeted view is decoded once', () {
      final source = Uint8List.fromList(<int>[5, 6]);
      final payload = <Object?>[source, source];

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded) as List<Object?>;

      expect(identical(decoded[0], decoded[1]), isTrue);
      expect(decoded[0]! as Uint8List, orderedEquals(<int>[5, 6]));
    });

    test('untouched cyclic sibling keeps cycle while bytes decode', () {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final untouched = <Object?>['plain'];
      untouched.add(untouched);
      final payload = <String, Object?>{
        'bytes': source,
        'cycle': untouched,
      };

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;

      expect(decoded['bytes']! as Uint8List, orderedEquals(<int>[1, 2, 3]));
      final kept = decoded['cycle']! as List<Object?>;
      expect(kept[0], 'plain');
      expect(identical(kept[1], kept), isTrue);
    });

    test('decode: ref ending at buffer boundary is valid', () {
      final packet = TransferableTypedData.fromList([Uint8List(4)]);

      final decoded =
          decodeNativeTransferPayload(
                NativeTransferEnvelope(
                  const NativeTransferRef('u8', 0, 2, 2),
                  <TransferableTypedData>[packet],
                ),
              )
              as Uint8List;

      expect(decoded.offsetInBytes, 2);
      expect(decoded.lengthInBytes, 2);
    });

    test('round-trips Int32List view over targeted buffer', () {
      final backing = Int32List.fromList(<int>[10, 20, 30, 40, 50]);
      final view = Int32List.view(backing.buffer, 8, 3);
      final payload = <String, Object?>{'ints': view};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[backing.buffer],
      );
      expect(encoded, isA<NativeTransferEnvelope>());

      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;
      final decodedView = decoded['ints']! as Int32List;
      expect(decodedView.offsetInBytes, 8);
      expect(decodedView.lengthInBytes, 12);
      expect(decodedView, orderedEquals(<int>[30, 40, 50]));
    });

    test('round-trips ByteData view preserving offset and bytes', () {
      final backing = Uint8List.fromList(
        List<int>.generate(8, (i) => i * 10),
      );
      final view = ByteData.view(backing.buffer, 2, 4);
      final payload = <String, Object?>{'data': view};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[backing.buffer],
      );

      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;
      final decodedView = decoded['data']! as ByteData;
      expect(decodedView.offsetInBytes, 2);
      expect(decodedView.lengthInBytes, 4);
      expect(
        List<int>.generate(4, decodedView.getUint8),
        orderedEquals(<int>[20, 30, 40, 50]),
      );
    });

    test('round-trips Float64List and Uint16List views', () {
      final doubles = Float64List.fromList(<double>[1.5, 2.5, 3.5]);
      final doublesView = Float64List.view(doubles.buffer, 8, 2);
      final shorts = Uint16List.fromList(<int>[1, 2, 3, 4]);
      final shortsView = Uint16List.view(shorts.buffer, 2, 3);
      final payload = <String, Object?>{
        'doubles': doublesView,
        'shorts': shortsView,
      };

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[doubles.buffer, shorts.buffer],
      );

      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;
      final decodedDoubles = decoded['doubles']! as Float64List;
      expect(decodedDoubles.offsetInBytes, 8);
      expect(decodedDoubles.lengthInBytes, 16);
      expect(decodedDoubles, orderedEquals(<double>[2.5, 3.5]));

      final decodedShorts = decoded['shorts']! as Uint16List;
      expect(decodedShorts.offsetInBytes, 2);
      expect(decodedShorts.lengthInBytes, 6);
      expect(decodedShorts, orderedEquals(<int>[2, 3, 4]));
    });

    test('aliases views of same buffer across kinds', () {
      final backing = Uint8List.fromList(
        List<int>.generate(8, (i) => i + 1),
      );
      final bytesView = Uint8List.view(backing.buffer);
      final intView = Int32List.view(backing.buffer, 0, 2);
      final payload = <String, Object?>{
        'bytes': bytesView,
        'ints': intView,
      };

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[backing.buffer],
      );
      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;
      final decodedBytes = decoded['bytes']! as Uint8List;
      final decodedInts = decoded['ints']! as Int32List;

      expect(decodedBytes.buffer, decodedInts.buffer);
      decodedBytes[0] = 0x7F;
      expect(
        decodedInts[0],
        ByteData.sublistView(decodedBytes).getInt32(0, Endian.host),
      );
    });

    test('round-trips Float32x4List view', () {
      final backing = Float32x4List.fromList(<Float32x4>[
        Float32x4(1, 2, 3, 4),
        Float32x4(5, 6, 7, 8),
      ]);
      final view = Float32x4List.view(backing.buffer, 16, 1);
      final payload = <String, Object?>{'simd': view};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[backing.buffer],
      );

      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;
      final decodedView = decoded['simd']! as Float32x4List;
      expect(decodedView.offsetInBytes, 16);
      expect(decodedView.lengthInBytes, 16);
      expect(decodedView.length, 1);
      expect(decodedView[0].x, 5);
      expect(decodedView[0].w, 8);
    });

    test('round-trips remaining TypedData view kinds', () {
      T roundTrip<T extends TypedData>(T view, ByteBuffer buffer) =>
          decodeNativeTransferPayload(
                encodeNativeTransferPayload(
                  view,
                  transferables: <Object>[buffer],
                ),
              )
              as T;

      final clampedBacking = Uint8List.fromList(<int>[10, 20, 30, 40]);
      final clamped = Uint8ClampedList.view(clampedBacking.buffer, 1, 2);
      final clampedDecoded = roundTrip(clamped, clampedBacking.buffer);
      expect(clampedDecoded.offsetInBytes, 1);
      expect(clampedDecoded.lengthInBytes, 2);
      expect(clampedDecoded, orderedEquals(<int>[20, 30]));

      final i8Backing = Int8List.fromList(<int>[1, -2, 3, -4]);
      final i8 = Int8List.view(i8Backing.buffer, 1, 2);
      final i8Decoded = roundTrip(i8, i8Backing.buffer);
      expect(i8Decoded.offsetInBytes, 1);
      expect(i8Decoded, orderedEquals(<int>[-2, 3]));

      final i16Backing = Int16List.fromList(<int>[1, -2, 3]);
      final i16 = Int16List.view(i16Backing.buffer, 2, 2);
      final i16Decoded = roundTrip(i16, i16Backing.buffer);
      expect(i16Decoded.offsetInBytes, 2);
      expect(i16Decoded, orderedEquals(<int>[-2, 3]));

      final u32Backing = Uint32List.fromList(<int>[1, 2, 3]);
      final u32 = Uint32List.view(u32Backing.buffer, 4, 2);
      final u32Decoded = roundTrip(u32, u32Backing.buffer);
      expect(u32Decoded.offsetInBytes, 4);
      expect(u32Decoded, orderedEquals(<int>[2, 3]));

      final i64Backing = Int64List.fromList(<int>[1, -2, 3]);
      final i64 = Int64List.view(i64Backing.buffer, 8, 2);
      final i64Decoded = roundTrip(i64, i64Backing.buffer);
      expect(i64Decoded.offsetInBytes, 8);
      expect(i64Decoded, orderedEquals(<int>[-2, 3]));

      final u64Backing = Uint64List.fromList(<int>[4, 5, 6]);
      final u64 = Uint64List.view(u64Backing.buffer, 8, 2);
      final u64Decoded = roundTrip(u64, u64Backing.buffer);
      expect(u64Decoded.offsetInBytes, 8);
      expect(u64Decoded, orderedEquals(<int>[5, 6]));

      final f32Backing = Float32List.fromList(<double>[1.5, -2.5, 3.5]);
      final f32 = Float32List.view(f32Backing.buffer, 4, 2);
      final f32Decoded = roundTrip(f32, f32Backing.buffer);
      expect(f32Decoded.offsetInBytes, 4);
      expect(f32Decoded, orderedEquals(<double>[-2.5, 3.5]));

      final i32x4Backing = Int32x4List.fromList(<Int32x4>[
        Int32x4(1, 2, 3, 4),
        Int32x4(5, 6, 7, 8),
      ]);
      final i32x4 = Int32x4List.view(i32x4Backing.buffer, 16, 1);
      final i32x4Decoded = roundTrip(i32x4, i32x4Backing.buffer);
      expect(i32x4Decoded.offsetInBytes, 16);
      expect(i32x4Decoded.lengthInBytes, 16);
      expect(i32x4Decoded.length, 1);
      expect(i32x4Decoded[0].x, 5);
      expect(i32x4Decoded[0].y, 6);
      expect(i32x4Decoded[0].z, 7);
      expect(i32x4Decoded[0].w, 8);

      final f64x2Backing = Float64x2List.fromList(<Float64x2>[
        Float64x2(1, 2),
        Float64x2(3, 4),
      ]);
      final f64x2 = Float64x2List.view(f64x2Backing.buffer, 16, 1);
      final f64x2Decoded = roundTrip(f64x2, f64x2Backing.buffer);
      expect(f64x2Decoded.offsetInBytes, 16);
      expect(f64x2Decoded.lengthInBytes, 16);
      expect(f64x2Decoded.length, 1);
      expect(f64x2Decoded[0].x, 3);
      expect(f64x2Decoded[0].y, 4);
    });

    test('preserves typed Map templates for remaining container arms', () {
      final clampedBacking = Uint8List.fromList(<int>[1, 2, 3]);
      final clampedMap = <String, Uint8ClampedList>{
        'v': Uint8ClampedList.view(clampedBacking.buffer, 1, 2),
      };
      final clampedDecoded = decodeNativeTransferPayload(
        encodeNativeTransferPayload(
          clampedMap,
          transferables: <Object>[clampedBacking.buffer],
        ),
      );
      expect(clampedDecoded, isA<Map<String, Uint8ClampedList>>());
      expect(
        (clampedDecoded as Map<String, Uint8ClampedList>)['v'],
        orderedEquals(<int>[2, 3]),
      );

      final f32x4Backing = Float32x4List.fromList(<Float32x4>[
        Float32x4(1, 2, 3, 4),
      ]);
      final f32x4Map = <String, Float32x4List>{'v': f32x4Backing};
      final f32x4Decoded = decodeNativeTransferPayload(
        encodeNativeTransferPayload(
          f32x4Map,
          transferables: <Object>[f32x4Backing.buffer],
        ),
      );
      expect(f32x4Decoded, isA<Map<String, Float32x4List>>());
      final f32x4Value = (f32x4Decoded as Map<String, Float32x4List>)['v']!;
      expect(f32x4Value[0].x, 1);
      expect(f32x4Value[0].w, 4);

      final packet = TransferableTypedData.fromList([
        Uint8List.fromList(<int>[7, 8]),
      ]);
      final ttdMap = <String, TransferableTypedData>{'p': packet};
      final ttdDecoded = decodeNativeTransferPayload(
        encodeNativeTransferPayload(ttdMap, transferables: <Object>[packet]),
      );
      expect(ttdDecoded, isA<Map<String, TransferableTypedData>>());
      expect(
        identical(
          (ttdDecoded as Map<String, TransferableTypedData>)['p'],
          packet,
        ),
        isTrue,
      );

      final listSource = Uint8List.fromList(<int>[4, 5]);
      final listMap = <String, List<Uint8List>>{
        'l': <Uint8List>[listSource],
      };
      final listDecoded = decodeNativeTransferPayload(
        encodeNativeTransferPayload(
          listMap,
          transferables: <Object>[listSource.buffer],
        ),
      );
      expect(listDecoded, isA<Map<String, List<Uint8List>>>());
      final listValue = (listDecoded as Map<String, List<Uint8List>>)['l']!;
      expect(listValue, isA<List<Uint8List>>());
      expect(listValue.single, orderedEquals(<int>[4, 5]));

      final nestedSource = Uint8List.fromList(<int>[6, 7]);
      final nestedMap = <String, Map<String, Object?>>{
        'm': <String, Object?>{'b': nestedSource},
      };
      final nestedDecoded = decodeNativeTransferPayload(
        encodeNativeTransferPayload(
          nestedMap,
          transferables: <Object>[nestedSource.buffer],
        ),
      );
      expect(nestedDecoded, isA<Map<String, Map<String, Object?>>>());
      final nestedValue =
          (nestedDecoded as Map<String, Map<String, Object?>>)['m']!;
      expect(nestedValue, isA<Map<String, Object?>>());
      expect(nestedValue['b'], orderedEquals(<int>[6, 7]));
    });

    test('transfers buffer used only as Map key', () {
      final source = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final payload = <ByteBuffer, int>{source.buffer: 7};

      final encoded =
          encodeNativeTransferPayload(
                payload,
                transferables: <Object>[source.buffer],
              )
              as NativeTransferEnvelope;
      expect(encoded.packets.length, 1);

      final decoded = decodeNativeTransferPayload(encoded);
      expect(decoded, isA<Map<ByteBuffer, int>>());
      final map = decoded as Map<ByteBuffer, int>;
      expect(map.length, 1);
      final key = map.keys.single;
      expect(key.lengthInBytes, 4);
      expect(Uint8List.view(key), orderedEquals(<int>[1, 2, 3, 4]));
      expect(map.values.single, 7);
    });

    test('transfers Uint8List used as Map key', () {
      final source = Uint8List.fromList(<int>[5, 6]);
      final payload = <Uint8List, int>{source: 9};

      final encoded =
          encodeNativeTransferPayload(
                payload,
                transferables: <Object>[source.buffer],
              )
              as NativeTransferEnvelope;
      expect(encoded.packets.length, 1);

      final decoded = decodeNativeTransferPayload(encoded);
      expect(decoded, isA<Map<Uint8List, int>>());
      final map = decoded as Map<Uint8List, int>;
      expect(map.length, 1);
      expect(map.keys.single, orderedEquals(<int>[5, 6]));
      expect(map.values.single, 9);
    });

    test('accepts Int32List directly in transferables', () {
      final ints = Int32List.fromList(<int>[1, -2, 3]);
      final payload = <String, Object?>{'ints': ints};

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[ints],
      );
      expect(encoded, isA<NativeTransferEnvelope>());

      final decoded =
          decodeNativeTransferPayload(encoded) as Map<String, Object?>;
      expect(decoded['ints'], isA<Int32List>());
      expect(decoded['ints']! as Int32List, orderedEquals(<int>[1, -2, 3]));
    });

    test('decode: misaligned or indivisible typed view throws StateError', () {
      NativeTransferEnvelope envelope(NativeTransferRef ref) =>
          NativeTransferEnvelope(
            ref,
            <TransferableTypedData>[
              TransferableTypedData.fromList([Uint8List(8)]),
            ],
          );

      expect(
        () => decodeNativeTransferPayload(
          envelope(const NativeTransferRef('i32', 0, 2, 4)),
        ),
        throwsStateError,
      );
      expect(
        () => decodeNativeTransferPayload(
          envelope(const NativeTransferRef('i32', 0, 0, 6)),
        ),
        throwsStateError,
      );

      final valid =
          decodeNativeTransferPayload(
                envelope(const NativeTransferRef('i32', 0, 4, 4)),
              )
              as Int32List;
      expect(valid.offsetInBytes, 4);
      expect(valid.lengthInBytes, 4);
    });

    test('decode: malformed map entries throw StateError', () {
      final packet = TransferableTypedData.fromList([Uint8List(1)]);
      final malformed = NativeTransferEnvelope(
        const NativeTransferMap(<Object?, Object?>{}, <Object?>['orphan-key']),
        <TransferableTypedData>[packet],
      );

      expect(() => decodeNativeTransferPayload(malformed), throwsStateError);
    });

    test('round-trips Set<Uint8List> with targeted buffer', () {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final untouched = Uint8List.fromList(<int>[4, 5]);
      final payload = <Uint8List>{source, untouched};

      final encoded =
          encodeNativeTransferPayload(
                payload,
                transferables: <Object>[source.buffer],
              )
              as NativeTransferEnvelope;

      expect(encoded.packets.length, 1);
      final decoded = decodeNativeTransferPayload(encoded);
      expect(decoded, isA<Set<Uint8List>>());
      final decodedSet = decoded as Set<Uint8List>;
      expect(decodedSet, hasLength(2));
      final values = decodedSet.toList();
      expect(values[0], orderedEquals(<int>[1, 2, 3]));
      expect(identical(values[1], untouched), isTrue);
    });

    test('round-trips Set<Object?> with Uint8List and ByteBuffer', () {
      final bytes = Uint8List.fromList(<int>[6, 7]);
      final bufferBacking = Uint8List.fromList(<int>[8, 9]);
      final payload = <Object?>{bytes, bufferBacking.buffer, 'text'};

      final encoded =
          encodeNativeTransferPayload(
                payload,
                transferables: <Object>[
                  bytes.buffer,
                  bufferBacking.buffer,
                ],
              )
              as NativeTransferEnvelope;

      expect(encoded.packets.length, 2);
      final decoded = decodeNativeTransferPayload(encoded);
      expect(decoded, isA<Set<Object?>>());
      final decodedSet = decoded as Set<Object?>;
      expect(decodedSet, hasLength(3));
      expect(
        decodedSet.whereType<Uint8List>().single,
        orderedEquals(<int>[6, 7]),
      );
      expect(
        Uint8List.view(decodedSet.whereType<ByteBuffer>().single),
        orderedEquals(<int>[8, 9]),
      );
      expect(decodedSet.contains('text'), isTrue);
    });

    test(
      'keeps untouched Set<int> and Set<String> inside changed parent',
      () {
        final source = Uint8List.fromList(<int>[1, 2]);
        final ints = <int>{1, 2, 3};
        final strings = <String>{'a', 'b'};
        final payload = <String, Object?>{
          'bytes': source,
          'ints': ints,
          'strings': strings,
        };

        final encoded = encodeNativeTransferPayload(
          payload,
          transferables: <Object>[source.buffer],
        );
        final decoded =
            decodeNativeTransferPayload(encoded) as Map<String, Object?>;

        expect(identical(decoded['ints'], ints), isTrue);
        expect(decoded['ints'], isA<Set<int>>());
        expect(decoded['ints'], equals(<int>{1, 2, 3}));
        expect(identical(decoded['strings'], strings), isTrue);
        expect(decoded['strings'], isA<Set<String>>());
        expect(decoded['strings'], equals(<String>{'a', 'b'}));
      },
    );

    test('shared Set is decoded once', () {
      final source = Uint8List.fromList(<int>[1, 2]);
      final shared = <Uint8List>{source};
      final payload = <Object?>[shared, shared];

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>[source.buffer],
      );
      final decoded = decodeNativeTransferPayload(encoded) as List<Object?>;

      expect(identical(decoded[0], decoded[1]), isTrue);
      expect(decoded[0], isA<Set<Uint8List>>());
      final decodedSet = decoded[0]! as Set<Uint8List>;
      expect(decodedSet.single, orderedEquals(<int>[1, 2]));
    });

    test('cyclic Set with targeted bytes round-trips', () {
      final source = Uint8List.fromList(<int>[7, 8, 9]);
      final cycle = <Object?>{source};
      cycle.add(cycle);

      final encoded =
          encodeNativeTransferPayload(
                cycle,
                transferables: <Object>[source.buffer],
              )
              as NativeTransferEnvelope;

      expect(encoded.packets.length, 1);
      final decoded = decodeNativeTransferPayload(encoded) as Set<Object?>;
      expect(decoded, hasLength(2));
      expect(
        decoded.whereType<Uint8List>().single,
        orderedEquals(<int>[7, 8, 9]),
      );
      expect(decoded.any((element) => identical(element, decoded)), isTrue);
    });

    test('aliases views sharing one buffer inside a Set', () {
      final source = Uint8List.fromList(<int>[10, 20, 30, 40]);
      final first = Uint8List.view(source.buffer, 0, 3);
      final second = Uint8List.view(source.buffer, 1, 3);
      final payload = <Uint8List>{first, second};

      final encoded =
          encodeNativeTransferPayload(
                payload,
                transferables: <Object>[source.buffer],
              )
              as NativeTransferEnvelope;

      expect(encoded.packets.length, 1);
      final decoded = decodeNativeTransferPayload(encoded) as Set<Uint8List>;
      expect(decoded, hasLength(2));
      final views = decoded.toList();
      expect(views[0], orderedEquals(<int>[10, 20, 30]));
      expect(views[1], orderedEquals(<int>[20, 30, 40]));
      expect(views[0].offsetInBytes, 0);
      expect(views[1].offsetInBytes, 1);
      expect(views[0].buffer, views[1].buffer);
      views[0][1] = 99;
      expect(views[1][0], 99);
    });

    test('decode: set node with non-Set template throws StateError', () {
      final envelope = NativeTransferEnvelope(
        _NonSetTemplateNode(),
        <TransferableTypedData>[
          TransferableTypedData.fromList(<TypedData>[Uint8List(1)]),
        ],
      );
      expect(() => decodeNativeTransferPayload(envelope), throwsStateError);
    });

    test('decode: ttd ref ignores offset/length and does not materialize', () {
      final packet = TransferableTypedData.fromList([
        Uint8List.fromList(<int>[1, 2]),
      ]);
      final encoded = NativeTransferEnvelope(
        const NativeTransferRef('ttd', 0, -5, -5),
        <TransferableTypedData>[packet],
      );

      final decoded = decodeNativeTransferPayload(encoded);
      expect(identical(decoded, packet), isTrue);
      // Decoding did not materialize the one-shot packet, so this succeeds.
      expect(
        Uint8List.view((decoded as TransferableTypedData).materialize()),
        orderedEquals(<int>[1, 2]),
      );
    });

    test('decode: unknown ref kind throws StateError', () {
      expect(
        () => decodeNativeTransferPayload(
          _refEnvelope(const NativeTransferRef('zz', 0, 0, 1)),
        ),
        throwsStateError,
      );
    });

    test('decode: negative offset or length throws StateError', () {
      expect(
        () => decodeNativeTransferPayload(
          _refEnvelope(const NativeTransferRef('u8', 0, -1, 1)),
        ),
        throwsStateError,
      );
      expect(
        () => decodeNativeTransferPayload(
          _refEnvelope(const NativeTransferRef('u8', 0, 0, -1)),
        ),
        throwsStateError,
      );
    });

    test('decode: out-of-range packet index throws StateError', () {
      expect(
        () => decodeNativeTransferPayload(
          _refEnvelope(const NativeTransferRef('u8', 1, 0, 1)),
        ),
        throwsStateError,
      );
      expect(
        () => decodeNativeTransferPayload(
          _refEnvelope(const NativeTransferRef('ttd', 1, 0, 0)),
        ),
        throwsStateError,
      );
      expect(
        () => decodeNativeTransferPayload(
          _refEnvelope(const NativeTransferRef('ttd', -1, 0, 0)),
        ),
        throwsStateError,
      );
    });

    test('decode: offset+length beyond buffer throws StateError', () {
      expect(
        () => decodeNativeTransferPayload(
          _refEnvelope(const NativeTransferRef('u8', 0, 2, 4)),
        ),
        throwsStateError,
      );
      expect(
        () => decodeNativeTransferPayload(
          _refEnvelope(const NativeTransferRef('u8', 0, 5, 0)),
        ),
        throwsStateError,
      );
    });

    test('decode: list node with non-List template throws StateError', () {
      final envelope = NativeTransferEnvelope(
        _NonListTemplateNode(),
        <TransferableTypedData>[
          TransferableTypedData.fromList(<TypedData>[Uint8List(1)]),
        ],
      );
      expect(() => decodeNativeTransferPayload(envelope), throwsStateError);
    });

    test('decode: map node with non-Map template throws StateError', () {
      final envelope = NativeTransferEnvelope(
        _NonMapTemplateNode(),
        <TransferableTypedData>[
          TransferableTypedData.fromList(<TypedData>[Uint8List(1)]),
        ],
      );
      expect(() => decodeNativeTransferPayload(envelope), throwsStateError);
    });
  });
}
