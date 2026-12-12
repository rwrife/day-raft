import 'dart:io';

import 'package:day_raft/adaptive.dart';
import 'package:day_raft/data/trip_store.dart';
import 'package:day_raft/domain/schedule.dart';
import 'package:day_raft/main.dart';
import 'package:day_raft/trip_screen.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show MaterialApp, TextField;
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:fluent_ui/fluent_ui.dart' show CommandBar, PageHeader, TextBox;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// ponytail: fixed snapshot avoids real SQLite transactions in widget fake async;
// integration tests cover database-backed trip rendering.
class _FixedSnapshotStore extends TripStore {
  _FixedSnapshotStore(super.db, this.value);
  final TripSnapshot value;
  @override
  Future<TripSnapshot> snapshot() async => value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE TABLE trips (id TEXT PRIMARY KEY, payload TEXT NOT NULL)',
    );
    await db.execute(
      'CREATE TABLE places (id TEXT PRIMARY KEY, name TEXT NOT NULL)',
    );
    await db.execute(
      'CREATE TABLE leg_memories ('
      'from_place_id TEXT NOT NULL, '
      'to_place_id TEXT NOT NULL, '
      'mode TEXT NOT NULL, '
      'minutes INTEGER NOT NULL, '
      'PRIMARY KEY (from_place_id, to_place_id, mode))',
    );
  });
  tearDown(() async {
    await db.close();
  });

  testWidgets('adaptive editor reorders stops with accessible buttons', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(500, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final trip = Trip(
      title: 'Saturday',
      start: DateTime(2026, 10, 25, 9),
      end: DateTime(2026, 10, 25, 12),
      stops: const [
        Stop(name: 'Bakery', dwellMinutes: 30),
        Stop(name: 'Museum', dwellMinutes: 30),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: TripEditor(store: TripStore(db), id: '1', trip: trip),
      ),
    );
    await tester.pump();
    expect(
      find.textContaining('Opening hours are your notes, not live venue data.'),
      findsNWidgets(2),
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('stop-name-0')))
          .controller!
          .text,
      'Bakery',
    );
    await tester.ensureVisible(find.text('Move down stop 1'));
    await tester.pump();
    await tester.tap(find.text('Move down stop 1'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('stop-name-0')))
          .controller!
          .text,
      'Museum',
    );
  });

  testWidgets('editor applies and overrides remembered travel time', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final store = TripStore(db);
    await store.savePlace('harbor', 'Harbor');
    await store.savePlace('museum', 'Museum');
    const key = LegMemoryKey(
      fromPlaceId: 'harbor',
      toPlaceId: 'museum',
      mode: TravelMode.walk,
    );
    await store.saveLegMemory(key, 25);
    final trip = Trip(
      title: 'Day out',
      start: DateTime(2026, 10, 25, 9),
      end: DateTime(2026, 10, 25, 12),
      stops: const [
        Stop(name: 'Start', dwellMinutes: 30),
        Stop(
          name: 'Next stop',
          dwellMinutes: 30,
          leg: Leg(mode: TravelMode.walk, minutes: 0),
        ),
      ],
    );
    tester.view.physicalSize = const Size(500, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: TripEditor(store: store, id: 'day', trip: trip),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-place-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('select-place-harbor')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-place-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('select-place-museum')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('use-memory-1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('use-memory-1')));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('travel-minutes-1')))
          .controller!
          .text,
      '25',
    );
    await tester.enterText(find.byKey(const Key('travel-minutes-1')), '40');
    await tester.tap(find.byKey(const Key('save-memory-1')));
    await tester.pumpAndSettle();
    expect(await store.legMemory(key), 40);
  });

  testWidgets('editor saves a new stop as a reusable place', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final store = TripStore(db);
    tester.view.physicalSize = const Size(500, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: TripEditor(store: store)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('trip-title')), 'A day out');
    await tester.tap(find.byKey(const Key('add-stop')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('stop-name-0')), 'Library');
    await tester.tap(find.byKey(const Key('save-place-0')));
    await tester.pumpAndSettle();

    expect((await store.snapshot()).places.values, contains('Library'));
  });

  testWidgets('trip list opens comparison for two same-day variants', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final first = Trip(
      title: 'Sunny plan',
      start: DateTime(2026, 10, 25, 9),
      end: DateTime(2026, 10, 25, 12),
      stops: const [Stop(name: 'Park', dwellMinutes: 30)],
    );
    final second = Trip(
      title: 'Rain plan',
      start: first.start,
      end: first.end,
      stops: const [Stop(name: 'Museum', dwellMinutes: 90)],
    );
    final store = _FixedSnapshotStore(
      db,
      TripSnapshot({'sunny': first, 'rain': second}, {}),
    );
    await tester.pumpWidget(MaterialApp(home: TripScreen(store: store)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('compare-sunny')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('compare-rain')));
    await tester.pumpAndSettle();

    expect(find.text('Compare plans'), findsOneWidget);
    expect(
      find.byKey(const Key('compare-duration-difference')),
      findsOneWidget,
    );
  });

  testWidgets('plan comparison stacks on phone and splits on desktop', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final first = Trip(
      start: DateTime(2026, 10, 25, 9),
      end: DateTime(2026, 10, 25, 12),
      stops: const [Stop(name: 'Park', dwellMinutes: 30)],
    );
    final second = Trip(
      start: first.start,
      end: first.end,
      stops: const [Stop(name: 'Museum', dwellMinutes: 90)],
    );

    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      DayRaftApp(
        home: PlanCompareScreen(
          firstLabel: 'Park plan',
          secondLabel: 'Museum plan',
          comparison: PlanComparison(first, second),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compare-layout-narrow')), findsOneWidget);
    expect(
      find.text('Total duration difference (B - A): +60 min'),
      findsOneWidget,
    );
    expect(find.text('Overrun difference (B - A): 0 min'), findsOneWidget);

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pumpWidget(
      DayRaftApp(
        home: PlanCompareScreen(
          firstLabel: 'Park plan',
          secondLabel: 'Museum plan',
          comparison: PlanComparison(first, second),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compare-layout-wide')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('invalid local date stays in editor without writing', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: TripEditor(store: TripStore(db))),
    );
    await tester.pump();
    await tester.enterText(find.byKey(const Key('trip-title')), 'Bad date');
    await tester.enterText(
      find.byKey(const Key('trip-start')),
      '2026-13-40 09:00',
    );
    await tester.ensureVisible(find.byKey(const Key('save-trip')));
    await tester.tap(find.byKey(const Key('save-trip')));
    await tester.pump();
    expect(find.textContaining('Invalid local date or time'), findsOneWidget);
    expect(find.byKey(const Key('trip-title')), findsOneWidget);
  });

  testWidgets('phone and desktop widths keep editor controls accessible', (
    tester,
  ) async {
    for (final width in [360.0, 1200.0]) {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        MaterialApp(home: TripEditor(store: TripStore(db))),
      );
      await tester.pump();
      expect(find.byKey(const Key('trip-title')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('save-trip')));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('iOS editor uses Cupertino navigation and editable fields', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await tester.pumpWidget(
      CupertinoApp(home: TripEditor(store: TripStore(db))),
    );
    await tester.pump();
    expect(find.byType(CupertinoNavigationBar), findsOneWidget);
    expect(find.byType(CupertinoTextField), findsNWidgets(3));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Windows uses Fluent NavigationView, PageHeader, and TextBox', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.pumpWidget(DayRaftApp(home: TripEditor(store: TripStore(db))));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(TextBox), findsWidgets);
    expect(find.byType(PageHeader), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Android uses Material Scaffold and TextField', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(DayRaftApp(home: TripEditor(store: TripStore(db))));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(TextField), findsWidgets);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'DesktopHome renders Fluent NavigationView with navigation items',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.pumpWidget(const DayRaftApp());
      await tester.pumpAndSettle();
      expect(find.text('Trips'), findsWidgets);
      expect(find.text('Local backups'), findsWidgets);
      expect(find.byType(CommandBar), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('trip editor exposes scaled controls to screen readers', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.platformDispatcher.clearTextScaleFactorTestValue);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(
      MaterialApp(home: TripEditor(store: TripStore(db))),
    );
    await tester.pump();
    expect(find.byKey(const Key('trip-title')), findsOneWidget);
    expect(
      find.semantics.byPredicate((node) {
        final data = node.getSemanticsData();
        return data.flagsCollection.isTextField &&
            data.label.contains('Trip title');
      }),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    semantics.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Windows command bar controls have 44px hit targets', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    try {
      final store = _FixedSnapshotStore(db, TripSnapshot({}, {}));
      await tester.pumpWidget(DayRaftApp(home: TripScreen(store: store)));
      await tester.pumpAndSettle();
      for (final key in [
        'fluent-new-trip',
        'fluent-refresh-trips',
        'fluent-backups',
      ]) {
        final target = find.byKey(Key(key));
        expect(target, findsOneWidget);
        final size = tester.getSize(target);
        expect(size.width, greaterThanOrEqualTo(44), reason: key);
        expect(size.height, greaterThanOrEqualTo(44), reason: key);
      }
      final bounds = tester.getRect(find.byKey(const Key('fluent-new-trip')));
      await tester.tapAt(Offset(bounds.center.dx, bounds.top + 2));
      await tester.pumpAndSettle();
      expect(find.byType(TripEditor), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }
  });

  testWidgets('Windows keyboard opens editor, traverses and exits', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _FixedSnapshotStore(db, TripSnapshot({}, {}));
    await tester.pumpWidget(DayRaftApp(home: TripScreen(store: store)));
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(TripEditor), findsOneWidget);
    expect(find.byType(TextBox), findsWidgets);

    final focused = <Key>{};
    for (var i = 0; i < 12; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      for (final key in [
        const Key('trip-title'),
        const Key('trip-start'),
        const Key('trip-end'),
      ]) {
        final field = find.descendant(
          of: find.byKey(key),
          matching: find.byType(EditableText),
        );
        if (tester.widget<EditableText>(field).focusNode.hasFocus) {
          focused.add(key);
        }
      }
    }
    expect(focused, contains(const Key('trip-title')));
    expect(focused, contains(const Key('trip-start')));
    expect(focused, contains(const Key('trip-end')));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TripEditor), findsNothing);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Windows editor Escape returns to prior page', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.pumpWidget(
      fluent.FluentApp(
        home: fluent.NavigationView(
          content: Builder(
            builder: (context) => fluent.Button(
              child: const Text('Open editor'),
              onPressed: () => Navigator.of(context).push(
                fluent.FluentPageRoute<void>(
                  builder: (_) => TripEditor(store: TripStore(db)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open editor'));
    await tester.pumpAndSettle();
    expect(find.byType(TripEditor), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TripEditor), findsNothing);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Windows trip menu works with right-click and keyboard', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    var edited = 0;
    var deleted = 0;
    await tester.pumpWidget(
      DayRaftApp(
        home: DesktopTripMenu(
          id: 'one',
          onEdit: () => edited++,
          onDelete: () => deleted++,
          child: const Text('Outing'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final menu = find.byKey(const Key('trip-menu-one'));
    expect(menu, findsOneWidget);
    final bounds = tester.getRect(menu);
    expect(bounds.width, greaterThanOrEqualTo(44));
    expect(bounds.height, greaterThanOrEqualTo(44));
    await tester.tapAt(Offset(bounds.center.dx, bounds.top + 2));
    await tester.pumpAndSettle();
    expect(find.text('Edit trip'), findsOneWidget);
    await tester.tap(find.text('Edit trip'));
    await tester.pumpAndSettle();
    expect(edited, 1);
    final point = tester.getCenter(find.text('Outing'));
    await tester.sendEventToBinding(
      PointerAddedEvent(
        pointer: 1,
        kind: PointerDeviceKind.mouse,
        position: point,
      ),
    );
    await tester.sendEventToBinding(
      PointerDownEvent(
        pointer: 1,
        kind: PointerDeviceKind.mouse,
        position: point,
        buttons: kSecondaryMouseButton,
      ),
    );
    await tester.sendEventToBinding(
      PointerUpEvent(
        pointer: 1,
        kind: PointerDeviceKind.mouse,
        position: point,
        buttons: kSecondaryMouseButton,
      ),
    );
    await tester.sendEventToBinding(
      PointerRemovedEvent(
        pointer: 1,
        kind: PointerDeviceKind.mouse,
        position: point,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Edit trip'), findsOneWidget);
    expect(find.text('Delete trip'), findsOneWidget);
    await tester.tap(find.text('Edit trip'));
    await tester.pumpAndSettle();
    expect(edited, 2);
    expect(deleted, 0);
    // Navigate to the same More control without a mouse, then invoke its menu.
    var menuFocused = false;
    for (var i = 0; i < 8; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      if (Focus.of(tester.element(find.text('More trip actions'))).hasFocus) {
        menuFocused = true;
        break;
      }
    }
    expect(
      menuFocused,
      isTrue,
      reason: 'More actions must be reachable by Tab',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Edit trip'), findsOneWidget);
    expect(find.text('Delete trip'), findsOneWidget);
    await tester.tap(find.text('Delete trip'));
    await tester.pumpAndSettle();
    expect(deleted, 1);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('adaptive buttons use host platform idiom', (tester) async {
    for (final platform in [
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.windows,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      await tester.pumpWidget(
        DayRaftApp(
          home: const AdaptiveButton(label: 'Action', onPressed: null),
        ),
      );
      await tester.pumpAndSettle();
      if (platform == TargetPlatform.iOS) {
        expect(find.byType(CupertinoButton), findsOneWidget);
      } else if (platform == TargetPlatform.android) {
        expect(find.byType(CupertinoButton), findsNothing);
        expect(find.byType(TextField), findsNothing);
      } else {
        expect(find.byType(CupertinoButton), findsNothing);
      }
      expect(tester.takeException(), isNull);
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('timeline verdict remains readable in light and dark themes', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    final trip = Trip(
      title: 'Contrast check',
      start: DateTime(2026, 10, 25, 9),
      end: DateTime(2026, 10, 25, 10),
      stops: const [
        Stop(
          name: 'Museum',
          dwellMinutes: 120,
          opening: OpeningNote(closedWeekdays: {DateTime.sunday}),
        ),
      ],
    );
    final store = _FixedSnapshotStore(db, TripSnapshot({'contrast': trip}, {}));
    for (final (brightness, expected) in [
      (Brightness.light, const Color(0xFFC62828)),
      (Brightness.dark, const Color(0xFFEF9A9A)),
    ]) {
      tester.binding.platformDispatcher.platformBrightnessTestValue =
          brightness;
      await tester.pumpWidget(DayRaftApp(home: TripScreen(store: store)));
      await tester.pumpAndSettle();
      final verdict = tester.widget<Text>(
        find.byKey(const Key('timeline-verdict')),
      );
      expect(verdict.data, contains('Overrun'));
      expect(verdict.style?.color, expected);
      final conflicts = tester.widget<Text>(
        find.byKey(const Key('timeline-conflicts-summary')),
      );
      expect(conflicts.data, contains('user-maintained opening notes'));
      expect(conflicts.style?.color, expected);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Windows large text keeps editor screen-reader controls usable', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.platformDispatcher.clearTextScaleFactorTestValue);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(DayRaftApp(home: TripEditor(store: TripStore(db))));
    await tester.pumpAndSettle();
    expect(find.byType(TextBox), findsWidgets);
    expect(
      find.semantics.byPredicate((node) {
        final data = node.getSemanticsData();
        return data.flagsCollection.isTextField &&
            data.label.contains('Trip title');
      }),
      findsOneWidget,
    );
    await tester.ensureVisible(find.byKey(const Key('save-trip')));
    await tester.pump();
    expect(tester.takeException(), isNull);
    semantics.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in [
    TargetPlatform.iOS,
    TargetPlatform.android,
    TargetPlatform.windows,
  ]) {
    testWidgets(
      '$platform editor stays accessible at AX scale and high contrast',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = Size(
          platform == TargetPlatform.windows ? 1200 : 390,
          844,
        );
        tester.view.devicePixelRatio = 1;
        tester.view.platformDispatcher.textScaleFactorTestValue = 3.3;
        tester.view.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(highContrast: true);
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            DayRaftApp(home: TripEditor(store: TripStore(db))),
          );
          await tester.pumpAndSettle();
          final context = tester.element(find.byType(TripEditor));
          expect(MediaQuery.highContrastOf(context), isTrue);
          expect(MediaQuery.textScalerOf(context).scale(10), 33);
          expect(
            find.semantics.byPredicate((node) {
              final data = node.getSemanticsData();
              return data.flagsCollection.isTextField &&
                  data.label.contains('Trip title');
            }),
            findsOneWidget,
          );
          await tester.scrollUntilVisible(
            find.byKey(const Key('save-trip')),
            200,
            scrollable: find
                .descendant(
                  of: find.byType(TripEditor),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('save-trip')), findsOneWidget);
          expect(find.bySemanticsLabel('Save trip'), findsWidgets);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.view.platformDispatcher.clearTextScaleFactorTestValue();
          tester.view.platformDispatcher.clearAccessibilityFeaturesTestValue();
        }
      },
    );
  }

  test(
    'trip CRUD persists across reopen, JSON title and cost survive',
    () async {
      final dir = await Directory.systemTemp.createTemp('day-raft');
      final path = '${dir.path}/db.sqlite';
      var store = await TripStore.openAt(databaseFactoryFfi, path);
      final trip = Trip(
        title: 'Trip',
        start: DateTime(2026, 1, 1, 9),
        end: DateTime(2026, 1, 1, 12),
        stops: [const Stop(name: 'Stop', dwellMinutes: 10, roughCost: 7)],
      );
      await store.saveTrip('a', trip);
      await store.close();
      store = await TripStore.openAt(databaseFactoryFfi, path);
      final restored = (await store.snapshot()).trips['a']!;
      expect(restored.title, 'Trip');
      expect(restored.stops.single.roughCost, 7);
      expect(
        TripSnapshot.parse((await store.snapshot()).exportJson())
            .trips['a']!
            .title,
        'Trip',
      );
      await store.deleteTrip('a');
      expect((await store.snapshot()).trips, isEmpty);
      await store.close();
      await dir.delete(recursive: true);
    },
  );
}
