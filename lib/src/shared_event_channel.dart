import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 目前平台是否有原生端實作。
///
/// 每次呼叫都會重新讀取，因此測試可以設定 [debugDefaultTargetPlatformOverride]。
bool get isSupportedPlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// 同一個 isolate 內所有已掛上的成員共用的一份 [EventChannel] 訂閱。
///
/// [EventChannel.receiveBroadcastStream] 每次 listen 都會安裝通道的訊息
/// handler，任一 cancel 則會移除 handler 並取消原生串流。因此對同一個通道
/// 分開訂閱會互相搶事件，取消其中一份會讓全部都靜音。
///
/// 若平台拒絕第一次 `listen`，Flutter 會自行回報錯誤，且在仍有成員掛著時
/// 不會重試訂閱。
class SharedEventChannel<T extends Object> {
  /// 建立共用訂閱，並把每個事件交給指定的 callback。
  ///
  /// 最後一個成員卸下後、原生訂閱被取消時，會執行 `onStop`。
  SharedEventChannel(this._channel, this._onEvent, {this._onStop});

  final EventChannel _channel;
  final void Function(Object? event) _onEvent;
  final VoidCallback? _onStop;
  final Set<T> _members = <T>{};
  StreamSubscription<dynamic>? _subscription;

  /// 已掛上成員的副本，成員變動時仍可安全走訪。
  List<T> get members => List<T>.of(_members);

  /// 掛上 [member]；第一個成員會啟動原生訂閱。
  void attach(T member) {
    _members.add(member);
    _subscription ??= _channel.receiveBroadcastStream().listen(_onEvent);
  }

  /// 卸下 [member]；最後一個卸下後取消原生訂閱。
  void detach(T member) {
    if (_members.remove(member) && _members.isEmpty) {
      _subscription?.cancel();
      _subscription = null;
      _onStop?.call();
    }
  }
}

/// 對 [listeners] 的副本逐一呼叫 [notify]。
///
/// 與 [ChangeNotifier.notifyListeners] 相同：較早的 listener 若移除了後面
/// 的 listener，被移除者會被跳過；listener 丟出的例外會送到
/// [FlutterError.reportError]，且不會中斷其餘 listener。[description] 是
/// 回報時用來指稱這些 listener 的名稱。
void notifyEach<L>(
  Set<L> listeners,
  void Function(L listener) notify,
  String description,
) {
  for (final listener in List<L>.of(listeners)) {
    if (!listeners.contains(listener)) {
      continue;
    }
    try {
      notify(listener);
    } catch (exception, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: exception,
          stack: stack,
          library: 'external_display',
          context: ErrorDescription('while notifying $description'),
        ),
      );
    }
  }
}
