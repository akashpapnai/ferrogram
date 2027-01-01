import 'package:ferrogram/services/desktop_video_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('com.ferrogram.ferrogram/desktop_video');

  TestWidgetsFlutterBinding.ensureInitialized();

  test('captures a thumbnail after the first video frame is decoded', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'create':
              return {'playerId': 7, 'textureId': 3};
            case 'getState':
              return {
                'width': 640,
                'height': 360,
                'positionMs': 0,
                'durationMs': 10_000,
                'bufferedMs': 0,
                'isPlaying': true,
                'isBuffering': false,
                'isCompleted': false,
              };
            case 'saveThumbnail':
              return true;
            default:
              return null;
          }
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final captured = await DesktopVideoController.captureThumbnail(
      Uri.parse('http://127.0.0.1/video'),
      '/tmp/video-thumb.jpg',
    );

    expect(captured, isTrue);
    final saveCall = calls.singleWhere(
      (call) => call.method == 'saveThumbnail',
    );
    expect(saveCall.arguments, {'playerId': 7, 'path': '/tmp/video-thumb.jpg'});
    expect(calls.any((call) => call.method == 'dispose'), isTrue);
  });
}
