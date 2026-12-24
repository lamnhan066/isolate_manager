import 'dart:js_interop';
import 'dart:typed_data';

/// Extract JSArrayBuffers from Dart ByteBuffer/TypedData objects or raw
/// JSArrayBuffer objects for zero-copy transfer via `postMessage`.
///
/// Buffers are deduplicated by their underlying buffer (first occurrence
/// wins), because `postMessage` rejects transfer lists containing duplicate
/// ArrayBuffers.
JSArray<JSArrayBuffer> extractArrayBuffers(List<Object> transferables) {
  final buffers = <JSArrayBuffer>[];
  // ByteBuffer hashes are not consistent for equal wrappers on dart2wasm, so
  // compare with `==` instead of using a Set. Transfer lists are typically
  // small.
  final seenBuffers = <ByteBuffer>[];

  for (final item in transferables) {
    final ByteBuffer buffer;
    JSArrayBuffer? rawJsBuffer;

    // JS interop values in transfer lists are runtime-provided JSArrayBuffer objects.
    // We need this check so callers can pass raw JSArrayBuffer directly.
    // ignore: invalid_runtime_check_with_js_interop_types
    if (item is JSArrayBuffer) {
      buffer = item.toDart;
      rawJsBuffer = item;
    } else if (item is ByteBuffer) {
      buffer = item;
    } else if (item is TypedData) {
      buffer = item.buffer;
    } else {
      // Ignore non-transferable items silently.
      continue;
    }

    if (seenBuffers.any((seen) => seen == buffer)) continue;
    seenBuffers.add(buffer);
    buffers.add(rawJsBuffer ?? buffer.toJS);
  }

  return buffers.toJS;
}
