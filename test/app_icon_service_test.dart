import 'package:flutter_test/flutter_test.dart';
import 'package:ferrogram/services/app_icon_service.dart';

void main() {
  group('AppIconService.prepareLauncherDesktopEntry', () {
    const packaged = '''
[Desktop Entry]
Type=Application
Name=FerroGram
Comment=Personal cloud drive backed by Telegram
Exec=/opt/ferrogram/ferrogram %U
Icon=com.ferrogram.ferrogram
Terminal=false
Categories=Network;Utility;
StartupWMClass=com.ferrogram.ferrogram
''';
    const reorderedUserEntry = '''
[Desktop Entry]
Type=Application
Name=FerroGram
Comment=Personal cloud drive backed by Telegram
Exec=/opt/ferrogram/ferrogram %U
Icon=com.ferrogram.ferrogram
Terminal=false
StartupWMClass=com.ferrogram.ferrogram
Categories=Network;Utility;
''';

    test('adopts an equivalent user entry despite field order differences', () {
      final prepared = AppIconService.prepareLauncherDesktopEntry(
        packagedContents: packaged,
        existingContents: reorderedUserEntry,
      );

      expect(prepared, contains('# FerroGram managed accent icon override'));
      expect(prepared, contains('Exec=/opt/ferrogram/ferrogram %U'));
    });

    test('does not replace a customized user launcher entry', () {
      final prepared = AppIconService.prepareLauncherDesktopEntry(
        packagedContents: packaged,
        existingContents: packaged.replaceFirst(
          'Exec=/opt/ferrogram/ferrogram %U',
          'Exec=my-custom-launcher',
        ),
      );

      expect(prepared, isNull);
    });
  });

  group('AppIconService.replaceDesktopEntryIcon', () {
    test('replaces the launcher icon and preserves the other desktop fields', () {
      const desktopEntry = '''
[Desktop Entry]
Name=FerroGram
Exec=ferrogram %U
Icon=com.ferrogram.ferrogram
Terminal=false
''';

      final updated = AppIconService.replaceDesktopEntryIcon(
        desktopEntry,
        '/home/test user/.local/share/ferrogram/theme_icons/teal.png',
      );

      expect(updated, contains('Exec=ferrogram %U'));
      expect(
        updated,
        contains(
          r'Icon=/home/test\suser/.local/share/ferrogram/theme_icons/teal.png',
        ),
      );
      expect(updated, contains('Terminal=false'));
    });

    test('reports malformed desktop entries without an icon field', () {
      expect(
        () => AppIconService.replaceDesktopEntryIcon(
          '[Desktop Entry]\nName=FerroGram\n',
          '/tmp/icon.png',
        ),
        throwsFormatException,
      );
    });
  });
}
