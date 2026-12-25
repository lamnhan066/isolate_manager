@TestOn('vm')
library;

import 'dart:async';
import 'dart:isolate';

import 'package:isolate_manager/src/base/contactor/isolate_contactor_controller/isolate_contactor_controller_stub.dart';
import 'package:isolate_manager/src/base/contactor/models/isolate_port.dart';
import 'package:stream_channel/isolate_channel.dart';
import 'package:test/test.dart';

void main() {
  group('IsolateContactorControllerImpl stub', () {
    test('reports cast failures on main and isolate ports', () async {
      final receivePort = ReceivePort();
      final controller = IsolateContactorControllerImpl<String, String>(
        receivePort,
        onDispose: null,
        converter: null,
        workerConverter: null,
        debugMode: true,
      );
      final peer = IsolateChannel<dynamic>.connectSend(receivePort.sendPort);

      final mainErrors = <Object?>[];
      final isolateErrors = <Object?>[];
      final mainSub = controller.onMessage.listen(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          mainErrors.add(error);
        },
      );
      final isolateSub = controller.onIsolateMessage.listen(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          isolateErrors.add(error);
        },
      );

      peer.sink.add(<IsolatePort, dynamic>{IsolatePort.main: 123});
      peer.sink.add(<IsolatePort, dynamic>{IsolatePort.isolate: 123});

      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(mainErrors, hasLength(1));
      expect(mainErrors.single, isA<TypeError>());
      expect(isolateErrors, hasLength(1));
      expect(isolateErrors.single, isA<TypeError>());

      await mainSub.cancel();
      await isolateSub.cancel();
      await controller.close();
      await peer.sink.close();
      receivePort.close();
    });
  });
}
