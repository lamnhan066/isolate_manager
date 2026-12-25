// Auto-transfer tests run in Future mode on web, where transferables are
// unsupported, so they run on VM only.
@TestOn('vm')
library;

import 'dart:collection';
import 'dart:typed_data';

import 'package:isolate_manager/isolate_manager.dart';
import 'package:test/test.dart';

@pragma('vm:entry-point')
void testWorkerBufferAndList(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
      );

  controller.onIsolateMessage.listen((_) {
    final bytes = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8]);
    final listItem = Uint8List.fromList(<int>[9, 10, 11, 12]);
    // Result contains a ByteBuffer (covers ByteBuffer branch in _extractTransferables)
    // and a List with a Uint8List (covers Iterable branch in _extractTransferables).
    controller.sendResultWithAutoTransfer({
      'buffer': bytes.buffer,
      'list': <Object?>[listItem],
    });
  });

  controller.initialized();
}

@pragma('vm:entry-point')
void testWorkerCyclicResult(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
      );

  controller.onIsolateMessage.listen((_) {
    final bytes = Uint8List.fromList(<int>[1, 2, 3]);
    final result = <String, Object?>{'bytes': bytes};
    final cycle = <Object?>[result];
    cycle.add(cycle);
    result['cycle'] = cycle;
    controller.sendResultWithAutoTransfer(result);
  });

  controller.initialized();
}

@pragma('vm:entry-point')
void testWorkerTypedDataResult(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
      );

  controller.onIsolateMessage.listen((_) {
    final backing = Int32List.fromList(<int>[0, 10, 20, 30, 40]);
    final view = Int32List.view(backing.buffer, 4, 3);
    controller.sendResultWithAutoTransfer(<String, Object?>{
      'ints': backing,
      'view': view,
    });
  });

  controller.initialized();
}

class _CustomBox {
  _CustomBox(this.bytes);

  final Uint8List bytes;
}

class _LazyIterable extends IterableBase<Uint8List> {
  _LazyIterable(this.bytes);

  final Uint8List bytes;

  @override
  Iterator<Uint8List> get iterator => <Uint8List>[bytes].iterator;
}

@pragma('vm:entry-point')
void testWorkerContainersResult(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
      );

  controller.onIsolateMessage.listen((_) {
    final setBytes = Uint8List.fromList(<int>[1, 2, 3]);
    final setBuffer = Uint8List.fromList(<int>[4, 5]).buffer;
    final lazyBytes = Uint8List.fromList(<int>[6, 7, 8]);
    final keyBytes = Uint8List.fromList(<int>[9, 10]);
    final nestedKeyBytes = Uint8List.fromList(<int>[11]);

    controller.sendResultWithAutoTransfer(<String, Object?>{
      'set': <Object?>{setBytes, setBuffer},
      'lazy': _LazyIterable(lazyBytes),
      'keyMap': <Object?, Object?>{keyBytes: 'key-value'},
      'mixed': <Object?>[
        <Object?, Object?>{
          nestedKeyBytes: <String, Object?>{
            'list': <Object?>[Uint8List(2)],
          },
        },
      ],
      'record': (Uint8List.fromList(<int>[12, 13]), 'label'),
      'custom': _CustomBox(Uint8List.fromList(<int>[14, 15])),
    });
  });

  controller.initialized();
}

@pragma('vm:entry-point')
void testWorker(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
      );

  controller.onIsolateMessage.listen((message) {
    final data = message;
    final bytes = data['bytes'] as Uint8List?;
    final nested = data['nested'] as Map<Object?, Object?>?;
    final more = nested?['more'] as Uint8List?;
    if (bytes == null || more == null) return;

    // Process bytes
    final result = Uint8List.fromList(
      <int>[for (final byte in bytes) (byte + 1) % 256],
    );
    final processedNested = Uint8List.fromList(
      <int>[for (final byte in more) (byte + 1) % 256],
    );

    // Use auto-transfer extension - automatically handles platform differences!
    controller.sendResultWithAutoTransfer({
      'processed': result,
      'processedNested': processedNested,
      'size': result.length,
      'nestedSize': processedNested.length,
    });
  });

  controller.initialized();
}

void main() {
  group('Auto Transfer Extension', () {
    test(
      'should automatically extract transferables from nested data',
      () async {
        final manager =
            IsolateManager<
              Map<String, Object?>,
              Map<String, Object?>
            >.createCustom(testWorker);
        await manager.start();

        final bytes1 = Uint8List(100);
        final bytes2 = Uint8List(200);

        for (var i = 0; i < bytes1.length; i++) {
          bytes1[i] = (i + 1) % 256;
        }
        for (var i = 0; i < bytes2.length; i++) {
          bytes2[i] = (i + 101) % 256;
        }
        final expected1 = <int>[for (final byte in bytes1) (byte + 1) % 256];
        final expected2 = <int>[for (final byte in bytes2) (byte + 1) % 256];

        Map<String, Object?>? result;

        await manager.compute(
          {
            'bytes': bytes1,
            'nested': {'more': bytes2},
          },
          callback: (value) {
            if (value['processed'] != null) {
              result = value;
              return true;
            }
            return false;
          },
        );

        expect(result, isNotNull);
        final actual = result!;
        expect(actual['size'], 100);
        expect(actual['nestedSize'], 200);

        final processed = actual['processed'];
        expect(processed, isA<Uint8List>());
        expect(processed! as Uint8List, orderedEquals(expected1));

        final processedNested = actual['processedNested'];
        expect(processedNested, isA<Uint8List>());
        expect(processedNested! as Uint8List, orderedEquals(expected2));

        await manager.stop();
      },
    );

    test(
      'sendResultWithAutoTransfer handles ByteBuffer and List items',
      () async {
        final manager =
            IsolateManager<
              Map<String, Object?>,
              Map<String, Object?>
            >.createCustom(testWorkerBufferAndList);
        await manager.start();

        final result = await manager.compute({'trigger': true});

        final buffer = result['buffer'] as ByteBuffer?;
        expect(buffer, isNotNull);
        expect(buffer!.lengthInBytes, 8);
        expect(
          Uint8List.view(buffer),
          orderedEquals(<int>[1, 2, 3, 4, 5, 6, 7, 8]),
        );

        final list = result['list'] as List<Object?>?;
        expect(list, isNotNull);
        expect(list, hasLength(1));
        expect(list!.single, isA<Uint8List>());
        expect(
          list.single! as Uint8List,
          orderedEquals(<int>[9, 10, 11, 12]),
        );

        await manager.stop();
      },
    );

    test(
      'sendResultWithAutoTransfer transfers non-Uint8List TypedData views',
      () async {
        final manager =
            IsolateManager<
              Map<String, Object?>,
              Map<String, Object?>
            >.createCustom(testWorkerTypedDataResult);
        await manager.start();

        final result = await manager.compute({'trigger': true});

        final ints = result['ints'] as Int32List?;
        expect(ints, isNotNull);
        expect(ints, orderedEquals(<int>[0, 10, 20, 30, 40]));

        final view = result['view'] as Int32List?;
        expect(view, isNotNull);
        expect(view!.offsetInBytes, 4);
        expect(view.lengthInBytes, 12);
        expect(view, orderedEquals(<int>[10, 20, 30]));
        expect(view.buffer, ints!.buffer);

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );

    test(
      'sendResultWithAutoTransfer completes for cyclic result',
      () async {
        final manager =
            IsolateManager<
              Map<String, Object?>,
              Map<String, Object?>
            >.createCustom(testWorkerCyclicResult);
        await manager.start();

        final result = await manager.compute({'trigger': true});

        expect(result['bytes'] as Uint8List?, orderedEquals(<int>[1, 2, 3]));
        final cycle = result['cycle'] as List<Object?>?;
        expect(cycle, isNotNull);
        expect(identical(cycle![0], result), isTrue);
        expect(identical(cycle[1], cycle), isTrue);

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );

    test(
      'sendResultWithAutoTransfer traverses Sets, lazy Iterables and Map keys',
      () async {
        final manager =
            IsolateManager<
              Map<String, Object?>,
              Map<String, Object?>
            >.createCustom(testWorkerContainersResult);
        await manager.start();

        final result = await manager.compute({'trigger': true});

        final set = result['set'] as Set<Object?>?;
        expect(set, isNotNull);
        expect(set, hasLength(2));
        expect(
          set!.whereType<Uint8List>().single,
          orderedEquals(<int>[1, 2, 3]),
        );
        expect(
          Uint8List.view(set.whereType<ByteBuffer>().single),
          orderedEquals(<int>[4, 5]),
        );

        final lazy = result['lazy'] as Iterable<Object?>?;
        expect(lazy, isNotNull);
        expect(lazy!.single! as Uint8List, orderedEquals(<int>[6, 7, 8]));

        final keyMap = result['keyMap'] as Map<Object?, Object?>?;
        expect(keyMap, isNotNull);
        expect(keyMap, hasLength(1));
        expect(
          keyMap!.keys.single! as Uint8List,
          orderedEquals(<int>[9, 10]),
        );
        expect(keyMap.values.single, 'key-value');

        final mixed = result['mixed'] as List<Object?>?;
        expect(mixed, isNotNull);
        final mixedMap = mixed!.single! as Map<Object?, Object?>;
        expect(
          mixedMap.keys.single! as Uint8List,
          orderedEquals(<int>[11]),
        );
        final nested = mixedMap.values.single! as Map<String, Object?>;
        final nestedList = nested['list'] as List<Object?>?;
        expect(nestedList, isNotNull);
        expect(nestedList!.single! as Uint8List, orderedEquals(<int>[0, 0]));

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );

    test(
      'sendResultWithAutoTransfer leaves records and custom objects intact',
      () async {
        final manager =
            IsolateManager<
              Map<String, Object?>,
              Map<String, Object?>
            >.createCustom(testWorkerContainersResult);
        await manager.start();

        final result = await manager.compute({'trigger': true});

        final record = result['record'];
        expect(record, isA<(Uint8List, String)>());
        final (recordBytes, label) = record! as (Uint8List, String);
        expect(recordBytes, orderedEquals(<int>[12, 13]));
        expect(label, 'label');

        final custom = result['custom'] as _CustomBox?;
        expect(custom, isNotNull);
        expect(custom!.bytes, orderedEquals(<int>[14, 15]));

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );
  });
}
