import 'package:ferrogram/models/markdown_reading_prefs.dart';
import 'package:ferrogram/screens/markdown_editor_screen.dart';
import 'package:ferrogram/services/secure_prefs_service.dart';
import 'package:ferrogram/state/drive_controller.dart';
import 'package:ferrogram/theme/app_theme.dart';
import 'package:ferrogram/widgets/markdown_reading_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _InMemoryPrefsService extends SecurePrefsService {
  _InMemoryPrefsService() : super(enableLinuxFallback: false);

  String? storedMarkdownPrefs;

  @override
  Future<String?> loadMarkdownReaderPrefsJson() async => storedMarkdownPrefs;

  @override
  Future<void> saveMarkdownReaderPrefsJson(String json) async {
    storedMarkdownPrefs = json;
  }
}

void main() {
  group('MarkdownReadingPrefs', () {
    test('round-trips JSON encoding with all settings intact', () {
      const original = MarkdownReadingPrefs(
        fontFamily: MarkdownFontFamily.serif,
        surfaceTheme: MarkdownSurfaceTheme.sepia,
        paperTexture: MarkdownPaperTexture.dots,
        fontSize: 19,
        lineHeight: 1.85,
        letterSpacing: 0.4,
        readingWidth: MarkdownReadingWidth.narrow,
      );

      final decoded = MarkdownReadingPrefs.decode(original.encode());
      expect(decoded, equals(original));
    });

    test('falls back safely on invalid JSON, unknown enums, and out-of-range values', () {
      expect(
        MarkdownReadingPrefs.decode('not json'),
        equals(const MarkdownReadingPrefs()),
      );
      final clamped = MarkdownReadingPrefs.decode(
        '{"fontFamily":"comic","surfaceTheme":"neon","paperTexture":"lava",'
        '"fontSize":999,"lineHeight":0.2,"letterSpacing":99,"readingWidth":"huge"}',
      );
      expect(clamped.fontFamily, MarkdownFontFamily.sans);
      expect(clamped.surfaceTheme, MarkdownSurfaceTheme.auto);
      expect(clamped.paperTexture, MarkdownPaperTexture.smooth);
      expect(clamped.fontSize, MarkdownReadingPrefs.maxFontSize);
      expect(clamped.lineHeight, MarkdownReadingPrefs.minLineHeight);
      expect(clamped.letterSpacing, MarkdownReadingPrefs.maxLetterSpacing);
      expect(clamped.readingWidth, MarkdownReadingWidth.comfortable);
    });

    test('surface palettes keep strong foreground/background luminance contrast', () {
      for (final theme in [AppTheme.dark(), AppTheme.light()]) {
        for (final surface in MarkdownSurfaceTheme.values) {
          final palette = MarkdownSurfacePalette.resolve(surface, theme);
          final bgLum = palette.background.computeLuminance();
          final inkLum = palette.ink.computeLuminance();
          final lighter = bgLum > inkLum ? bgLum : inkLum;
          final darker = bgLum > inkLum ? inkLum : bgLum;
          final contrast = (lighter + 0.05) / (darker + 0.05);
          // WCAG AA body text minimum is 4.5:1.
          expect(
            contrast,
            greaterThan(7.0),
            reason: 'Expected crisp contrast for ${surface.name}',
          );
        }
      }
    });
  });

  group('MarkdownEditorScreen reading styles & keyboard shortcuts', () {
    Future<(_InMemoryPrefsService, DriveController)> pumpEditor(
      WidgetTester tester, {
      Size surfaceSize = const Size(1280, 820),
    }) async {
      tester.view.physicalSize = surfaceSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final prefs = _InMemoryPrefsService();
      final controller = DriveController(prefsService: prefs);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const MarkdownEditorScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (prefs, controller);
    }

    Future<void> focusEditor(WidgetTester tester) async {
      final field = find.byType(TextField).first;
      await tester.tap(field);
      await tester.pumpAndSettle();
    }

    TextEditingController editorController(WidgetTester tester) {
      return tester.widget<TextField>(find.byType(TextField).first).controller!;
    }

    Future<void> sendCombo(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      bool control = true,
      bool shift = false,
    }) async {
      if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(key);
      await tester.sendKeyUpEvent(key);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    testWidgets('updates font, paper tone, texture, and persists prefs', (tester) async {
      final (prefs, _) = await pumpEditor(tester);

      // Open Reading & Typography sheet.
      await tester.tap(find.byTooltip('Reading style & font'));
      await tester.pumpAndSettle();

      expect(find.text('Reading & Typography'), findsOneWidget);

      await tester.tap(find.text('Serif'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sepia'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paper grain'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Narrow'));
      await tester.pumpAndSettle();

      final saved = MarkdownReadingPrefs.decode(prefs.storedMarkdownPrefs);
      expect(saved.fontFamily, MarkdownFontFamily.serif);
      expect(saved.surfaceTheme, MarkdownSurfaceTheme.sepia);
      expect(saved.paperTexture, MarkdownPaperTexture.grain);
      expect(saved.readingWidth, MarkdownReadingWidth.narrow);

      // Close sheet and confirm textured background is rendered.
      Navigator.of(tester.element(find.text('Reading & Typography'))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(MarkdownPaperBackground), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('applies formatting and editing keyboard shortcuts accurately', (tester) async {
      await pumpEditor(tester);
      await focusEditor(tester);
      final ctrl = editorController(tester);

      // Seed text and select "hello"
      ctrl.value = const TextEditingValue(
        text: 'hello',
        selection: TextSelection(baseOffset: 0, extentOffset: 5),
      );
      await tester.pump();

      // Ctrl+B toggles bold on and off
      await sendCombo(tester, LogicalKeyboardKey.keyB);
      expect(ctrl.text, '**hello**');
      await sendCombo(tester, LogicalKeyboardKey.keyB);
      expect(ctrl.text, 'hello');

      // Ctrl+I italic
      await sendCombo(tester, LogicalKeyboardKey.keyI);
      expect(ctrl.text, '*hello*');
      await sendCombo(tester, LogicalKeyboardKey.keyI);
      expect(ctrl.text, 'hello');

      // Ctrl+Shift+X strikethrough
      await sendCombo(tester, LogicalKeyboardKey.keyX, shift: true);
      expect(ctrl.text, '~~hello~~');
      await sendCombo(tester, LogicalKeyboardKey.keyX, shift: true);
      expect(ctrl.text, 'hello');

      // Ctrl+E inline code
      await sendCombo(tester, LogicalKeyboardKey.keyE);
      expect(ctrl.text, '`hello`');
      await sendCombo(tester, LogicalKeyboardKey.keyE);
      expect(ctrl.text, 'hello');

      // Ctrl+K link
      await sendCombo(tester, LogicalKeyboardKey.keyK);
      expect(ctrl.text, '[hello](https://)');

      // Ctrl+1 heading, then toggle back off
      ctrl.value = const TextEditingValue(
        text: 'Title',
        selection: TextSelection.collapsed(offset: 5),
      );
      await tester.pump();
      await sendCombo(tester, LogicalKeyboardKey.digit1);
      expect(ctrl.text, '# Title');
      await sendCombo(tester, LogicalKeyboardKey.digit2);
      expect(ctrl.text, '## Title');
      await sendCombo(tester, LogicalKeyboardKey.digit2);
      expect(ctrl.text, 'Title');

      // Ctrl+D duplicates line
      await sendCombo(tester, LogicalKeyboardKey.keyD);
      expect(ctrl.text, 'Title\nTitle');

      // Ctrl+Shift+9 converts line to task and Ctrl+Enter toggles done
      ctrl.value = const TextEditingValue(
        text: 'Buy milk',
        selection: TextSelection.collapsed(offset: 8),
      );
      await tester.pump();
      await sendCombo(tester, LogicalKeyboardKey.digit9, shift: true);
      expect(ctrl.text, '- [ ] Buy milk');
      await sendCombo(tester, LogicalKeyboardKey.enter);
      expect(ctrl.text, '- [x] Buy milk');

      // Tab / Shift+Tab indents and outdents
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(ctrl.text, '  - [x] Buy milk');
      await sendCombo(tester, LogicalKeyboardKey.tab, control: false, shift: true);
      await tester.pumpAndSettle();
      expect(ctrl.text, '- [x] Buy milk');

      expect(tester.takeException(), isNull);
    });

    testWidgets('supports zoom, view toggle, escape find bar, and shortcuts dialog', (tester) async {
      final (prefs, _) = await pumpEditor(tester);

      expect(find.text('16px'), findsOneWidget);

      // Ctrl+= zooms in, Ctrl+- zooms out, Ctrl+0 resets
      await sendCombo(tester, LogicalKeyboardKey.equal);
      expect(find.text('17px'), findsOneWidget);
      await sendCombo(tester, LogicalKeyboardKey.minus);
      expect(find.text('16px'), findsOneWidget);
      await sendCombo(tester, LogicalKeyboardKey.equal);
      await sendCombo(tester, LogicalKeyboardKey.equal);
      expect(find.text('18px'), findsOneWidget);
      await sendCombo(tester, LogicalKeyboardKey.digit0);
      expect(find.text('16px'), findsOneWidget);
      expect(
        MarkdownReadingPrefs.decode(prefs.storedMarkdownPrefs).fontSize,
        16.0,
      );

      // Ctrl+Shift+V toggles to Preview, then back to Edit
      await sendCombo(tester, LogicalKeyboardKey.keyV, shift: true);
      expect(find.text('Empty Markdown file.'), findsOneWidget);
      await sendCombo(tester, LogicalKeyboardKey.keyV, shift: true);
      expect(find.byType(TextField), findsOneWidget);

      // Ctrl+F opens Find bar, Esc closes it
      await sendCombo(tester, LogicalKeyboardKey.keyF);
      expect(find.text('Replace all'), findsOneWidget);
      await sendCombo(tester, LogicalKeyboardKey.escape, control: false);
      expect(find.text('Replace all'), findsNothing);

      // Ctrl+/ opens Keyboard Shortcuts dialog
      await sendCombo(tester, LogicalKeyboardKey.slash);
      expect(find.text('Keyboard Shortcuts'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      // Ctrl+\ opens Split view on wide screen
      await sendCombo(tester, LogicalKeyboardKey.backslash);
      expect(find.byType(MarkdownPaperBackground), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });
}
