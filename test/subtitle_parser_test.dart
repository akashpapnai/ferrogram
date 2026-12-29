import 'package:ferrogram/services/subtitle_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses SRT cues and strips HTML/ASS markup', () {
    const srt = '''
1
00:00:01,000 --> 00:00:03,500
{\\an8}<i>Hello</i> &amp; welcome!

2
00:00:05,000 --> 00:00:08,250
Second line
''';
    final cues = SubtitleParser.parse(srt);
    expect(cues, hasLength(2));
    expect(cues[0].text, 'Hello & welcome!');
    expect(
      SubtitleParser.cueAt(cues, const Duration(milliseconds: 1500)),
      'Hello & welcome!',
    );
    expect(
      SubtitleParser.cueAt(cues, const Duration(milliseconds: 4000)),
      isNull,
    );
    expect(
      SubtitleParser.cueAt(cues, const Duration(milliseconds: 6000)),
      'Second line',
    );
  });

  test('parses WebVTT cues with short MM:SS.mmm timestamps', () {
    const vtt = '''
WEBVTT

00:02.000 --> 00:04.500
<c.yellow>WebVTT cue</c>
''';
    final cues = SubtitleParser.parse(vtt);
    expect(cues, hasLength(1));
    expect(cues.first.text, 'WebVTT cue');
    expect(cues.first.start, const Duration(seconds: 2));
    expect(cues.first.end, const Duration(milliseconds: 4500));
  });
}
