@TestOn('vm')
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:isolate_manager/src/utils/native_transferable_codec.dart';
import 'package:test/test.dart';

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

      final encoded = encodeNativeTransferPayload(
        payload,
        transferables: <Object>['not a buffer or TTD'],
      );
      expect(identical(encoded, payload), isTrue);
    });

    test('decode: non-envelope payload returns as-is', () {
      expect(decodeNativeTransferPayload('hello'), 'hello');
      expect(decodeNativeTransferPayload(42), 42);
      expect(decodeNativeTransferPayload(null), null);
      expect(decodeNativeTransferPayload(<int>[1, 2]), <int>[1, 2]);
    });

    test('user map containing marker keys is returned unchanged', () {
      final payload = <String, Object?>{
        '__im_native_transfer_envelope__': true,
        'payload': 'raw',
        'packets': 'not-a-list',
      };
      final result = decodeNativeTransferPayload(payload);
      expect(identical(result, payload), isTrue);
    });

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

    test('decode: malformed map entries throw StateError', () {
      final packet = TransferableTypedData.fromList([Uint8List(1)]);
      final malformed = NativeTransferEnvelope(
        const NativeTransferMap(<Object?, Object?>{}, <Object?>['orphan-key']),
        <TransferableTypedData>[packet],
      );

      expect(() => decodeNativeTransferPayload(malformed), throwsStateError);
    });

    test('decode: invalid refs throw StateError', () {
      NativeTransferEnvelope envelope(NativeTransferRef ref) {
        final packet = TransferableTypedData.fromList([
          Uint8List.fromList(<int>[1, 2, 3, 4]),
        ]);
        return NativeTransferEnvelope(ref, <TransferableTypedData>[packet]);
      }

      expect(
        () => decodeNativeTransferPayload(
          envelope(const NativeTransferRef('u8', 0, 2, 3)),
        ),
        throwsStateError,
      );
      expect(
        () => decodeNativeTransferPayload(
          envelope(const NativeTransferRef('u8', 1, 0, 1)),
        ),
        throwsStateError,
      );
      expect(
        () => decodeNativeTransferPayload(
          envelope(const NativeTransferRef('u8', 0, -1, 1)),
        ),
        throwsStateError,
      );
      expect(
        () => decodeNativeTransferPayload(
          envelope(const NativeTransferRef('bad', 0, 0, 1)),
        ),
        throwsStateError,
      );
    });
  });
}
