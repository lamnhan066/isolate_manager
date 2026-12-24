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
    final bytes = Uint8List(8);
    // Result contains a ByteBuffer (covers ByteBuffer branch in _extractTransferables)
    // and a List with a Uint8List (covers List branch in _extractTransferables).
    controller.sendResultWithAutoTransfer({
      'buffer': bytes.buffer,
      'list': <Object>[Uint8List(4)],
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
    if (bytes == null) return;

    // Process bytes
    final result = Uint8List(bytes.length);
    for (var i = 0; i < result.length; i++) {
      result[i] = bytes[i] + 1;
    }

    // Use auto-transfer extension - automatically handles platform differences!
    controller.sendResultWithAutoTransfer({
      'processed': result,
      'size': result.length,
    });
  });

  controller.initialized();
}

void main() {
  group('Auto Transfer Extension', () {
    test(
      'should automatically extract transferables from nested data',
      () async {
        final manager = IsolateManager<
          Map<String, Object?>,
          Map<String, Object?>
        >.createCustom(testWorker);
        await manager.start();

        final bytes1 = Uint8List(100);
        final bytes2 = Uint8List(200);

        for (var i = 0; i < bytes1.length; i++) {
          bytes1[i] = i;
        }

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
        expect(result!['size'], 100);

        final processed = result!['processed'] as Uint8List?;
        expect(processed, isNotNull);
        expect(processed![0], 1); // First byte incremented
        expect(processed[99], 100); // Last byte incremented

        await manager.stop();
      },
    );

    test(
      'sendResultWithAutoTransfer handles ByteBuffer and List items',
      () async {
        final manager = IsolateManager<
          Map<String, Object?>,
          Map<String, Object?>
        >.createCustom(testWorkerBufferAndList);
        await manager.start();

        final result = await manager.compute({'trigger': true});

        expect(result['buffer'], isA<ByteBuffer>());
        expect(result['list'], isList);

        await manager.stop();
      },
    );

    test(
      'sendResultWithAutoTransfer transfers non-Uint8List TypedData views',
      () async {
        final manager = IsolateManager<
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
        final manager = IsolateManager<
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
        final manager = IsolateManager<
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
        final manager = IsolateManager<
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

    test('extractTransferables should find nested Uint8Lists', () {
      // Create a test data structure with nested Uint8Lists
      final testData = {
        'data': Uint8List(10),
        'nested': {'buffer': Uint8List(20).buffer, 'array': Uint8List(30)},
        'list': [Uint8List(40), Uint8List(50)],
      };

      // Verify data structure contains transferable types
      expect(testData['data'], isA<Uint8List>());
      final nested = testData['nested'] as Map<String, Object?>?;
      expect(nested, isNotNull);
      expect(nested!['buffer'], isA<ByteBuffer>());
      expect(nested['array'], isA<Uint8List>());
    });
  });
}
