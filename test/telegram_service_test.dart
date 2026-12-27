import 'package:ferrogram/services/telegram_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tdlib/tdlib.dart' as td;

td.File _tdFile(int id, int size, {int expectedSize = 0}) => td.File(
      id: id,
      size: size,
      expectedSize: expectedSize,
      local: const td.LocalFile(
        downloadOffset: 0,
        downloadedPrefixSize: 0,
        downloadedSize: 0,
      ),
      remote: const td.RemoteFile(),
    );

void main() {
  test('converts server message IDs above the 20-bit boundary for TDLib', () {
    const serverMessageId = 1048576;

    expect(
      TelegramService.tdMessageIdFromServerId(serverMessageId),
      serverMessageId << 20,
    );
  });

  test('extractFileFromContent handles document, video, photo, and non-media',
      () {
    final doc = td.MessageDocument(
      document: td.Document(
        fileName: 'book.pdf',
        mimeType: 'application/pdf',
        document: _tdFile(11, 4096),
      ),
      caption: const td.FormattedText(text: ''),
    );
    expect(
      TelegramService.extractFileFromContent(doc),
      (fileId: 11, size: 4096),
    );

    final video = td.MessageVideo(
      video: td.Video(
        duration: 10,
        width: 1280,
        height: 720,
        fileName: 'clip.mp4',
        mimeType: 'video/mp4',
        video: _tdFile(22, 0, expectedSize: 8192),
      ),
      caption: const td.FormattedText(text: ''),
      alternativeVideos: const [],
      storyboards: const [],
      startTimestamp: 0,
      showCaptionAboveMedia: false,
      hasSpoiler: false,
      isSecret: false,
    );
    expect(
      TelegramService.extractFileFromContent(video),
      (fileId: 22, size: 8192),
    );

    final photo = td.MessagePhoto(
      photo: td.Photo(
        hasStickers: false,
        sizes: [
          td.PhotoSize(type: 's', photo: _tdFile(31, 500), width: 100, height: 100),
          td.PhotoSize(type: 'x', photo: _tdFile(32, 9500), width: 800, height: 800),
        ],
      ),
      caption: const td.FormattedText(text: ''),
      showCaptionAboveMedia: false,
      hasSpoiler: false,
      isSecret: false,
    );
    expect(
      TelegramService.extractFileFromContent(photo),
      (fileId: 32, size: 9500),
    );

    const text = td.MessageText(text: td.FormattedText(text: 'hi'));
    expect(TelegramService.extractFileFromContent(text), isNull);
  });
}
