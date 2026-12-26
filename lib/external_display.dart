import 'dart:async';
import 'package:flutter/services.dart';

import 'src/shared_event_channel.dart';

/// 外接顯示器
final externalDisplay = ExternalDisplay();

/// 外接顯示器插入（`true`）或拔除（`false`）時的回呼。
typedef ExternalDisplayStatusListener = void Function(bool connecting);

/// 從外接畫面收到參數時的回呼。
typedef ExternalDisplayParameterListener =
    void Function({required String action, dynamic value});

/// 提供 'ExternalDisplay' method
///
/// 同一個 isolate 內的所有實例共用一份原生訂閱與插拔狀態；
/// 釋放其中一個實例不會影響其他實例。
class ExternalDisplay {
  final Set<ExternalDisplayStatusListener> _statusListeners = {};
  final Set<ExternalDisplayParameterListener> _receiveParameterListeners = {};
  // 所有實例共用：平台最後一次回報的插拔狀態。
  static bool _isPlugging = false;
  Size? _currentResolution;
  // 此實例收到的拔除（`false`）事件次數；[connect] 會在呼叫前後比對。
  int _unplugs = 0;
  bool _isDisposed = false;

  static const MethodChannel _displayController = MethodChannel(
    'displayController',
  );
  static const EventChannel _monitorStateListener = EventChannel(
    'monitorStateListener',
  );

  // 沒有存活實例時不會再觀察顯示器，因此會忘掉插拔狀態，直到平台再次回報：
  // Android 與 iOS 在開始 listen 後會立刻回報已連接的顯示器，macOS 則在
  // 建立或關閉視窗時才回報。
  static final SharedEventChannel<ExternalDisplay> _monitor =
      SharedEventChannel<ExternalDisplay>(
        _monitorStateListener,
        _onMonitorEvent,
        onStop: () => _isPlugging = false,
      );

  /// 初始化 ExternalDisplay class
  ExternalDisplay() {
    // 監控原生端傳回的資料
    if (isSupportedPlatform) {
      _monitor.attach(this);
      if (_isPlugging) {
        // Android 與 iOS 以前每個實例在自己 listen 後都會收到原生端初始的
        // `true`。共用訂閱已經收過，因此在此實例尚未釋放、也尚未拔除時，
        // 再補送一次。
        scheduleMicrotask(() {
          if (!_isDisposed && _isPlugging) {
            notifyEach(
              _statusListeners,
              (listener) => listener(true),
              'an ExternalDisplay status listener',
            );
          }
        });
      }
    }
  }

  static void _onMonitorEvent(Object? event) {
    if (event is bool) {
      // 如果傳回值是 Boolean, 是顯示器插拔的狀態
      if (!event) {
        for (final display in _monitor.members) {
          display._currentResolution = null;
          display._unplugs++;
        }
      }
      if (_isPlugging != event) {
        _isPlugging = event;
        for (final display in _monitor.members) {
          notifyEach(
            display._statusListeners,
            (listener) => listener(event),
            'an ExternalDisplay status listener',
          );
        }
      }
    } else if (event is Map) {
      // 其他, 是外部顯示頁面傳回的參數
      final action = event["action"];
      if (action is! String) {
        return;
      }
      for (final display in _monitor.members) {
        notifyEach(
          display._receiveParameterListeners,
          (listener) => listener(action: action, value: event["value"]),
          'an ExternalDisplay parameter listener',
        );
      }
    }
  }

  /// 呼叫原生端的 [method]；在外掛不支援的平台則不碰通道並回傳 `null`。
  static Future<T?> _invoke<T>(String method, [dynamic arguments]) async {
    if (!isSupportedPlatform) {
      return null;
    }
    return _displayController.invokeMethod<T>(method, arguments);
  }

  /// 是否已釋放資源
  bool get isDisposed => _isDisposed;

  /// 停止此實例的 listener；與其他實例共用的原生訂閱會在最後一個實例
  /// 釋放後取消，並重設共用的 [isPlugging]。
  ///
  /// 全域 [externalDisplay] 會活到 process 結束，若不再需要監聽插拔／參數，
  /// 應呼叫此方法；僅移除單一 listener 時請用 [removeStatusListener] /
  /// [removeReceiveParameterListener]。
  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _monitor.detach(this);
    _statusListeners.clear();
    _receiveParameterListeners.clear();
  }

  /// 取得顯示器列表
  Future<List<String>> getScreen() async {
    final screens = await _invoke<List<dynamic>>('getScreen');
    return screens?.cast<String>() ?? const <String>[];
  }

  /// 建立外接顯示器頁面, 只供 macOS 使用。
  ///
  /// 原生端回報成功時回傳 `true`。
  Future<bool> createWindow({
    String? title,
    bool? fullscreen,
    int? width,
    int? height,
    int? targetScreen,
  }) async {
    final result = await _invoke<dynamic>('createWindow', {
      "title": title,
      "fullscreen": fullscreen,
      "width": width,
      "height": height,
      "targetScreen": targetScreen,
    });
    return result == true;
  }

  /// 銷毀外接顯示器頁面, 只供 macOS 使用。
  ///
  /// 有視窗被銷毀時回傳 `true`。
  Future<bool> destroyWindow() async {
    final result = await _invoke<dynamic>('destroyWindow');
    if (result == true) {
      _currentResolution = null;
    }
    return result == true;
  }

  /// 連接外接顯示器並取得分辨率。
  ///
  /// 連線成功且已更新 [resolution] 時回傳 `true`；否則回傳 `false` 並清除
  /// [resolution]。
  ///
  /// 若此實例在呼叫進行中收到拔除（`false` 狀態事件），這次連線所代表的
  /// session 已結束：呼叫會回傳 `false` 並讓 [resolution] 維持清除，不論
  /// 原生端回覆什麼。iOS 上，連線後立刻結束的 session 狀態事件，可能比
  /// 稍早送出的 connect 結果更早到達 Dart。
  Future<bool> connect({String? routeName, int? targetScreen}) async {
    final unplugsBefore = _unplugs;
    final size = await _invoke<dynamic>('connect', {
      "routeName": routeName,
      "targetScreen": targetScreen,
    });
    if (_unplugs == unplugsBefore && size is Map) {
      final width = size["width"];
      final height = size["height"];
      if (width is num && height is num) {
        _currentResolution = Size(width.toDouble(), height.toDouble());
        return true;
      }
    }
    _currentResolution = null;
    return false;
  }

  /// 斷開外接顯示器。
  ///
  /// 原生端回報成功時回傳 `true`。
  Future<bool> disconnect({String? routeName}) async {
    final result = await _invoke<dynamic>('disconnect', {
      "routeName": routeName,
    });
    if (result == true) {
      _currentResolution = null;
    }
    return result == true;
  }

  /// 等候外部顯示器可以接收參數。
  ///
  /// 就緒時回傳 `true`。可選的 [onReady] / [onError] 回呼方便呼叫端使用。
  Future<bool> waitingTransferParametersReady({
    VoidCallback? onReady,
    VoidCallback? onError,
  }) async {
    final ready =
        await _invoke<dynamic>('waitingTransferParametersReady') == true;
    if (ready) {
      onReady?.call();
    } else {
      onError?.call();
    }
    return ready;
  }

  /// 取得外接顯示器的解像度
  Size? get resolution {
    return _currentResolution;
  }

  /// 此實例的 [connect] 是否成功，且之後沒有被 [disconnect]、
  /// [destroyWindow]、失敗的 [connect]，或 [dispose] 前看到的拔除清掉：
  /// 只有 [resolution] 有值時為 `true`。
  bool get isConnected => _currentResolution != null;

  /// 取得顯示器插拔的狀態
  bool get isPlugging {
    return _isPlugging;
  }

  /// 發送參數到外部顯示頁面
  Future<bool> sendParameters({required String action, dynamic value}) async {
    final result = await _invoke<dynamic>('sendParameters', {
      "action": action,
      "value": value,
    });
    return result == true;
  }

  /// 監控外接顯示器的插拔
  ///
  /// 若建立此實例時 [isPlugging] 已是 `true`，建構後立刻同步加入的
  /// listener 會收到一次 `true`；稍後才加入的（例如 `await` 之後）應改讀
  /// [isPlugging]。[dispose] 之後加入的 listener 會被忽略。
  void addStatusListener(ExternalDisplayStatusListener listener) {
    if (!_isDisposed) {
      _statusListeners.add(listener);
    }
  }

  /// 取消外接顯示器插拔的監控
  bool removeStatusListener(ExternalDisplayStatusListener listener) {
    return _statusListeners.remove(listener);
  }

  /// 監控接收參數
  ///
  /// [dispose] 之後加入的 listener 會被忽略。
  void addReceiveParameterListener(ExternalDisplayParameterListener listener) {
    if (!_isDisposed) {
      _receiveParameterListeners.add(listener);
    }
  }

  /// 取消接收參數
  bool removeReceiveParameterListener(
    ExternalDisplayParameterListener listener,
  ) {
    return _receiveParameterListeners.remove(listener);
  }
}
