import 'package:flutter/material.dart';
import 'package:external_display/external_display.dart';
import 'external_display.dart';

void main() {
  // 主程式的進入點
  runApp(const MyApp());
}

@pragma('vm:entry-point')
void externalDisplayMain() {
  // 外接顯示器視窗的進入點
  runApp(const MaterialApp(onGenerateRoute: generateRoute));
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    // 以 Home 作為主頁
    return const MaterialApp(home: Home());
  }
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  List<String> screens = []; // 螢幕資訊
  String state = "Unplug"; // 外接顯示器狀態
  String resolution = ""; // 外接顯示器解析度

  // 外接顯示器狀態變更時的回呼
  void onDisplayChange(bool connecting) {
    if (connecting) {
      setState(() {
        state = "Plug";
      });
    } else {
      setState(() {
        state = "Unplug";
        resolution = "";
      });
    }
  }

  // 從外接顯示器接收參數的回呼
  void receiveParameterListener({required String action, dynamic value}) {
    debugPrint("Main View receive parameter action: $action");
    debugPrint("Main View receive parameter value: $value");
  }

  @override
  void initState() {
    super.initState();
    externalDisplay.addStatusListener(onDisplayChange);
    externalDisplay.addReceiveParameterListener(receiveParameterListener);
  }

  @override
  void dispose() {
    // 全域 externalDisplay 活到 process 結束；此處只移除本頁 listener，
    // 避免 Widget 銷毀後仍被回呼。若整個 App 不再使用外接螢幕，可改呼叫
    // externalDisplay.dispose()。
    externalDisplay.removeStatusListener(onDisplayChange);
    externalDisplay.removeReceiveParameterListener(receiveParameterListener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
        appBar: AppBar(
          title: const Text('External Display Example'),
        ),
        body: Container(
          color: Colors.white,
          child: Column(children: [
            // 顯示外接顯示器狀態
            Container(
                height: 70,
                alignment: Alignment.center,
                child: Text("External Monitor is $state")),
            // 顯示螢幕資訊
            Container(
                height: 70,
                alignment: Alignment.center,
                child: Text(screens.join(", "))),
            // 取得螢幕資訊的按鈕
            Container(
              height: 70,
              alignment: Alignment.center,
              child: TextButton(
                  style: ButtonStyle(
                    foregroundColor:
                        WidgetStateProperty.all<Color>(Colors.blue),
                  ),
                  onPressed: () async {
                    screens = await externalDisplay.getScreen();
                    setState(() {});
                  },
                  child: const Text("Get Screen")),
            ),
            // 建立外接顯示器視窗的按鈕
            Container(
              height: 70,
              alignment: Alignment.center,
              child: TextButton(
                  style: ButtonStyle(
                    foregroundColor:
                        WidgetStateProperty.all<Color>(Colors.blue),
                  ),
                  onPressed: () async {
                    await externalDisplay.createWindow(title: "Testing");
                  },
                  child: const Text("Create window")),
            ),
            // 連接外接顯示器並傳送參數的按鈕
            Container(
              height: 70,
              alignment: Alignment.center,
              child: TextButton(
                  style: ButtonStyle(
                    foregroundColor:
                        WidgetStateProperty.all<Color>(Colors.blue),
                  ),
                  onPressed: () async {
                    final connected = await externalDisplay.connect();
                    if (!connected) {
                      setState(() {
                        resolution = "";
                      });
                      return;
                    }
                    await externalDisplay.waitingTransferParametersReady(
                      onReady: () {
                        debugPrint("First transfer parameters ready!");
                        externalDisplay.sendParameters(
                          action: "testing",
                          value: {"c": "cat", "d": "dog"},
                        );
                      },
                      onError: () {
                        debugPrint("First transfer parameters fail!");
                      },
                    );
                    setState(() {
                      resolution =
                          "width:${externalDisplay.resolution?.width}px, height:${externalDisplay.resolution?.height}px";
                    });
                  },
                  child: const Text("Connect")),
            ),
            // 用 routeName 連接外接顯示器的按鈕
            Container(
              height: 70,
              alignment: Alignment.center,
              child: TextButton(
                  style: ButtonStyle(
                    foregroundColor:
                        WidgetStateProperty.all<Color>(Colors.blue),
                  ),
                  onPressed: () async {
                    final connected =
                        await externalDisplay.connect(routeName: "Testing");
                    setState(() {
                      resolution = connected
                          ? "width:${externalDisplay.resolution?.width}px, height:${externalDisplay.resolution?.height}px"
                          : "";
                    });
                  },
                  child: const Text("Connect with route")),
            ),
            // 傳送參數的按鈕
            Container(
              height: 70,
              alignment: Alignment.center,
              child: TextButton(
                  style: ButtonStyle(
                    foregroundColor:
                        WidgetStateProperty.all<Color>(Colors.blue),
                  ),
                  onPressed: () async {
                    await externalDisplay.sendParameters(
                        action: "testing", value: {"a": "apple", "b": "boy"});
                  },
                  child: const Text("Transfer parameters")),
            ),
            // 顯示解析度
            Container(
                height: 70,
                alignment: Alignment.center,
                child: Text(resolution))
          ]),
        ));
  }
}
