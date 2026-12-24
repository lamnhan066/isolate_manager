part of 'isolate_manager.dart';

/// This method only use to create a custom isolate.
class IsolateManagerController<R, P> {
  /// This method only use to create a custom isolate.
  ///
  /// The [params] is a default parameter of a custom isolate function.
  /// `onDispose` will be called when the controller is disposed.
  ///
  /// [enableWasmTransferables] enables transferables for isolate-to-main
  /// messages on WASM. Defaults to `false`, matching [IsolateManager].
  IsolateManagerController(
    dynamic params, {
    void Function()? onDispose,
    bool enableWasmTransferables = false,
  }) : _delegate = IsolateManagerControllerImpl<R, P>(
         params,
         onDispose: onDispose,
         enableWasmTransferables: enableWasmTransferables,
       );
  final IsolateManagerControllerImpl<R, P> _delegate;

  /// Mark the isolate as initialized.
  ///
  /// This method is automatically applied when using `IsolateManagerFunction.customFunction`
  /// and `IsolateManagerFunction.workerFunction`.
  void initialized() => _delegate.initialized();

  /// Close this `IsolateManagerController`.
  Future<void> close() => _delegate.close();

  /// Get initial parameters when you create the IsolateManager. For internal use only.
  dynamic get _initialParams => _delegate.initialParams;

  /// This parameter is only used for Isolate. Use to listen for values from the main application.
  Stream<P> get onIsolateMessage => _delegate.onIsolateMessage;

  /// Send values from Isolate to the main application (to `onMessage`).
  ///
  /// [transferables] - Optional list of transferable objects (e.g., ByteBuffer,
  /// TypedData) sent instead of copied. On native platforms they are encoded as
  /// `TransferableTypedData`. On web they require a Worker (`workerName`);
  /// Future mode rejects them with `UnsupportedError`. On WASM they are omitted
  /// by default unless `enableWasmTransferables` is `true`.
  void sendResult(R result, {List<Object>? transferables}) =>
      _delegate.sendResult(result, transferables: transferables);

  /// Send the `Exception` to the main app.
  void sendResultError(IsolateException exception) =>
      _delegate.sendResultError(exception);
}
