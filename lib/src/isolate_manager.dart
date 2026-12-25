import 'dart:async';

import 'package:isolate_manager/isolate_manager.dart';
import 'package:isolate_manager/src/base/isolate_contactor.dart';
import 'package:isolate_manager/src/isolate_manager_controller/web.dart'
    if (dart.library.io) 'isolate_manager_controller/stub.dart';
import 'package:isolate_manager/src/models/isolate_queue.dart';
import 'package:isolate_manager/src/utils/converter.dart';
import 'package:isolate_manager/src/utils/normalize_path.dart';
import 'package:isolate_manager/src/utils/print.dart';

part 'isolate_manager_controller.dart';

/// Type for the callback of the isolate.
typedef IsolateCallback<R> = FutureOr<bool> Function(R value);

/// Create a new [IsolateManager] instance by using [IsolateManager.create],
/// [IsolateManager.createCustom] or [IsolateManager.createShared].
class IsolateManager<R, P> {
  /// Creates a new IsolateManager for isolate-based computations.
  ///
  /// [isolateFunction] is the function to be run in each isolate.
  ///
  /// Use [workerName] (or a pre-defined mapping in [_workerMappings]) to utilize
  /// a named worker JS file on the Web.
  ///
  /// [concurrent] decides how many isolates to spawn.
  ///
  /// Transforms results using [converter] and [workerConverter] before returning them.
  ///
  /// When [enableWasmConverter] is `true` (default), the `int` type is automatically
  /// converted back to its intended type during message passing between web workers.
  /// This ensures proper type handling in WebAssembly environments.
  ///
  /// The conversion pipeline applies WASM conversions first, then passes results through
  /// any custom converter functions provided.
  ///
  /// When [enableWasmTransferables] is `false` (default), `transferables` are omitted
  /// when targeting WebAssembly (WASM) to avoid unnecessary overhead, as WASM does not
  /// benefit from zero-copy transfers. Set to `true` to force the use of transferables
  /// even on WASM.
  ///
  /// Control the Queue strategy via [queueStrategy] with the following basic
  /// strategies:
  ///   - [UnlimitedStrategy] - default.
  ///   - [DropNewestStrategy]
  ///   - [DropOldestStrategy]
  ///   - [RejectIncomingStrategy]
  ///
  /// [isDebug] enables debug logs when set to true.
  IsolateManager.create(
    IsolateFunction<R, P> this.isolateFunction, {
    String? workerName,
    String debugName = 'normal',
    this.concurrent = 1,
    this.converter,
    this.workerConverter,
    QueueStrategy<R, P>? queueStrategy,
    this.enableWasmConverter = true,
    this.enableWasmTransferables = false,
    this.isDebug = false,
  }) : isCustomIsolate = false,
       queueStrategy = queueStrategy ?? UnlimitedStrategy(),
       _debugName = debugName,
       _workerName = normalizePath(workerName) {
    IsolateContactor.debugLogPrefix = debugLogPrefix;
  }

  /// Creates a new [IsolateManager] instance with a custom isolate function.
  ///
  /// [isolateFunction] is the user-defined function to be run in each isolate.
  ///
  /// Use [workerName] (or a pre-defined mapping in [_workerMappings]) to utilize
  /// a named worker JS file on the Web.
  ///
  /// [concurrent] decides how many isolates to spawn.
  ///
  /// Transforms results using [converter] and [workerConverter] before returning them.
  ///
  /// When [enableWasmConverter] is `true` (default), the `int` type is automatically
  /// converted back to its intended type during message passing between web workers.
  /// This ensures proper type handling in WebAssembly environments.
  ///
  /// The conversion pipeline applies WASM conversions first, then passes results through
  /// any custom converter functions provided.
  ///
  /// When [enableWasmTransferables] is `false` (default), `transferables` are omitted
  /// when targeting WebAssembly (WASM) to avoid unnecessary overhead, as WASM does not
  /// benefit from zero-copy transfers. Set to `true` to force the use of transferables
  /// even on WASM.
  ///
  /// Control the Queue strategy via [queueStrategy] with the following basic
  /// strategies:
  ///   - [UnlimitedStrategy] - default.
  ///   - [DropNewestStrategy]
  ///   - [DropOldestStrategy]
  ///   - [RejectIncomingStrategy]
  ///
  /// Set [isDebug] to `true` to enable debug logs.
  IsolateManager.createCustom(
    IsolateCustomFunction this.isolateFunction, {
    String? workerName,
    String debugName = 'custom',
    this.concurrent = 1,
    this.converter,
    this.workerConverter,
    QueueStrategy<R, P>? queueStrategy,
    this.enableWasmConverter = true,
    this.enableWasmTransferables = false,
    this.isDebug = false,
  }) : isCustomIsolate = true,
       queueStrategy = queueStrategy ?? UnlimitedStrategy(),
       _debugName = debugName,
       _workerName = normalizePath(workerName) {
    // Set the debug log prefix.
    IsolateContactor.debugLogPrefix = debugLogPrefix;
  }

  /// Registers a custom exception type with the IsolateException system.
  ///
  /// This allows for serialization and deserialization of specialized exception types
  /// across isolate boundaries.
  ///
  /// Parameters:
  ///   [exception] - A factory function that creates instances of this exception type
  ///
  /// Throws an [AssertionError] if the factory is already registered.
  static void registerException(IsolateExceptionFactory exception) {
    IsolateException.register(exception);
  }

  /// Unregisters a custom exception type from the IsolateException system.
  ///
  /// This removes a previously registered exception type, preventing it from being
  /// automatically deserialized.
  ///
  /// Parameters:
  ///   [exception] - A factory function that creates instances of this exception type
  static void unregisterException(IsolateExceptionFactory exception) {
    IsolateException.unregister(exception);
  }

  /// Executes [computation] in a one-off isolate and returns its result.
  /// This function behaves similarly to `Isolate.run` but also supports Web Workers.
  ///
  /// When a [workerName] is provided, the corresponding Web Worker is used,
  /// and [workerParameter] is passed to the worker.
  ///
  /// Transforms results using [converter] and [workerConverter] before returning them.
  ///
  /// When [enableWasmConverter] is `true` (default), numeric values are automatically
  /// converted back to their intended types during message passing between isolates
  /// or web workers. This ensures proper type handling in WebAssembly environments.
  ///
  /// The conversion pipeline applies WASM conversions first, then passes results through
  /// any custom converter functions provided.
  ///
  /// Example:
  /// ```dart
  /// @isolateManagerWorker
  /// int fibonacciRecursive(int n) {
  ///   if (n == 0) return 0;
  ///   if (n == 1) return 1;
  ///   return fibonacciRecursive(n - 1) + fibonacciRecursive(n - 2);
  /// }
  ///
  /// final fibo40 = await IsolateManager.run(
  ///   () => fibonacciRecursive(40),
  ///   workerName: 'fibonacciRecursive',
  ///   workerParameter: 40,
  /// );
  /// ```
  ///
  /// [transferables] - Optional list of transferable objects forwarded to
  /// [compute]. See [compute] for supported types and platform behavior.
  ///
  /// Set [isDebug] to `true` to enable debug logging.
  static Future<R> run<R>(
    FutureOr<R> Function() computation, {
    String? workerName,
    String debugName = 'normal',
    Object? workerParameter,
    IsolateConverter<R>? converter,
    IsolateConverter<R>? workerConverter,
    bool enableWasmConverter = true,
    bool enableWasmTransferables = false,
    List<Object>? transferables,
    bool isDebug = false,
  }) {
    return runFunction<R, Object?>(
      (_) => computation(),
      workerParameter,
      workerName: workerName,
      debugName: debugName,
      converter: converter,
      workerConverter: workerConverter,
      enableWasmConverter: enableWasmConverter,
      enableWasmTransferables: enableWasmTransferables,
      transferables: transferables,
      isDebug: isDebug,
    );
  }

  /// Executes [function] in a dedicated, one-off isolate and returns its result.
  ///
  /// This method behaves similarly to `Isolate.run`, but with additional support for
  /// web Workers when a [workerName] is provided. The [workerName] is automatically
  /// assigned if previously mapped via [addWorkerMapping] or a generator.
  ///
  /// Transforms results using [converter] and [workerConverter] before returning them.
  ///
  /// When [enableWasmConverter] is `true` (default), numeric values are automatically
  /// converted back to their intended types during message passing between isolates
  /// or web workers. This ensures proper type handling in WebAssembly environments.
  ///
  /// The conversion pipeline applies WASM conversions first, then passes results through
  /// any custom converter functions provided.
  ///
  /// Example:
  /// ```dart
  /// @isolateManagerWorker
  /// int fibonacciRecursive(int n) {
  ///   if (n == 0) return 0;
  ///   if (n == 1) return 1;
  ///   return fibonacciRecursive(n - 1) + fibonacciRecursive(n - 2);
  /// }
  ///
  /// final result = await IsolateManager.runFunction(fibonacciRecursive, 40);
  /// ```
  ///
  /// [transferables] - Optional list of transferable objects forwarded to
  /// [compute]. See [compute] for supported types and platform behavior.
  ///
  /// Set [isDebug] to `true` to enable debug logging.
  static Future<R> runFunction<R, P>(
    IsolateFunction<R, P> function,
    P parameter, {
    String? workerName,
    String debugName = 'normal',
    IsolateConverter<R>? converter,
    IsolateConverter<R>? workerConverter,
    bool enableWasmConverter = true,
    bool enableWasmTransferables = false,
    List<Object>? transferables,
    bool isDebug = false,
  }) async {
    final im = IsolateManager<R, P>.create(
      function,
      workerName: workerName,
      debugName: debugName,
      converter: converter,
      workerConverter: workerConverter,
      enableWasmConverter: enableWasmConverter,
      enableWasmTransferables: enableWasmTransferables,
      isDebug: isDebug,
    );

    await im.start();
    try {
      return await im.compute(parameter, transferables: transferables);
    } finally {
      await im.stop();
    }
  }

  /// Executes [function] in a dedicated, one-off isolate and returns its result.
  ///
  /// This method behaves similarly to `Isolate.run`, but with additional support for
  /// web Workers when a [workerName] is provided. The [workerName] is automatically
  /// assigned if previously mapped via [addWorkerMapping] or a generator.
  ///
  /// If [callback] is provided, it will be invoked with intermediate results before
  /// returning the final result. The [callback] should return `true` to indicate
  /// the final result has been received.
  ///
  /// Transforms results using [converter] and [workerConverter] before returning them.
  ///
  /// When [enableWasmConverter] is `true` (default), numeric values are automatically
  /// converted back to their intended types during message passing between isolates
  /// or web workers. This ensures proper type handling in WebAssembly environments.
  ///
  /// The conversion pipeline applies WASM conversions first, then passes results through
  /// any custom converter functions provided.
  ///
  /// Example:
  /// ```dart
  /// @isolateManagerCustomWorker
  /// void customFibonacciFunction(dynamic params) {
  ///  IsolateManagerFunction.customFunction<int, int>(
  ///     params,
  ///     onEvent: (IsolateManagerController<int, int> controller, int message) {
  ///       return fibonacciRecursive(message);
  ///     },
  ///   );
  /// }
  ///
  /// int fibonacciRecursive(int n) {
  ///   if (n == 0) return 0;
  ///   if (n == 1) return 1;
  ///   return fibonacciRecursive(n - 1) + fibonacciRecursive(n - 2);
  /// }
  ///
  /// final result = await IsolateManager.runCustomFunction(
  ///   customFibonacciFunction,
  ///   40,
  /// );
  /// ```
  ///
  /// [transferables] - Optional list of transferable objects forwarded to
  /// [compute]. See [compute] for supported types and platform behavior.
  ///
  /// Set [isDebug] to `true` to enable debug logging.
  static Future<R> runCustomFunction<R, P>(
    IsolateCustomFunction function,
    P parameter, {
    String? workerName,
    String debugName = 'custom',
    IsolateConverter<R>? converter,
    IsolateConverter<R>? workerConverter,
    IsolateCallback<R>? callback,
    bool enableWasmConverter = true,
    bool enableWasmTransferables = false,
    List<Object>? transferables,
    bool isDebug = false,
  }) async {
    final im = IsolateManager<R, P>.createCustom(
      function,
      workerName: workerName,
      debugName: debugName,
      converter: converter,
      workerConverter: workerConverter,
      enableWasmConverter: enableWasmConverter,
      enableWasmTransferables: enableWasmTransferables,
      isDebug: isDebug,
    );

    await im.start();
    try {
      return await im.compute(
        parameter,
        callback: callback,
        transferables: transferables,
      );
    } finally {
      await im.stop();
    }
  }

  /// Create multiple long live isolates for computation. This method can be used
  /// to compute multiple functions.
  ///
  /// [concurrent] is a number of isolates that you want to create.
  ///
  /// Set [useWorker] to `true` if you want to use the Worker on the Web.
  ///
  /// [workerConverter] is a converter for the worker, the data from the worker
  /// will be directly sent to this method to convert to the result format that
  /// you want to.
  ///
  /// Predefine the mapping between a function and a name of worker function
  /// using the [workerMappings], so we can ignore the `workerName` parameter
  /// when we compute a function multiple times.
  ///
  /// Set [autoStart] to `false` if you want to call the `start()` method manually.
  ///
  /// If the generated Worker is put inside a folder (such as `workers`), the [subPath]
  /// needs to be set to `workers`.
  ///
  /// Control the Queue strategy via [queueStrategy] with the following basic
  /// strategies:
  ///   - [UnlimitedStrategy] - default.
  ///   - [DropNewestStrategy]
  ///   - [DropOldestStrategy]
  ///   - [RejectIncomingStrategy]
  ///
  /// Set [isDebug] to `true` if you want to print the debug log.
  static IsolateManagerShared createShared({
    int concurrent = 1,
    bool useWorker = false,
    String debugName = 'shared',
    Object? Function(dynamic)? workerConverter,
    Map<Function, String>? workerMappings,
    bool autoStart = true,
    String subPath = '',
    int maxQueueCount = 0,
    QueueStrategy<Object?, List<dynamic>>? queueStrategy,
    bool enableWasmConverter = true,
    bool isDebug = false,
  }) => IsolateManagerShared(
    concurrent: concurrent,
    useWorker: useWorker,
    debugName: debugName,
    workerConverter: workerConverter,
    workerMappings: workerMappings ?? _workerMappings,
    autoStart: autoStart,
    subPath: subPath,
    queueStrategy: queueStrategy,
    enableWasmConverter: enableWasmConverter,
    isDebug: isDebug,
  );

  /// Debug logs prefix.
  static String debugLogPrefix = 'Isolate Manager';

  /// Store the global mappings between functions and Workers.
  static final _workerMappings = <Function, String>{};

  /// Adds a mapping between a function and a Worker.
  ///
  /// This method is used by the generator to associate an [IsolateFunction] with a
  /// unique worker name. If the function is already mapped and [overwrite] is `false`,
  /// an [IsolateException] will be thrown. To update an existing mapping, set [overwrite] to `true`.
  ///
  /// - [function]: The function to be mapped.
  /// - [name]: The unique worker name associated with the function.
  /// - [overwrite]: If `true`, replaces an existing mapping; otherwise, throws an [IsolateException].
  static void addWorkerMapping<R, P>(
    IsolateFunction<R, P> function,
    String name, {
    bool overwrite = false,
  }) {
    final contains = _workerMappings.containsKey(function);

    if (contains && !overwrite) {
      throw IsolateException(
        'The function `$function` is already mapped to `${_workerMappings[function]}`.\n'
        'To replace the existing mapping, set `overwrite` to `true` when calling `IsolateManager.addWorkerMapping`.',
      );
    }

    _workerMappings[function] = normalizePath(name)!;
  }

  /// Clears all worker mappings.
  ///
  /// This method removes all stored function-to-worker associations,
  /// effectively resetting the mapping. It should be used with caution,
  /// as it erases all previously registered workers.
  static void clearWorkerMappings() {
    _workerMappings.clear();
  }

  /// Number of concurrent isolates.
  final int concurrent;

  /// Isolate function.
  final Object isolateFunction;

  /// Logical name for the isolate manager.
  final String? _debugName;

  /// Name of the `Worker` without the extension.
  ///
  /// Ex: Worker: `worker.js` => workerName: 'worker;
  ///     Worker: `workers/worker.js` => workerName: 'workers/worker'
  String get workerName =>
      _workerName ?? _workerMappings[isolateFunction] ?? '';
  final String? _workerName;

  /// Is using your own isolate function.
  final bool isCustomIsolate;

  /// Allow print debug log.
  final bool isDebug;

  /// Get value as stream.
  Stream<R> get stream => _streamController.stream;

  /// Convert the result received from the isolate before getting real result.
  /// This function useful when the result received from the isolate is different
  /// from the return type.
  final IsolateConverter<R>? converter;

  /// Convert the result received from the isolate before getting real result.
  /// This function useful when the result received from the isolate is different
  /// from the return type.
  ///
  /// This function only available in `Worker` mode on Web platform.
  final IsolateConverter<R>? workerConverter;

  /// Get current number of queues.
  int get queuesLength => queueStrategy.queuesCount;

  /// Strategy to control a new (incoming) computation.
  ///
  /// Basic strategies:
  ///   - [UnlimitedStrategy] - default.
  ///   - [DropNewestStrategy]
  ///   - [DropOldestStrategy]
  ///   - [RejectIncomingStrategy]
  final QueueStrategy<R, P> queueStrategy;

  /// Flag to enable WebAssembly type conversion for numerical values.
  ///
  /// When an application is compiled to WebAssembly (WASM), JavaScript represents all
  /// numeric types as IEEE-754 doubles. This causes integer types (`int`, `List<int>`,
  /// `Iterable<int>`, etc.) to be automatically converted to `double` during serialization.
  ///
  /// When this flag is set to `true`, the isolate manager will automatically convert
  /// numeric values back to their intended types during message passing. This ensures
  /// type consistency between Dart and WASM/JavaScript environments.
  ///
  /// Default is `true`. Enable this when working with integer data in WASM environments.
  final bool enableWasmConverter;

  /// Flag to enable transferables on WebAssembly (WASM).
  ///
  /// When an application is compiled to WebAssembly (WASM), using `transferables` for
  /// zero-copy data transfer does not provide performance benefits and may add unnecessary
  /// overhead, as WASM linear memory must still be copied to the JS heap.
  ///
  /// When this flag is `false` (default), `transferables` are automatically omitted
  /// when targeting WASM. Set to `true` to force the use of transferables even on WASM.
  final bool enableWasmTransferables;

  /// If you want to call the [start] method manually without `await`, you can `await`
  /// later by using [ensureStarted] to ensure that all the isolates are started.
  Future<void> get ensureStarted => _startedCompleter.future;

  /// To check if the [start] method is completed or not.
  bool get isStarted => _startedCompleter.isCompleted;

  /// `Map<IsolateContactor instance, isBusy>`.
  final Map<IsolateContactor<R, P>, bool> _isolates =
      <IsolateContactor<R, P>, bool>{};

  /// Controller for stream.
  final StreamController<R> _streamController = StreamController.broadcast();
  late StreamSubscription<dynamic> _streamSubscription;

  /// Is the `start` method is starting.
  bool _isStarting = false;

  /// Control when the `start` method is completed.
  Completer<void> _startedCompleter = Completer();

  /// A default function for using the [IsolateManager.create] method.
  static void _defaultIsolateFunction<R, P>(dynamic params) {
    unawaited(
      IsolateManagerFunction.customFunction<R, P>(
        params,
        onEvent: (controller, message) {
          final function = controller._initialParams;
          return (function as Function)(message) as FutureOr<R>;
        },
      ),
    );
  }

  /// Initialize the instance. This method can be called manually or will be
  /// called when the first `compute()` has been made.
  Future<void> start() async {
    // This instance is stoped.
    if (_streamController.isClosed) {
      throw const IsolateException('The IsolateManager is already stopped.');
    }

    // Return here if this method is already completed.
    if (_startedCompleter.isCompleted) return;

    // If this method has already been called, it will wait for completion.
    if (_isStarting) return _startedCompleter.future;

    // Mark as the `start()` is starting.
    _isStarting = true;

    if (isCustomIsolate) {
      // Create the custom isolates.
      final debugNames = List<String>.generate(
        concurrent,
        (index) => _buildIsolateDebugName(index + 1),
      );
      await Future.wait(<Future<void>>[
        for (final debugName in debugNames)
          IsolateContactor.createCustom<R, P>(
            isolateFunction as IsolateCustomFunction,
            workerName: workerName,
            initialParams: null,
            debugName: debugName,
            converter:
                (value) => converterHelper(
                  value,
                  customConverter: converter,
                  enableWasmConverter: enableWasmConverter,
                ),
            // Web Worker-only converter; the VM isolate channel never
            // invokes it.
            // coverage:ignore-start
            workerConverter:
                (value) => converterHelper(
                  value,
                  customConverter: workerConverter,
                  enableWasmConverter: enableWasmConverter,
                ),
            // coverage:ignore-end
            debugMode: isDebug,
          ).then(
            (value) =>
                _isolates.addAll(<IsolateContactor<R, P>, bool>{value: false}),
          ),
      ]);
    } else {
      // Create isolates with the internal method.
      final debugNames = List<String>.generate(
        concurrent,
        (index) => _buildIsolateDebugName(index + 1),
      );
      await Future.wait(<Future<void>>[
        for (final debugName in debugNames)
          IsolateContactor.createCustom<R, P>(
            _defaultIsolateFunction<R, P>,
            initialParams: isolateFunction as IsolateFunction<R, P>,
            workerName: workerName,
            debugName: debugName,
            converter:
                (value) => converterHelper(
                  value,
                  customConverter: converter,
                  enableWasmConverter: enableWasmConverter,
                ),
            // Web Worker-only converter; the VM isolate channel never
            // invokes it.
            // coverage:ignore-start
            workerConverter:
                (value) => converterHelper(
                  value,
                  customConverter: workerConverter,
                  enableWasmConverter: enableWasmConverter,
                ),
            // coverage:ignore-end
            debugMode: isDebug,
          ).then((value) => _isolates[value] = false),
      ]);
    }

    _streamSubscription = _streamController.stream.listen(
      (_) => _executeQueue(),
      onError: (_, _) => _executeQueue(),
    );

    _executeQueue();

    // Mark the `start()` to be completed.
    _startedCompleter.complete();
  }

  /// Pauses the isolate manager, stopping all current operations without terminating the instance.
  ///
  /// This method:
  /// - Cancels all running isolate operations
  /// - Clears the task queue
  /// - Resets the internal state
  /// - Maintains the stream controller active
  ///
  /// Unlike [stop], this allows the manager to be restarted later with [start] or [restart]
  /// without creating a new instance.
  ///
  /// Throws [IsolateException] if the manager has already been stopped.
  Future<void> pause() async {
    if (_streamController.isClosed) {
      throw const IsolateException(
        'Cannot pause IsolateManager: Instance is already stopped. Create a new instance to perform operations.',
      );
    }

    if (_isStarting) {
      // If the `start()` method is still running, wait for it to complete.
      await ensureStarted;
    } else {
      printDebug(
        () =>
            'Pause operation skipped: IsolateManager is not active. No isolates are running.',
      );
      return;
    }

    _isStarting = false;
    _startedCompleter = Completer();
    queueStrategy.clear();
    await Future.wait(<Future<void>>[
      for (final isolate in _isolates.keys) isolate.dispose(),
      _streamSubscription.cancel(),
    ]);
    _isolates.clear();
  }

  /// Stops and completely terminates the isolate manager instance.
  ///
  /// This method:
  /// - Cancels all running isolate operations
  /// - Closes the stream controller, preventing any future operations
  /// - Releases all resources associated with this isolate manager
  ///
  /// After calling this method, the isolate manager cannot be restarted.
  ///
  /// This permanently releases all resources and closes the stream controller.
  /// If [start] or [restart] is called after stopping, an [IsolateException]
  /// will be thrown.
  ///
  /// To temporarily suspend operations with the ability to resume later,
  /// use [pause] instead.
  ///
  /// Returns a [Future] that completes when all resources have been released.
  Future<void> stop() async {
    if (_streamController.isClosed) {
      printDebug(
        () => 'Stop operation skipped: IsolateManager is already stopped.',
      );
      return;
    }

    await pause();
    await _streamController.close();
  }

  /// Restarts the isolate manager by stopping and restarting all isolates.
  ///
  /// This method:
  /// 1. Pauses all running isolates
  /// 2. Clears the queue state
  /// 3. Creates new isolates with the original configuration
  ///
  /// This is useful when you need to:
  /// - Reset the isolate's internal state
  /// - Recover from error conditions
  /// - Apply new configuration changes
  ///
  /// Note: Any pending tasks in the queue will be lost during restart.
  /// Throws [IsolateException] if the manager is already stopped.
  Future<void> restart() async {
    if (_streamController.isClosed) {
      throw const IsolateException(
        'Cannot restart IsolateManager: Instance is already stopped. Create a new instance to perform operations.',
      );
    }

    await pause();
    await start();
  }

  /// Compute isolate manager with [R] is return type.
  ///
  /// You can use [callback] to be able to receive many values before receiving
  /// the final result that is returned from the [call] method. The final
  /// result will be returned when the callback returns `true`. If you want a
  /// computation runs as soon as possible, you can set the [priority] to `true`
  /// to promote it to the top of the Queue.
  ///
  /// Ex:
  ///
  /// Without callback, the first value received from the Isolate is always the
  /// final value:
  ///
  /// ```dart
  /// final result = await isolate(params); // Get only the first result from the isolate
  /// ```
  ///
  /// With callback, only the `true` value is the final value, so all other values
  /// is marked as the progress values:
  ///
  /// ``` dart
  /// final result = await isolate.compute(params, (value) {
  ///       if (value is int) {
  ///         // Do something here with the value that will be not returned to the `result`.
  ///         print('progress: $value');
  ///         return false;
  ///       }
  ///
  ///       // The value is not `int` and will be returned to the `result` as the final result.
  ///       return true;
  ///  });
  /// ```
  Future<R> call(
    P params, {
    IsolateCallback<R>? callback,
    bool priority = false,
    List<Object>? transferables,
  }) => compute(
    params,
    callback: callback,
    priority: priority,
    transferables: transferables,
  );

  ///  Similar to the [compute], for who's using IsolateContactor.
  Future<R> sendMessage(
    P params, {
    IsolateCallback<R>? callback,
    bool priority = false,
    List<Object>? transferables,
  }) => compute(
    params,
    callback: callback,
    priority: priority,
    transferables: transferables,
  );

  /// Compute isolate manager with [R] is return type.
  ///
  /// You can use [callback] to be able to receive many values before receiving
  /// the final result that is returned from the [compute] method. The final
  /// result will be returned when the callback returns `true`. If you want a
  /// computation runs as soon as possible, you can set the [priority] to `true`
  /// to promote it to the top of the Queue.
  ///
  /// Ex:
  ///
  /// Without callback, the first value received from the Isolate is always the
  /// final value:
  ///
  /// ```dart
  /// final result = await isolate.compute(params); // Get only the first result from the isolate
  /// ```
  ///
  /// With callback, only the `true` value is the final value, so all other values
  /// is marked as the progress values:
  ///
  /// ``` dart
  /// final result = await isolate.compute(params, (value) {
  ///       if (value is int) {
  ///         // Do something here with the value that will be not returned to the `result`.
  ///         print('progress: $value');
  ///         return false;
  ///       }
  ///
  ///       // The value is not `int` and will be returned to the `result` as the final result.
  ///       return true;
  ///  });
  /// ```
  ///
  /// [transferables] - Optional list of `TransferableTypedData`, `TypedData`
  /// views, or `ByteBuffer`s to transfer with the payload. On native (VM) the
  /// codec copies the whole underlying buffer once into a
  /// `TransferableTypedData` and sends it in O(1); the source buffer remains
  /// usable afterwards. On web with dart2js the buffers are transferred via
  /// the `postMessage` transfer list, which requires a Worker via [workerName]
  /// (Future mode without `workerName` rejects transferables with
  /// `UnsupportedError`). On WASM transferables are omitted by default unless
  /// `enableWasmTransferables` is `true`. Unsupported items are ignored with a
  /// debug warning in debug builds.
  ///
  /// [call] and [sendMessage] delegate to [compute] with the same parameters.
  Future<R> compute(
    P params, {
    IsolateCallback<R>? callback,
    bool priority = false,
    List<Object>? transferables,
  }) async {
    await start();

    // Omit transferables on WASM unless explicitly enabled
    final effectiveTransferables =
        (!enableWasmTransferables && kIsWasm) ? null : transferables;

    final queue = IsolateQueue<R, P>(
      params,
      callback,
      transferables: effectiveTransferables,
    );
    queueStrategy.add(queue, addToTop: priority);
    _executeQueue();

    return queue.completer.future;
  }

  /// Exccute the element in the queues.
  void _executeQueue() {
    printDebug(() => 'Number of queues: ${queueStrategy.queuesCount}');
    for (final isolate in _isolates.keys) {
      /// Allow calling `compute` before `start`.
      if (queueStrategy.hasNext() && _isolates[isolate] == false) {
        final queue = queueStrategy.getNext();
        unawaited(_execute(isolate, queue));
      }
    }
  }

  /// Send and recieve value.
  Future<R> _execute(
    IsolateContactor<R, P> isolate,
    IsolateQueue<R, P> queue,
  ) async {
    // Mark the current isolate as busy.
    _isolates[isolate] = true;

    StreamSubscription<dynamic>? sub;
    sub = isolate.onMessage.listen(
      (event) async {
        if (await queue.callback(event)) {
          await sub?.cancel();

          // Send the result back to the main app.
          _streamController.sink.add(event);
          queue.completer.complete(event);

          // Mark the current isolate as free.
          _isolates[isolate] = false;
        }
      },
      onError: (Object error, StackTrace stackTrace) async {
        await sub?.cancel();

        // Send the exception back to the main app.
        _streamController.sink.addError(error, stackTrace);
        queue.completer.completeError(error, stackTrace);

        // Mark the current isolate as free.
        _isolates[isolate] = false;
      },
    );

    try {
      await isolate.sendMessage(
        queue.params,
        transferables: queue.transferables,
      );
      // To catch both Error and Exception
      // ignore: avoid_catches_without_on_clauses
    } catch (_) {
      /* Do not need to catch the Exception here because it's catched in the above Stream */
    }

    return queue.completer.future;
  }

  /// Print logs if [isDebug] is true
  void printDebug(Object? Function() object) {
    debugPrinter(object, debug: isDebug);
  }

  static int _globalIsolateCount = 0;

  String _buildIsolateDebugName(int index) {
    final globalName = 'Isolate-${++_globalIsolateCount}';
    final trimmedDebugName = _debugName?.trim();
    final debugNameSegment =
        (trimmedDebugName == null || trimmedDebugName.isEmpty)
            ? ''
            : '-$trimmedDebugName';
    return '$globalName$debugNameSegment-$index';
  }
}
