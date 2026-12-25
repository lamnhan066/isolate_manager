@TestOn('vm')
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:isolate_manager/isolate_manager.dart';
import 'package:test/test.dart';

import 'functions.dart';

Future<({T result, List<String> logs})> _captureWithLogs<T>(
  Future<T> Function() body,
) async {
  final logs = <String>[];
  final result = await runZoned<Future<T>>(
    body,
    zoneSpecification: ZoneSpecification(
      print: (_, _, _, line) => logs.add(line),
    ),
  );
  return (result: result, logs: logs);
}

@pragma('vm:entry-point')
Map<String, Object?> echoMap(Map<String, Object?> value) => value;

@pragma('vm:entry-point')
List<Uint8List> echoUint8ListList(List<Uint8List> value) => value;

@pragma('vm:entry-point')
Map<String, Uint8List> echoUint8ListMap(Map<String, Uint8List> value) => value;

@pragma('vm:entry-point')
void transferResultWorker(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
        enableWasmTransferables: true,
      );

  controller.onIsolateMessage.listen((message) {
    final source = message['bytes'] as Uint8List?;
    if (source == null) return;

    final processed = Uint8List.fromList(
      source.map((byte) => (byte + 1) % 256).toList(),
    );

    controller.sendResult(
      <String, Object?>{'processed': processed},
      transferables: <Object>[processed.buffer],
    );
  });

  controller.initialized();
}

@pragma('vm:entry-point')
void duplicatePacketWorker(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
      );

  controller.onIsolateMessage.listen((message) {
    final first = message['p1'] as TransferableTypedData?;
    final second = message['p2'] as TransferableTypedData?;

    var sum = 0;
    var secondThrewArgumentError = false;
    if (first != null) {
      final bytes = Uint8List.view(first.materialize());
      sum = bytes.reduce((a, b) => a + b);
      try {
        second?.materialize();
      } on Object catch (error) {
        secondThrewArgumentError = error is ArgumentError;
      }
    }

    controller.sendResult(<String, Object?>{
      'identical': identical(first, second),
      'sum': sum,
      'secondThrewArgumentError': secondThrewArgumentError,
    });
  });

  controller.initialized();
}

@pragma('vm:entry-point')
void transferablePacketWorker(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
      );

  controller.onIsolateMessage.listen((message) {
    final packet = message['packet'] as TransferableTypedData?;
    if (packet == null) return;
    final bytes = Uint8List.view(packet.materialize());
    controller.sendResult(<String, Object?>{
      'sum': bytes.reduce((a, b) => a + b),
    });
  });

  controller.initialized();
}

void main() {
  group('Native transferables', () {
    test('round-trip Uint8List view with transferables', () async {
      final manager = IsolateManager.create(echoMap);
      await manager.start();

      final bytes = Uint8List.fromList(List<int>.generate(64, (i) => i));
      final view = Uint8List.view(bytes.buffer, 8, 16);

      final result = await manager.compute(
        <String, Object?>{'bytes': view},
        transferables: <Object>[bytes.buffer],
      );

      final returned = result['bytes'] as Uint8List?;
      expect(returned, isNotNull);
      expect(returned, orderedEquals(view));
      expect(returned!.offsetInBytes, 8);
      expect(returned.lengthInBytes, 16);

      await manager.stop();
    });

    test('round-trip ByteBuffer with transferables', () async {
      final manager = IsolateManager.create(echoMap);
      await manager.start();

      final bytes = Uint8List.fromList(List<int>.generate(32, (i) => i * 2));

      final result = await manager.compute(
        <String, Object?>{'buffer': bytes.buffer},
        transferables: <Object>[bytes.buffer],
      );

      final returnedBuffer = result['buffer'] as ByteBuffer?;
      expect(returnedBuffer, isNotNull);
      expect(returnedBuffer!.lengthInBytes, bytes.buffer.lengthInBytes);
      expect(Uint8List.view(returnedBuffer), orderedEquals(bytes));

      await manager.stop();
    });

    test('worker to main sendResult supports transferables', () async {
      final manager =
          IsolateManager<
            Map<String, Object?>,
            Map<String, Object?>
          >.createCustom(transferResultWorker);
      await manager.start();

      final input = Uint8List.fromList(<int>[1, 2, 3, 250]);
      final result = await manager.compute(<String, Object?>{'bytes': input});
      final processed = result['processed'] as Uint8List?;

      expect(processed, isNotNull);
      expect(processed, orderedEquals(<int>[2, 3, 4, 251]));

      await manager.stop();
    });

    test(
      'round-trip List<Uint8List> echo with transferables',
      () async {
        final manager = IsolateManager<List<Uint8List>, List<Uint8List>>.create(
          echoUint8ListList,
        );
        await manager.start();

        final first = Uint8List.fromList(<int>[1, 2, 3]);
        final second = Uint8List.fromList(<int>[4, 5, 6]);

        final result = await manager.compute(
          <Uint8List>[first, second],
          transferables: <Object>[first.buffer],
        );

        expect(result, isA<List<Uint8List>>());
        expect(result[0], orderedEquals(<int>[1, 2, 3]));
        expect(result[1], orderedEquals(<int>[4, 5, 6]));

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );

    test(
      'round-trip Map<String, Uint8List> echo with transferables',
      () async {
        final manager =
            IsolateManager<
              Map<String, Uint8List>,
              Map<String, Uint8List>
            >.create(echoUint8ListMap);
        await manager.start();

        final first = Uint8List.fromList(<int>[7, 8, 9]);
        final second = Uint8List.fromList(<int>[10, 11]);

        final result = await manager.compute(
          <String, Uint8List>{'a': first, 'b': second},
          transferables: <Object>[first.buffer],
        );

        expect(result, isA<Map<String, Uint8List>>());
        expect(result['a'], orderedEquals(<int>[7, 8, 9]));
        expect(result['b'], orderedEquals(<int>[10, 11]));

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );

    test(
      'round-trip cyclic List with transferables',
      () async {
        final manager =
            IsolateManager<Map<String, Object?>, Map<String, Object?>>.create(
              echoMap,
            );
        await manager.start();

        final bytes = Uint8List.fromList(<int>[1, 2, 3]);
        final cycle = <Object?>[bytes];
        cycle.add(cycle);

        final result = await manager.compute(
          <String, Object?>{'list': cycle},
          transferables: <Object>[bytes.buffer],
        );

        final returned = result['list'] as List<Object?>?;
        expect(returned, isNotNull);
        expect(returned![0]! as Uint8List, orderedEquals(<int>[1, 2, 3]));
        expect(identical(returned[1], returned), isTrue);

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );

    test(
      'main to worker supports TransferableTypedData in transferables',
      () async {
        final manager =
            IsolateManager<
              Map<String, Object?>,
              Map<String, Object?>
            >.createCustom(transferablePacketWorker);
        await manager.start();

        final packet = TransferableTypedData.fromList([
          Uint8List.fromList(<int>[1, 2, 3, 4]),
        ]);

        final result = await manager.compute(
          <String, Object?>{'packet': packet},
          transferables: <Object>[packet],
        );

        expect(result['sum'], 10);

        await manager.stop();
      },
    );

    test(
      'duplicate TransferableTypedData refs share one instance in worker',
      () async {
        final manager =
            IsolateManager<
              Map<String, Object?>,
              Map<String, Object?>
            >.createCustom(duplicatePacketWorker);
        await manager.start();

        final packet = TransferableTypedData.fromList([
          Uint8List.fromList(<int>[1, 2, 3, 4]),
        ]);

        final result = await manager.compute(
          <String, Object?>{'p1': packet, 'p2': packet},
          transferables: <Object>[packet],
        );

        expect(result['identical'], isTrue);
        expect(result['sum'], 10);
        expect(result['secondThrewArgumentError'], isTrue);

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );

    test(
      'compute forwards transferables to the native codec',
      () async {
        final manager = IsolateManager.create(echoMap);
        await manager.start();

        final bytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
        final logs = <String>[];

        final result = await runZoned(
          () => manager.compute(
            <String, Object?>{'bytes': bytes},
            transferables: <Object>['not-a-transferable', bytes.buffer],
          ),
          zoneSpecification: ZoneSpecification(
            print: (_, _, _, line) => logs.add(line),
          ),
        ).timeout(const Duration(seconds: 15));

        expect(
          logs,
          contains(contains('Ignoring unsupported transferable')),
        );
        final returned = result['bytes'] as Uint8List?;
        expect(returned, isNotNull);
        expect(returned, orderedEquals(<int>[1, 2, 3, 4]));

        await manager.stop();
      },
      timeout: const Timeout(Duration(seconds: 20)),
    );

    test(
      'runFunction forwards transferables',
      () async {
        final data = Uint8List.fromList(<int>[1, 2, 3, 4]);
        final captured = await _captureWithLogs(
          () => IsolateManager.runFunction(
            identityBytes,
            data,
            transferables: <Object>['not-a-transferable', data.buffer],
          ).timeout(const Duration(seconds: 15)),
        );

        expect(
          captured.logs,
          contains(contains('Ignoring unsupported transferable')),
        );
        final result = captured.result;
        expect(result, isA<Uint8List>());
        expect(result, orderedEquals(<int>[1, 2, 3, 4]));
      },
      timeout: const Timeout(Duration(seconds: 20)),
    );

    test(
      'run forwards transferables',
      () async {
        final data = Uint8List.fromList(<int>[5, 6, 7]);
        final captured = await _captureWithLogs(
          () => IsolateManager.run(
            () => identityBytes(data),
            workerParameter: data,
            transferables: <Object>['not-a-transferable', data.buffer],
          ).timeout(const Duration(seconds: 15)),
        );

        expect(
          captured.logs,
          contains(contains('Ignoring unsupported transferable')),
        );
        final result = captured.result;
        expect(result, isA<Uint8List>());
        expect(result, orderedEquals(<int>[5, 6, 7]));
      },
      timeout: const Timeout(Duration(seconds: 20)),
    );

    test(
      'runCustomFunction forwards transferables',
      () async {
        final data = Uint8List.fromList(<int>[1, 2, 3, 250]);
        final captured = await _captureWithLogs(
          () => IsolateManager.runCustomFunction<Uint8List, Uint8List>(
            isolateFunctionBytes,
            data,
            transferables: <Object>['not-a-transferable', data.buffer],
          ).timeout(const Duration(seconds: 15)),
        );

        expect(
          captured.logs,
          contains(contains('Ignoring unsupported transferable')),
        );
        expect(captured.result, orderedEquals(<int>[2, 3, 4, 251]));
      },
      timeout: const Timeout(Duration(seconds: 20)),
    );

    test(
      'IsolateManagerShared compute and call forward transferables',
      () async {
        final shared = IsolateManagerShared();
        await shared.start();

        final first = Uint8List.fromList(<int>[1, 2, 3]);
        final captured = await _captureWithLogs(
          () => shared
              .compute(
                identityBytes,
                first,
                transferables: <Object>['not-a-transferable', first.buffer],
              )
              .timeout(const Duration(seconds: 15)),
        );

        expect(
          captured.logs,
          contains(contains('Ignoring unsupported transferable')),
        );
        final computeResult = captured.result;
        expect(computeResult, isA<Uint8List>());
        expect(computeResult, orderedEquals(<int>[1, 2, 3]));

        final second = Uint8List.fromList(<int>[4, 5, 6]);
        final callResult = await shared(
          identityBytes,
          second,
          transferables: <Object>[second.buffer],
        ).timeout(const Duration(seconds: 15));

        expect(callResult, isA<Uint8List>());
        expect(callResult, orderedEquals(<int>[4, 5, 6]));

        await shared.stop();
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );
  });
}
