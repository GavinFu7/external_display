import Cocoa
import FlutterMacOS

public class ExternalDisplayPlugin: NSObject, FlutterPlugin, NSWindowDelegate {
    public static var connectReturn:(() -> Void)?
    public static var mainViewEvents:FlutterEventSink?
    public static var externalViewEvents:FlutterEventSink?
    
    public static var registerGeneratedPlugin:((FlutterViewController)->Void)?
    public static var receiveParameters:FlutterEventChannel?
    public static var sendParameters:FlutterMethodChannel?
    public static var externalWindow: NSWindow?
    public static var externalEngine: FlutterEngine?
    /// 主程式視窗關閉時，用來拆除外接 session 的 observer。
    static var otherWindowCloseObserver: NSObjectProtocol?
    /// 放置外接視窗時使用的目標螢幕索引。
    static var targetScreenIndex: Int = 0
    /// 最後一次一般視窗大小；若 AppKit 強制進入全螢幕，用來還原。
    static var windowedFrame: NSRect?
    /// 僅在 createWindow(fullscreen: true) 要求鋪滿螢幕時為 true。
    static var requestedFullScreen = false
    /// 外接視窗在未進入 AppKit 全螢幕的情況下鋪滿螢幕時為 true。
    static var coveringScreen = false
    /// 離開原生全螢幕後，還原一般視窗或再次鋪滿螢幕。
    static var pendingRestoreAfterExit = false
    /// 避免全螢幕／縮放 callback 重入版面更新。
    static var refreshingLayout = false
    
    public static func register(with registrar: FlutterPluginRegistrar) {
        // 建立 Flutter EventChannel
        let onDisplayChange = FlutterEventChannel(name: "monitorStateListener", binaryMessenger: registrar.messenger)
        onDisplayChange.setStreamHandler(MainViewHandler())
        
        // 建立 Flutter MethodChannel
        let connect = FlutterMethodChannel(name: "displayController", binaryMessenger: registrar.messenger)
        registrar.addMethodCallDelegate(ExternalDisplayPlugin(), channel: connect)
    }

    /// 拆除外接視窗、通道與引擎。
    /// - Parameters:
    ///   - notifyUnplug: 是否通知主畫面外接顯示器已移除。
    ///   - isClosing: 從 `windowWillClose` 呼叫時傳 `true`，避免再次呼叫 `close()`。
    public static func tearDownExternalSession(notifyUnplug: Bool, isClosing: Bool = false) {
        guard externalWindow != nil || externalEngine != nil else {
            return
        }

        if let observer = otherWindowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            otherWindowCloseObserver = nil
        }

        receiveParameters?.setStreamHandler(nil)
        receiveParameters = nil
        sendParameters?.setMethodCallHandler(nil)
        sendParameters = nil
        externalViewEvents = nil
        connectReturn = nil

        let window = externalWindow
        let engine = externalEngine
        externalWindow = nil
        externalEngine = nil
        coveringScreen = false
        requestedFullScreen = false
        pendingRestoreAfterExit = false
        windowedFrame = nil
        refreshingLayout = false

        window?.delegate = nil
        // 先卸下 view 再關閉引擎，避免 Impeller/Metal 在即將失效的表面上
        // 被要求建立新的 backing store。
        window?.contentViewController = nil
        engine?.shutDownEngine()
        if !isClosing {
            window?.close()
        }

        if notifyUnplug {
            mainViewEvents?(false)
        }
    }

    /// 主 Flutter 視窗（不含外接顯示器視窗）。
    static func findMainAppWindow() -> NSWindow? {
        return NSApp.windows.first { window in
            window !== externalWindow
                && window.contentViewController is FlutterViewController
                && window.styleMask.contains(.titled)
        }
    }

    /// 只觀察主視窗關閉，不要聽所有 NSWindow。
    ///
    /// 聽全部 `willCloseNotification` 不安全：AppKit 在進入／離開全螢幕時會
    /// 建立並關閉暫時視窗。那些關閉會在縮放途中拆掉外接 FlutterEngine，
    /// 並以 "Could not create the embedder backing store" 當掉。
    static func observeMainWindowClose() {
        if let observer = otherWindowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            otherWindowCloseObserver = nil
        }
        guard let mainWindow = findMainAppWindow() else {
            return
        }
        otherWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: mainWindow,
            queue: .main
        ) { _ in
            ExternalDisplayPlugin.tearDownExternalSession(notifyUnplug: true)
        }
    }

    static func resolvedScreen() -> NSScreen {
        let screens = NSScreen.screens
        if targetScreenIndex >= 0 && targetScreenIndex < screens.count {
            return screens[targetScreenIndex]
        }
        return screens.last ?? NSScreen.main ?? screens[0]
    }

    static func applyWindowChrome(covering: Bool) {
        guard let window = externalWindow else { return }
        coveringScreen = covering
        let mainFullScreen = findMainAppWindow()?.styleMask.contains(.fullScreen) == true
        if covering {
            window.collectionBehavior = [
                .fullScreenAuxiliary,
                .canJoinAllSpaces,
                .managed,
            ]
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
        } else {
            // 維持一般有標題列的視窗。若主視窗已全螢幕，auxiliary 行為可讓
            // 此外接視窗繼續顯示，而不必跟著進入全螢幕。
            window.collectionBehavior = mainFullScreen
                ? [.fullScreenAuxiliary, .canJoinAllSpaces, .managed]
                : [.fullScreenPrimary, .managed, .participatesInCycle]
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            window.styleMask.remove(.fullSizeContentView)
        }
    }

    /// 以外接視窗的一般有標題列模式顯示。
    static func presentWindowed(frame: NSRect) {
        guard let window = externalWindow else { return }
        windowedFrame = frame
        if window.styleMask.contains(.fullScreen) {
            pendingRestoreAfterExit = true
            window.toggleFullScreen(nil)
            return
        }
        applyWindowChrome(covering: false)
        window.setFrame(frame, display: true)
        window.orderFront(nil)
        refreshExternalViewLayout()
    }

    /// 不進入原生全螢幕 Space，直接鋪滿目標螢幕。
    /// 僅在 createWindow(fullscreen: true) 時使用。
    static func coverTargetScreen() {
        guard let window = externalWindow else { return }
        if window.styleMask.contains(.fullScreen) {
            pendingRestoreAfterExit = true
            window.toggleFullScreen(nil)
            return
        }
        applyWindowChrome(covering: true)
        window.setFrame(resolvedScreen().frame, display: true)
        window.orderFront(nil)
        refreshExternalViewLayout()
    }

    static func mainWindowIsFullScreen() -> Bool {
        return findMainAppWindow()?.styleMask.contains(.fullScreen) == true
    }

    /// 主視窗若已全螢幕，不可讓投影視窗也維持在全螢幕。
    static func restoreWindowedIfNeeded() {
        guard let window = externalWindow, !requestedFullScreen else { return }
        guard mainWindowIsFullScreen() else { return }
        if window.styleMask.contains(.fullScreen) {
            pendingRestoreAfterExit = true
            window.toggleFullScreen(nil)
        }
    }

    /// 強制第二個 Flutter view 對齊視窗並重新繪製。
    static func refreshExternalViewLayout() {
        if refreshingLayout {
            return
        }
        guard let window = externalWindow, let contentView = window.contentView else {
            return
        }
        refreshingLayout = true
        contentView.needsLayout = true
        contentView.layoutSubtreeIfNeeded()
        if let flutterView = window.contentViewController?.view {
            if flutterView.frame != contentView.bounds {
                flutterView.frame = contentView.bounds
            }
            flutterView.needsLayout = true
            flutterView.needsDisplay = true
        }
        window.displayIfNeeded()
        refreshingLayout = false
        DispatchQueue.main.async {
            guard let window = ExternalDisplayPlugin.externalWindow,
                  let contentView = window.contentView else {
                return
            }
            if window.contentViewController?.view.frame != contentView.bounds {
                window.contentViewController?.view.frame = contentView.bounds
            }
            window.contentViewController?.view.needsLayout = true
            window.displayIfNeeded()
        }
    }

    // 接收主頁面的命令和參數
    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
            case "getScreen":
                let screens = NSScreen.screens
                var screenInfos = [String]()
                if #available(macOS 10.15, *) {
                    for i in 0..<screens.count {
                        let screen = screens[i]
                        screenInfos.append("\(i). \(screen.localizedName) [\(screen.frame.width)x\(screen.frame.height)]")
                    }
                } else {
                    for i in 0..<screens.count {
                        let screen = screens[i]
                        screenInfos.append("\(i). \(screen.frame.width)x\(screen.frame.height)")
                    }
                }
                result(screenInfos)
            
            // 連結外部顯示器
            case "createWindow":
                let args = call.arguments as? Dictionary<String, Any>
                let title = args?["title"] as? String ?? "External View"
                let fullscreen = args?["fullscreen"] as? Bool ?? false
                let windowWidth = args?["width"] as? Int ?? 1920
                let windowHeight = args?["height"] as? Int ?? 1080
                let screenIndex = args?["targetScreen"] as? Int ?? NSScreen.screens.count-1
 
                DispatchQueue.main.async {
                    let resolvedIndex: Int
                    if screenIndex >= 0 && screenIndex < NSScreen.screens.count {
                        resolvedIndex = screenIndex
                    } else {
                        resolvedIndex = NSScreen.screens.count - 1
                    }
                    ExternalDisplayPlugin.targetScreenIndex = resolvedIndex
                    ExternalDisplayPlugin.requestedFullScreen = fullscreen
                    let screen = NSScreen.screens[resolvedIndex]
                    var frame = screen.visibleFrame
                    frame.size = NSSize(
                        width: min(CGFloat(windowWidth), frame.width),
                        height: min(CGFloat(windowHeight), frame.height)
                    )
                    ExternalDisplayPlugin.windowedFrame = frame

                    if ExternalDisplayPlugin.externalWindow == nil {
                        ExternalDisplayPlugin.externalWindow = NSWindow(
                            contentRect: frame,
                            styleMask: [.titled, .closable, .miniaturizable, .resizable],
                            backing: .buffered,
                            defer: false,
                            screen: screen
                        )
                        ExternalDisplayPlugin.applyWindowChrome(covering: false)

                        let flutterEngine = FlutterEngine(name: "External Window", project: FlutterDartProject())
                        flutterEngine.run(withEntrypoint: "externalDisplayMain")
                        ExternalDisplayPlugin.externalEngine = flutterEngine
                        let externalViewController = FlutterViewController(engine: flutterEngine, nibName: nil, bundle: nil)
                        ExternalDisplayPlugin.registerGeneratedPlugin?(externalViewController)

                        ExternalDisplayPlugin.receiveParameters = FlutterEventChannel(name: "receiveParametersListener", binaryMessenger: flutterEngine.binaryMessenger)
                        ExternalDisplayPlugin.receiveParameters?.setStreamHandler(ExternalViewHandler())
                        ExternalDisplayPlugin.sendParameters = FlutterMethodChannel(name: "sendParameters", binaryMessenger: flutterEngine.binaryMessenger)
                        flutterEngine.registrar(forPlugin: "").addMethodCallDelegate(ExternalDisplaySendParameters(), channel: ExternalDisplayPlugin.sendParameters!)

                        ExternalDisplayPlugin.externalWindow?.title = title
                        ExternalDisplayPlugin.externalWindow?.contentViewController = externalViewController
                        ExternalDisplayPlugin.externalWindow?.isReleasedWhenClosed = false
                        ExternalDisplayPlugin.externalWindow?.delegate = self

                        ExternalDisplayPlugin.observeMainWindowClose()
                    }
                    
                    if title != "External View" {
                        ExternalDisplayPlugin.externalWindow?.title = title
                    }

                    ExternalDisplayPlugin.externalWindow?.orderFront(nil)

                    if fullscreen {
                        // 明確要求全螢幕時仍鋪滿目標螢幕，但不走原生全螢幕，
                        // 讓 Flutter view 能正常繪製。
                        ExternalDisplayPlugin.coverTargetScreen()
                    } else {
                        // 主視窗全螢幕時不可改動投影視窗。
                        ExternalDisplayPlugin.presentWindowed(frame: frame)
                    }

                    // 主視窗已全螢幕時，AppKit 仍可能把新視窗拉進全螢幕。
                    // 把它還原成一般視窗。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if fullscreen {
                            ExternalDisplayPlugin.coverTargetScreen()
                        } else if ExternalDisplayPlugin.mainWindowIsFullScreen() {
                            ExternalDisplayPlugin.restoreWindowedIfNeeded()
                            if let windowedFrame = ExternalDisplayPlugin.windowedFrame,
                               ExternalDisplayPlugin.externalWindow?.styleMask.contains(.fullScreen) != true {
                                ExternalDisplayPlugin.presentWindowed(frame: windowedFrame)
                            }
                        } else {
                            ExternalDisplayPlugin.refreshExternalViewLayout()
                        }
                    }

                    ExternalDisplayPlugin.mainViewEvents?(true)
                }

                result(true)
            
            case "destroyWindow":
                if ExternalDisplayPlugin.externalWindow != nil || ExternalDisplayPlugin.externalEngine != nil {
                    ExternalDisplayPlugin.tearDownExternalSession(notifyUnplug: true)
                    result(true)
                } else {
                    result(false)
                }
            
            case "connect":
                if ExternalDisplayPlugin.externalWindow != nil {
                    let size = ExternalDisplayPlugin.externalWindow?.contentView?.frame.size ?? NSSize(width: 1920, height: 1080)
                    result(["height":size.height, "width":size.width])
                } else {
                    result(false)
                }
            
            // 等候外部顯示器可以接收參數
            case "waitingTransferParametersReady":
                let sendFail = DispatchWorkItem(block: {
                    result(false)
                    ExternalDisplayPlugin.connectReturn = nil
                })
                
                func returnResolution() -> Void {
                    sendFail.cancel()
                    result(true)
                    ExternalDisplayPlugin.connectReturn = nil
                }
                ExternalDisplayPlugin.connectReturn = returnResolution

                
                if ExternalDisplayPlugin.externalViewEvents != nil {
                    ExternalDisplayPlugin.connectReturn?()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: sendFail)
                }
            
            // 發送參數到外部顯示頁面
            case "sendParameters":
                if ExternalDisplayPlugin.externalViewEvents != nil {
                    ExternalDisplayPlugin.externalViewEvents?(call.arguments)
                    result(true)
                } else {
                    result(false)
                }
            
            default:
                result(false)
        }
    }
    
    public func windowWillClose(_: Notification) {
        ExternalDisplayPlugin.tearDownExternalSession(notifyUnplug: true, isClosing: true)
    }

    public func windowDidResize(_ notification: Notification) {
        ExternalDisplayPlugin.refreshExternalViewLayout()
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        if ExternalDisplayPlugin.requestedFullScreen {
            // 明確要求全螢幕時仍避開原生全螢幕的繪製問題。
            ExternalDisplayPlugin.coverTargetScreen()
            return
        }
        if ExternalDisplayPlugin.mainWindowIsFullScreen() {
            // 主視窗全螢幕時不可把投影視窗一起帶走。
            ExternalDisplayPlugin.pendingRestoreAfterExit = true
            ExternalDisplayPlugin.externalWindow?.toggleFullScreen(nil)
            return
        }
        ExternalDisplayPlugin.refreshExternalViewLayout()
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        if ExternalDisplayPlugin.pendingRestoreAfterExit {
            ExternalDisplayPlugin.pendingRestoreAfterExit = false
            if ExternalDisplayPlugin.requestedFullScreen {
                ExternalDisplayPlugin.coverTargetScreen()
            } else if let frame = ExternalDisplayPlugin.windowedFrame {
                ExternalDisplayPlugin.presentWindowed(frame: frame)
            }
            return
        }
        ExternalDisplayPlugin.refreshExternalViewLayout()
    }

    public func windowDidChangeScreen(_ notification: Notification) {
        if ExternalDisplayPlugin.coveringScreen {
            ExternalDisplayPlugin.coverTargetScreen()
        } else {
            ExternalDisplayPlugin.refreshExternalViewLayout()
        }
    }
}

// 接收外部顯示頁面的命令和參數
public class ExternalDisplaySendParameters: NSObject, FlutterPlugin {
    public static func register(with registrar: any FlutterPluginRegistrar) {}

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        // 主畫面沒有在聽時，訊息不會送達：回覆 false。
        guard let events = ExternalDisplayPlugin.mainViewEvents else {
            result(false)
            return
        }
        events(call.arguments)
        result(true)
    }
}


// 主頁面 Flutter 開始和停止對 swift 傳送資料的監控
public class MainViewHandler: NSObject, FlutterStreamHandler {
    // 主頁面 Flutter 的開始監控 swift 傳回的資料
    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        ExternalDisplayPlugin.mainViewEvents = events
        
        return nil
    }
    
    // 主頁面 Flutter 的停止監控 swift 傳回的資料
    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        ExternalDisplayPlugin.mainViewEvents = nil
        
        return nil
    }
}


// 外部顯示頁面 Flutter 開始和停止對 swift 傳送資料的監控
public class ExternalViewHandler: NSObject, FlutterStreamHandler {
    // 外部顯示頁面 Flutter 的停止監控 swift 傳回的資料
    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        ExternalDisplayPlugin.externalViewEvents = events
        ExternalDisplayPlugin.connectReturn?()
        return nil
    }

    // 外部顯示頁面 Flutter 的停止監控 swift 傳回的資料
    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        // 全螢幕／Space 切換可能短暫 cancel 串流。外接 session 仍存活時
        // 保留最後的 sink，歌詞等參數才不會中斷。
        if ExternalDisplayPlugin.externalEngine == nil {
            ExternalDisplayPlugin.externalViewEvents = nil
        }
        return nil
    }
}
