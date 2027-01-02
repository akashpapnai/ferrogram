import 'package:ferrogram/widgets/drawer_edge_peek.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shows peek hint on left-edge hold and opens drawer on drag right',
      (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DrawerEdgePeek(
            enabled: true,
            onOpenDrawer: () => opened++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(10, 260));
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pump(const Duration(milliseconds: 200));

    // Hint icon appears while holding on the left edge.
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    expect(opened, 0);

    // Drag right past open threshold triggers drawer open.
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();
    expect(opened, 1);

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('release without dragging hides hint and does not open drawer',
      (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DrawerEdgePeek(
            enabled: true,
            onOpenDrawer: () => opened++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(8, 260));
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();

    expect(opened, 0);
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
  });

  testWidgets('vertical scroll cancels hint without opening drawer',
      (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DrawerEdgePeek(
            enabled: true,
            onOpenDrawer: () => opened++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(10, 200));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveBy(const Offset(2, 60));
    await tester.pump(const Duration(milliseconds: 250));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(opened, 0);
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
  });

  testWidgets('ignores edge hold when disabled (wide/desktop mode)',
      (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DrawerEdgePeek(
            enabled: false,
            onOpenDrawer: () => opened++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(8, 260));
    await tester.pump(const Duration(milliseconds: 250));
    await gesture.moveBy(const Offset(90, 0));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(opened, 0);
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
  });
}
