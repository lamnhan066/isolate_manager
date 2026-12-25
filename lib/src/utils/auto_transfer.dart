import 'dart:collection';
import 'dart:typed_data';

import 'package:isolate_manager/src/isolate_manager.dart';

/// Extension to add automatic cross-platform transfer support to IsolateManagerController.
///
/// Automatically uses:
/// - TransferableTypedData on native platforms (when transferables are provided)
/// - ArrayBuffer transfer list on web platforms
extension AutoTransferExtension<R, P> on IsolateManagerController<R, P> {
  /// Send result with automatic transfer detection.
  ///
  /// Automatically finds transferables in [result] by traversing [Map] keys and
  /// values and [Iterable]s (lists, sets and lazy iterables). Fields of custom
  /// objects and records are not traversed.
  ///
  /// On web: Extracts ArrayBuffers from TypedData/ByteBuffer in [result]
  /// On native: Adds buffer references for the transfer codec, which rewrites
  /// references inside List, Map and Set containers
  ///
  /// Example:
  /// ```dart
  /// final bytes = Uint8List(1024);
  /// controller.sendResultWithAutoTransfer({'data': bytes});
  /// ```
  void sendResultWithAutoTransfer(R result) {
    final transferables = _extractTransferables(result);
    sendResult(result, transferables: transferables);
  }

  /// Recursively extract transferable objects from a data structure.
  ///
  /// Traverses [Map] keys and values and [Iterable]s (lists, sets and lazy
  /// iterables) to find TypedData/ByteBuffer objects and collects their
  /// buffers for transfer. Records and fields of custom objects are ignored.
  List<Object> _extractTransferables(dynamic data) {
    final transferables = <Object>[];
    final visited = HashSet<Object?>.identity();

    void extract(dynamic item) {
      if (item is ByteBuffer) {
        if (visited.add(item)) transferables.add(item);
      } else if (item is TypedData) {
        // TypedData (Uint8List, Int32List, etc.) implements List<int>, so it
        // must be checked before Iterable.
        if (visited.add(item)) transferables.add(item.buffer);
      } else if (item is Map) {
        if (!visited.add(item)) return;
        item.forEach((key, value) {
          extract(key);
          extract(value);
        });
      } else if (item is Iterable) {
        if (!visited.add(item)) return;
        item.forEach(extract);
      }
      // Ignore other types; records and custom object fields are not traversed.
    }

    extract(data);
    return transferables;
  }
}
