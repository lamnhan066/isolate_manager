// For debug only
// ignore_for_file: avoid_print

@TestOn('vm')
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:isolate_manager/isolate_manager.dart';
import 'package:test/test.dart';

import '../test/functions.dart';
import 'benchmark_helpers.dart';

// Worker that accepts a Map containing a pre-built TransferableTypedData
// and echoes back the materialized bytes. Used to benchmark the minimum
// possible channel cost when the caller has already done the fromList() copy.
@pragma('vm:entry-point')
void _ttdEchoWorker(dynamic params) {
  final controller = IsolateManagerController<Uint8List, Map<String, Object?>>(
    params,
  );
  controller.onIsolateMessage.listen((message) {
    final packet = message['packet']! as TransferableTypedData;
    controller.sendResult(Uint8List.view(packet.materialize()));
  });
  controller.initialized();
}

void main() {
  group('Transfer Performance (VM)', () {
    late IsolateManager<Uint8List, Uint8List> manager;
    late IsolateManager<Uint8List, Map<String, Object?>> ttdManager;

    setUpAll(() async {
      manager = IsolateManager.create(identityBytes);
      ttdManager = IsolateManager.createCustom(_ttdEchoWorker);
      await manager.start();
      await ttdManager.start();
    });

    tearDownAll(() async {
      await manager.stop();
      await ttdManager.stop();
    });

    for (final sizeKB in benchmarkSizesKB) {
      test(
        'transport benchmark ${sizeKB}KB',
        () async {
          final config = benchmarkConfigForSize(sizeKB);
          final bytesLength = sizeKB * 1024;

          final transportDataWithTransfer = List<Uint8List>.generate(
            config.totalRuns,
            (_) => buildBytes(bytesLength),
          );
          final transportDataWithoutTransfer = List<Uint8List>.generate(
            config.totalRuns,
            (_) => buildBytes(bytesLength),
          );
          final packets = List<TransferableTypedData>.generate(
            config.totalRuns,
            (_) => TransferableTypedData.fromList([buildBytes(bytesLength)]),
          );

          final transportWithByteBuffer = await runBenchmarkCase<Uint8List>(
            warmups: config.warmups,
            runs: config.runs,
            body: (index) {
              final data = transportDataWithTransfer[index];
              return manager.compute(
                data,
                transferables: <Object>[data.buffer],
              );
            },
            verify: (index, result) {
              expect(result, isA<Uint8List>());
              expect(result.length, bytesLength);
            },
          );

          final transportWithoutTransferables =
              await runBenchmarkCase<Uint8List>(
                warmups: config.warmups,
                runs: config.runs,
                body:
                    (index) =>
                        manager.compute(transportDataWithoutTransfer[index]),
                verify: (index, result) {
                  expect(result, isA<Uint8List>());
                  expect(result.length, bytesLength);
                },
              );

          final transportWithPrebuiltTtd = await runBenchmarkCase<Uint8List>(
            warmups: config.warmups,
            runs: config.runs,
            body: (index) {
              final packet = packets[index];
              return ttdManager.compute(
                <String, Object?>{'packet': packet},
                transferables: <Object>[packet],
              );
            },
            verify: (index, result) {
              expect(result, isA<Uint8List>());
              expect(result.length, bytesLength);
            },
          );

          print('');
          print(
            '  ${sizeKB}KB (warmup=${config.warmups}, runs=${config.runs})',
          );
          print(
            '    transport_without_transferables: '
            '${formatStats(transportWithoutTransferables)}',
          );
          print(
            '    transport_with_ByteBuffer: '
            '${formatStats(transportWithByteBuffer)}',
          );
          print(
            '    transport_with_prebuilt_TTD: '
            '${formatStats(transportWithPrebuiltTtd)}',
          );
          print(
            '    Note: ByteBuffer includes the codec copy into TTD; '
            'prebuilt_TTD excludes it.',
          );
        },
        timeout: const Timeout(Duration(seconds: 180)),
      );
    }
  });
}
