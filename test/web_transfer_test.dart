@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';

import 'package:isolate_manager/isolate_manager.dart';
import 'package:isolate_manager/src/utils/extract_array_buffers.dart';
import 'package:test/test.dart';

import 'functions.dart';

const bool _isWasm = bool.fromEnvironment('dart.tool.dart2wasm');

@pragma('vm:entry-point')
Uint8List processBytesFuture(Uint8List data) {
  final result = Uint8List(data.length);
  for (var i = 0; i < data.length; i++) {
    result[i] = (data[i] + 1) % 256;
  }
  return result;
}

@pragma('vm:entry-point')
void rejectSendResultWorker(dynamic params) {
  final controller =
      IsolateManagerController<Map<String, Object?>, Map<String, Object?>>(
        params,
      );

  controller.onIsolateMessage.listen((_) {
    final bytes = Uint8List.fromList(<int>[1, 2, 3]);
    controller.sendResultWithAutoTransfer(<String, Object?>{'bytes': bytes});
  });

  controller.initialized();
}

void main() {
  IsolateManager.addWorkerMapping(processBytes, 'workers/processBytes');

  group('Web ArrayBuffer Transfer', () {
    test('should transfer large Uint8List with zero-copy', () async {
      final manager = IsolateManager.create(
        processBytes,
        workerName: 'workers/processBytes',
        enableWasmTransferables: true,
      );

      await manager.start();

      final largeData = Uint8List(1024 * 1024); // 1MB
      for (var i = 0; i < largeData.length; i++) {
        largeData[i] = i % 256;
      }

      final originalLength = largeData.buffer.lengthInBytes;

      // Pass transferables explicitly through compute()
      final result = await manager.compute(
        largeData,
        transferables: [largeData.buffer],
      );

      expect(result.length, originalLength);

      // Verify the processing worked
      for (var i = 0; i < min(100, result.length); i++) {
        expect(result[i], (i + 1) % 256);
      }

      // After transfer, the source buffer should be detached (zero-length)
      if (_isWasm) {
        expect(
          largeData.buffer.lengthInBytes,
          originalLength,
          reason:
              'dart2wasm copies/clones typed data into the JS heap; the '
              'source buffer is not detached even when a transfer list is sent.',
        );
      } else {
        expect(
          largeData.buffer.lengthInBytes,
          0,
          reason: 'Source buffer should be detached after zero-copy transfer',
        );
      }

      await manager.stop();
    });

    test('should work without transferables (copy mode)', () async {
      final manager = IsolateManager.create(
        processBytes,
        workerName: 'workers/processBytes',
      );

      await manager.start();

      final data = Uint8List(1024);
      for (var i = 0; i < data.length; i++) {
        data[i] = i % 256;
      }

      // No transferables — data is copied
      final result = await manager.compute(data);

      expect(result.length, data.length);
      for (var i = 0; i < min(100, result.length); i++) {
        expect(result[i], (i + 1) % 256);
      }

      // Source buffer remains intact when not using transferables
      expect(data.buffer.lengthInBytes, 1024);

      await manager.stop();
    });

    test('ByteBuffer can be extracted to JSArrayBuffer', () {
      final bytes = Uint8List.fromList(<int>[1, 2, 3, 4]);

      final buffers = extractArrayBuffers(<Object>[bytes.buffer]).toDart;

      expect(buffers, hasLength(1));
      expect(buffers.single.toDart.lengthInBytes, 4);
      expect(
        Uint8List.view(buffers.single.toDart),
        orderedEquals(<int>[1, 2, 3, 4]),
      );
    });

    test('extractArrayBuffers accepts TypedData views and ByteData', () {
      final bytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final ints = Int32List.fromList(<int>[1, 2]);
      final data = ByteData(4);

      final buffers = extractArrayBuffers(<Object>[bytes, ints, data]);

      final dartBuffers = buffers.toDart;
      expect(dartBuffers, hasLength(3));
      expect(dartBuffers[0].toDart.lengthInBytes, 4);
      expect(dartBuffers[1].toDart.lengthInBytes, 8);
      expect(dartBuffers[2].toDart.lengthInBytes, 4);
    });

    test('extractArrayBuffers deduplicates same ByteBuffer passed twice', () {
      final buffer = Uint8List.fromList(<int>[1, 2, 3, 4]).buffer;

      final buffers = extractArrayBuffers(<Object>[buffer, buffer]).toDart;

      expect(buffers, hasLength(1));
      expect(buffers.single.toDart.lengthInBytes, 4);
    });

    test('extractArrayBuffers deduplicates views sharing one buffer', () {
      final backing = Uint8List.fromList(List<int>.generate(8, (i) => i));
      final first = Uint8List.view(backing.buffer, 0, 4);
      final second = Uint8List.view(backing.buffer, 2, 4);

      final buffers =
          extractArrayBuffers(<Object>[first, second, first.buffer]).toDart;

      expect(buffers, hasLength(1));
      expect(buffers.single.toDart.lengthInBytes, 8);
    });

    test('extractArrayBuffers deduplicates Uint8List and its buffer', () {
      final bytes = Uint8List.fromList(<int>[1, 2, 3, 4]);

      final buffers =
          extractArrayBuffers(<Object>[
            bytes,
            bytes.buffer,
          ]).toDart;

      expect(buffers, hasLength(1));
      expect(buffers.single.toDart.lengthInBytes, 4);
    });

    test(
      'extractArrayBuffers deduplicates raw JSArrayBuffer and Dart view',
      () {
        final raw = Uint8List.fromList(<int>[5, 6, 7, 8]).buffer.toJS;
        final view = Uint8List.view(raw.toDart);

        final buffers = extractArrayBuffers(<Object>[raw, view]).toDart;
        expect(buffers, hasLength(1));
        expect(buffers.single.toDart.lengthInBytes, 4);
        expect(
          Uint8List.view(buffers.single.toDart),
          orderedEquals(<int>[5, 6, 7, 8]),
        );

        final reversed = extractArrayBuffers(<Object>[view, raw]).toDart;
        expect(reversed, hasLength(1));
        expect(reversed.single.toDart.lengthInBytes, 4);
      },
    );

    test('extractArrayBuffers keeps distinct buffers in order', () {
      final short = Uint8List.fromList(<int>[1, 2]);
      final long = Uint8List.fromList(<int>[3, 4, 5, 6]);
      final data = ByteData(3);

      final buffers =
          extractArrayBuffers(<Object>[
            short,
            long,
            data,
            short.buffer,
            long,
          ]).toDart;

      expect(buffers, hasLength(3));
      expect(buffers[0].toDart.lengthInBytes, 2);
      expect(buffers[1].toDart.lengthInBytes, 4);
      expect(buffers[2].toDart.lengthInBytes, 3);
      expect(Uint8List.view(buffers[0].toDart), orderedEquals(<int>[1, 2]));
      expect(
        Uint8List.view(buffers[1].toDart),
        orderedEquals(<int>[3, 4, 5, 6]),
      );
    });

    test('should accept raw JSArrayBuffer in transferables list', () async {
      final manager = IsolateManager.create(
        processBytes,
        workerName: 'workers/processBytes',
        enableWasmTransferables: true,
      );

      await manager.start();

      final backing = Uint8List.fromList(
        List<int>.generate(256, (i) => i % 256),
      );
      final raw = backing.buffer.toJS;
      final aliased = Uint8List.view(raw.toDart);

      // Raw JSArrayBuffer and a Dart view over it collapse to one buffer.
      expect(
        extractArrayBuffers(<Object>[raw, aliased]).toDart,
        hasLength(1),
      );

      final result = await manager.compute(
        aliased,
        transferables: <Object>[raw, aliased],
      );

      expect(result.length, 256);
      for (var i = 0; i < result.length; i++) {
        expect(result[i], (i + 1) % 256);
      }
      await manager.stop();
    });

    test('should transfer Uint8List view with offset', () async {
      final manager = IsolateManager.create(
        processBytes,
        workerName: 'workers/processBytes',
        enableWasmTransferables: true,
      );

      await manager.start();

      final backing = Uint8List.fromList(List<int>.generate(64, (i) => i));
      final view = Uint8List.view(backing.buffer, 8, 16);
      final expected = <int>[for (final byte in view) (byte + 1) % 256];
      final originalBackingLength = backing.buffer.lengthInBytes;

      final result = await manager.compute(
        view,
        transferables: <Object>[backing.buffer],
      );

      expect(result.length, 16);
      expect(result, orderedEquals(expected));

      if (_isWasm) {
        expect(
          backing.buffer.lengthInBytes,
          originalBackingLength,
          reason:
              'dart2wasm copies/clones typed data into the JS heap; the '
              'source buffer is not detached even when a transfer list is sent.',
        );
      } else {
        expect(
          backing.buffer.lengthInBytes,
          0,
          reason: 'Source buffer should be detached after zero-copy transfer',
        );
      }

      await manager.stop();
    });

    test('WASM defaults to omitting transferables unless enabled', () async {
      // Default `enableWasmTransferables: false`: on dart2wasm compute omits
      // transferables before sending; on dart2js the transfer list is still
      // used. Transfer-list omission cannot be observed directly via buffer
      // state on dart2wasm (data is copied/cloned to the JS heap regardless), so
      // this pins the default-off contract: success + bytes.
      final manager = IsolateManager.create(
        processBytes,
        workerName: 'workers/processBytes',
      );
      await manager.start();

      final data = Uint8List.fromList(
        List<int>.generate(128, (i) => i % 256),
      );
      final expected = <int>[for (final byte in data) (byte + 1) % 256];
      final originalLength = data.buffer.lengthInBytes;

      final result = await manager.compute(
        data,
        transferables: <Object>[data.buffer],
      );

      expect(result.length, data.length);
      expect(result, orderedEquals(expected));

      if (_isWasm) {
        expect(data.buffer.lengthInBytes, originalLength);
      } else {
        expect(data.buffer.lengthInBytes, 0);
      }

      await manager.stop();
    });

    test('compute deduplicates duplicate transferables', () async {
      final manager = IsolateManager.create(
        processBytes,
        workerName: 'workers/processBytes',
        enableWasmTransferables: true,
      );

      await manager.start();

      final data = Uint8List(256);
      for (var i = 0; i < data.length; i++) {
        data[i] = i % 256;
      }
      final view = Uint8List.view(data.buffer, 0, data.length);

      final result = await manager.compute(
        data,
        transferables: <Object>[data, view, data.buffer],
      );

      expect(result.length, data.length);
      expect(result[0], 1);
      expect(result[255], 0);

      await manager.stop();
    });

    test('worker to main sendResultWithAutoTransfer transfers bytes', () async {
      final manager =
          IsolateManager<Map<Object?, Object?>, Uint8List>.createCustom(
            isolateFunctionBytesWithTransfer,
            workerName: 'workers/isolateFunctionBytesWithTransfer',
          );
      await manager.start();

      final input = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final result = await manager
          .compute(input)
          .timeout(const Duration(seconds: 15));

      final processed = result['processed'];
      expect(processed, isA<Uint8List>());
      expect(processed! as Uint8List, orderedEquals(<int>[2, 3, 4, 5]));

      final reversed = result['reversed'];
      expect(reversed, isA<Uint8List>());
      expect(reversed! as Uint8List, orderedEquals(<int>[5, 4, 3, 2]));

      final view = result['view'];
      expect(view, isA<Uint8List>());
      expect(view! as Uint8List, orderedEquals(<int>[3, 4, 5]));

      await manager.stop();
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('Future mode compute rejects transferables and recovers', () async {
      // No workerName or mapping → Future mode (runs without a Worker).
      final manager = IsolateManager.create(
        processBytesFuture,
        enableWasmTransferables: true,
      );
      await manager.start();

      final data = Uint8List(64);
      for (var i = 0; i < data.length; i++) {
        data[i] = i % 256;
      }

      final rejected = manager.compute(
        data,
        transferables: <Object>[data.buffer],
      );
      await expectLater(
        rejected,
        throwsA(isA<UnsupportedError>()),
      ).timeout(const Duration(seconds: 10));

      // The Future-mode isolate is freed after rejection and still works.
      final result = await manager
          .compute(data)
          .timeout(const Duration(seconds: 10));
      expect(result.length, data.length);
      expect(result[0], 1);

      await manager.stop();
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('Future mode sendResult rejects transferables', () async {
      final manager = IsolateManager<
        Map<String, Object?>,
        Map<String, Object?>
      >.createCustom(rejectSendResultWorker, enableWasmTransferables: true);
      await manager.start();

      final future = manager.compute(<String, Object?>{'trigger': true});
      await expectLater(
        future,
        throwsA(isA<UnsupportedError>()),
      ).timeout(const Duration(seconds: 10));

      await manager.stop();
    }, timeout: const Timeout(Duration(seconds: 20)));
  });
}
