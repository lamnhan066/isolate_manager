// For debug only
// ignore_for_file: avoid_print

@TestOn('chrome')
library;

import 'dart:typed_data';

import 'package:isolate_manager/isolate_manager.dart';
import 'package:test/test.dart';

import '../test/functions.dart';
import 'benchmark_helpers.dart';

const bool _isWasm = bool.fromEnvironment('dart.tool.dart2wasm');

void main() {
  IsolateManager.addWorkerMapping(
    identityBytes,
    '../test/workers/identityBytes',
  );

  group('Web Transfer Performance (Worker)', () {
    late IsolateManager<Uint8List, Uint8List> manager;

    setUp(() async {
      // Force transferables on WASM so `transport_with_transferables` actually
      // sends a transfer list for measurement; production default is false.
      manager = IsolateManager.create(
        identityBytes,
        workerName: '../test/workers/identityBytes',
        enableWasmTransferables: true,
      );
      await manager.start();
    });

    tearDown(() async {
      await manager.stop();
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

          final transportWithTransfer = await runBenchmarkCase<Uint8List>(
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
              expect(result.length, bytesLength);
              _expectTransferState(
                data: transportDataWithTransfer[index],
                originalLength: bytesLength,
                expectDetached: !_isWasm,
              );
            },
          );

          final transportWithoutTransfer = await runBenchmarkCase<Uint8List>(
            warmups: config.warmups,
            runs: config.runs,
            body:
                (index) => manager.compute(transportDataWithoutTransfer[index]),
            verify: (index, result) {
              expect(result.length, bytesLength);
              expect(
                transportDataWithoutTransfer[index].buffer.lengthInBytes,
                bytesLength,
              );
            },
          );

          print('');
          print(
            '  ${sizeKB}KB (warmup=${config.warmups}, runs=${config.runs})',
          );
          print(
            '    transport_with_transferables: '
            '${formatStats(transportWithTransfer)}',
          );
          print(
            '    transport_without_transferables: '
            '${formatStats(transportWithoutTransfer)}',
          );
          if (_isWasm) {
            print(
              '    Note: dart2wasm gains no benefit from transferables; '
              'production default omits them. This benchmark forces '
              'enableWasmTransferables: true to measure transfer-list cost.',
            );
          }
        },
        skip:
            _isWasm && sizeKB >= 10240
                ? 'Skipped on dart2wasm: 10MB pre-allocation exceeds timeout '
                    'and WASM gains no transfer benefit.'
                : false,
        timeout: const Timeout(Duration(seconds: 180)),
      );
    }
  });
}

void _expectTransferState({
  required Uint8List data,
  required int originalLength,
  required bool expectDetached,
}) {
  if (expectDetached) {
    expect(
      data.buffer.lengthInBytes,
      0,
      reason: 'Source buffer should be detached after transfer list send.',
    );
  } else {
    expect(
      data.buffer.lengthInBytes,
      originalLength,
      reason:
          'dart2wasm copies/clones typed data into the JS heap; the source '
          'buffer is not detached even when a transfer list is sent.',
    );
  }
}
