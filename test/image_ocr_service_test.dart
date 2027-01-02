import 'package:ferrogram/services/image_ocr_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parseTesseractTsv groups word rows into normalized line blocks', () {
    const tsv =
        'level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext\n'
        '5\t1\t1\t1\t1\t1\t100\t50\t80\t30\t95.0\tHello\n'
        '5\t1\t1\t1\t1\t2\t200\t50\t100\t30\t94.0\tWorld\n'
        '5\t1\t1\t1\t2\t1\t100\t120\t140\t30\t92.0\tFerroGram\n'
        '5\t1\t1\t1\t2\t2\t260\t120\t40\t30\t5.0\tnoise\n';

    final parsed = ImageOcrService.parseTesseractTsv(
      tsv,
      imageWidth: 1000,
      imageHeight: 500,
    );

    expect(parsed.fullText, 'Hello World\nFerroGram');
    expect(parsed.blocks.length, 2);
    expect(parsed.blocks.first.text, 'Hello World');
    expect(parsed.blocks.first.normalizedRect.left, closeTo(0.1, 0.001));
    expect(parsed.blocks.first.normalizedRect.top, closeTo(0.1, 0.001));
    expect(parsed.blocks.first.normalizedRect.right, closeTo(0.3, 0.001));
    expect(parsed.blocks.first.normalizedRect.bottom, closeTo(0.16, 0.001));
  });
}
