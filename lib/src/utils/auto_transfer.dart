import 'dart:collection';
import 'dart:typed_data';

import 'package:isolate_manager/src/isolate_manager.dart';

/// Extension to add automatic cross-platform transfer support to IsolateManagerController.
///
/// Automatically uses:
/// - TransferableTypedData on native platforms (when transferables are provided)
/// - ArrayBuffer transfer list on web platforms
extension AutoTransferExtension<R, P> on IsolateManagerController<R, P> {
  /// Send result with automatic zero-copy transfer detection.
  ///
  /// On web: Extracts ArrayBuffers from TypedData/ByteBuffer in [result]
  /// On native: Uses TransferableTypedData for extracted buffers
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
  /// Searches through Maps and Lists to find TypedData/ByteBuffer objects
  /// and collects them for zero-copy transfer.
  List<Object> _extractTransferables(dynamic data) {
    final transferables = <Object>[];
    final visited = HashSet<Object?>.identity();

    void extract(dynamic item) {
      if (item is ByteBuffer) {
        if (visited.add(item)) transferables.add(item);
      } else if (item is TypedData) {
        if (visited.add(item)) transferables.add(item.buffer);
      } else if (item is Map) {
        if (!visited.add(item)) return;
        item.values.forEach(extract);
      } else if (item is List) {
        if (!visited.add(item)) return;
        item.forEach(extract);
      }
      // Ignore other types
    }

    extract(data);
    return transferables;
  }
}
