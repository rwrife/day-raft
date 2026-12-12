import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;

import 'adaptive.dart';
import 'data/backup_screen.dart';
import 'data/trip_store.dart';
import 'domain/schedule.dart';
import 'main.dart' show AdaptiveShell;

bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;

Route<void> _page(Widget child) => _ios
    ? CupertinoPageRoute<void>(builder: (_) => child)
    : isWindows
    ? fluent.FluentPageRoute<void>(builder: (_) => child)
    : MaterialPageRoute<void>(builder: (_) => child);

Widget _button(String label, VoidCallback? action, {Key? key}) =>
    AdaptiveButton(key: key, label: label, onPressed: action);

Widget _field(
  String label,
  TextEditingController controller, {
  Key? key,
  String? hint,
  TextInputType? keyboard,
  int maxLines = 1,
}) {
  return AdaptiveField(
    inputKey: key,
    label: label,
    controller: controller,
    hint: hint,
    keyboard: keyboard,
    maxLines: maxLines,
  );
}

// No UTC conversion: user enters wall-clock times for this offline day.
DateTime _date(String text) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$')
      .firstMatch(text.trim());
  if (match == null) throw const FormatException('Use yyyy-MM-dd HH:mm');
  final parts = [for (var i = 1; i <= 5; i++) int.parse(match.group(i)!)];
  final date = DateTime(parts[0], parts[1], parts[2], parts[3], parts[4]);
  if (date.year != parts[0] ||
      date.month != parts[1] ||
      date.day != parts[2] ||
      date.hour != parts[3] ||
      date.minute != parts[4]) {
    throw const FormatException('Invalid local date or time');
  }
  return date;
}

String _stamp(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} '
    '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';

int _minutes(String text, String label, {bool positive = false}) {
  final value = int.tryParse(text.trim());
  if (value == null || value < (positive ? 1 : 0) || value > 100000) {
    throw FormatException(
      '$label must be ${positive ? 'positive' : 'nonnegative'} (max 100000)',
    );
  }
  return value;
}

class TripScreen extends StatefulWidget {
  const TripScreen({super.key, this.store});
  final TripStore? store;

  @override
  State<TripScreen> createState() => _TripScreenState();
}

class _TripScreenState extends State<TripScreen> {
  TripStore? store;
  TripSnapshot? snapshot;
  String? error;
  String? compareSourceId;
  String? compareMessage;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.store != null) {
      store = widget.store;
      _refresh();
    } else {
      TripStore.open()
          .then((value) {
            if (!mounted) {
              value.close();
              return;
            }
            store = value;
            _refresh();
          })
          .catchError((Object e) {
            if (mounted) setState(() => error = '$e');
          });
    }
  }

  @override
  void dispose() {
    if (widget.store == null) store?.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final next = await store!.snapshot();
      if (mounted) {
        setState(() {
          snapshot = next;
          error = null;
          if (compareSourceId != null &&
              !next.trips.containsKey(compareSourceId)) {
            compareSourceId = null;
            compareMessage = null;
          }
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> _edit(String? id, Trip? trip) async {
    if (store == null || busy) return;
    await Navigator.push(
      context,
      _page(TripEditor(store: store!, id: id, trip: trip)),
    );
    if (mounted) await _refresh();
  }

  Future<void> _delete(String id) async {
    if (busy) return;
    final confirmed = await showAdaptivePrompt<bool>(
      context,
      (context) => AdaptiveDialog(
        title: 'Delete trip?',
        actions: [
          AdaptiveButton(
            label: 'Cancel',
            onPressed: () => Navigator.pop(context, false),
          ),
          AdaptiveButton(
            label: 'Delete',
            destructive: true,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => busy = true);
    try {
      await store!.deleteTrip(id);
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _compare(String id) async {
    final firstId = compareSourceId;
    if (firstId == null) {
      setState(() {
        compareSourceId = id;
        compareMessage = 'Choose another trip from the same day to compare.';
      });
      return;
    }
    if (firstId == id) {
      setState(() {
        compareSourceId = null;
        compareMessage = 'Plan comparison canceled.';
      });
      return;
    }
    final first = snapshot!.trips[firstId]!;
    final second = snapshot!.trips[id]!;
    if (!_sameDay(first.start, second.start)) {
      setState(
        () => compareMessage = 'Compare variants from the same calendar day.',
      );
      return;
    }
    setState(() {
      compareSourceId = null;
      compareMessage = null;
    });
    await Navigator.push(
      context,
      _page(
        PlanCompareScreen(
          firstLabel: first.title.isEmpty ? 'Untitled trip' : first.title,
          secondLabel: second.title.isEmpty ? 'Untitled trip' : second.title,
          comparison: PlanComparison(first, second),
        ),
      ),
    );
  }

  bool _sameDay(DateTime first, DateTime second) =>
      first.year == second.year &&
      first.month == second.month &&
      first.day == second.day;

  Widget _desktopCommandBar() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: fluent.ButtonTheme.merge(
        data: const fluent.ButtonThemeData(
          iconButtonStyle: fluent.ButtonStyle(
            padding: WidgetStatePropertyAll(EdgeInsets.all(14)),
          ),
        ),
        child: fluent.CommandBar(
          primaryItems: [
            fluent.CommandBarButton(
              key: const Key('fluent-new-trip'),
              icon: const Icon(fluent.FluentIcons.add),
              label: const Text('New trip'),
              tooltip: 'Create new day trip (Ctrl+N)',
              onPressed: store == null || busy ? null : () => _edit(null, null),
            ),
            fluent.CommandBarButton(
              key: const Key('fluent-refresh-trips'),
              icon: const Icon(fluent.FluentIcons.refresh),
              label: const Text('Refresh'),
              tooltip: 'Reload trips (F5)',
              onPressed: store == null || busy ? null : _refresh,
            ),
            fluent.CommandBarButton(
              key: const Key('fluent-backups'),
              icon: const Icon(fluent.FluentIcons.archive),
              label: const Text('Backups'),
              tooltip: 'Manage local JSON backups',
              onPressed: () async {
                await Navigator.push(context, _page(const BackupScreen()));
                if (mounted && store != null) await _refresh();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _tripCard(String id, Trip trip) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: isWindows
        ? DesktopTripMenu(
            id: id,
            onEdit: () => _edit(id, trip),
            onDelete: () => _delete(id),
            child: _tripContent(id, trip),
          )
        : _tripContent(id, trip),
  );

  Widget _tripContent(String id, Trip trip) => Semantics(
    label: 'Trip ${trip.title.isEmpty ? 'Untitled trip' : trip.title}',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          trip.title.isEmpty ? 'Untitled trip' : trip.title,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        Text('${_stamp(trip.start)} · ${trip.stops.length} stops'),
        _timeline(trip),
        Wrap(
          children: [
            _button('Edit', () => _edit(id, trip), key: Key('edit-$id')),
            _button('Delete', () => _delete(id)),
            _button(
              'Compare variant',
              () => _compare(id),
              key: Key('compare-$id'),
            ),
          ],
        ),
        const Divider(),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final content = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Offline plans. Travel legs and opening hours are your estimates, not live data.',
            ),
            const SizedBox(height: 8),
            if (isWindows)
              _desktopCommandBar()
            else
              Wrap(
                spacing: 12,
                children: [
                  _button(
                    'New trip',
                    store == null || busy ? null : () => _edit(null, null),
                    key: const Key('new-trip'),
                  ),
                  _button('Local backups', () async {
                    await Navigator.push(context, _page(const BackupScreen()));
                    if (mounted && store != null) await _refresh();
                  }),
                ],
              ),
            if (store == null && error == null)
              const Text('Opening local trips…'),
            if (error != null)
              Text('Error: $error', key: const Key('trip-error')),
            if (compareMessage != null)
              Text(compareMessage!, key: const Key('compare-message')),
            if (snapshot != null && snapshot!.trips.isEmpty)
              const Text('No trips yet. Create one to plan your day.'),
            for (final entry
                in snapshot?.trips.entries ?? <MapEntry<String, Trip>>[])
              _tripCard(entry.key, entry.value),
          ],
        ),
      ),
    );

    if (!isWindows) return AdaptiveShell(title: 'Day Raft', body: content);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () {
          if (store != null && !busy) _edit(null, null);
        },
        const SingleActivator(LogicalKeyboardKey.f5): () {
          if (store != null && !busy) _refresh();
        },
      },
      child: Focus(
        autofocus: true,
        child: AdaptiveShell(title: 'Day Raft', body: content),
      ),
    );
  }

  static String _conflictLabel(Conflict conflict, bool isEstimated) {
    if (conflict.kind == ConflictKind.missedAnchor) {
      return isEstimated ? 'anchor at risk' : 'missed anchor';
    }
    return conflict.kind.name;
  }

  Widget _timeline(Trip trip) {
    Timeline tl;
    try {
      tl = planTimeline(trip);
    } catch (_) {
      return const SizedBox.shrink();
    }
    final hasActuals = trip.stops.any((s) => s.actual != null);
    final verdict = hasActuals ? tl.remaining.verdict : tl.estimate.verdict;
    final slack = hasActuals
        ? tl.remaining.slackMinutes
        : tl.estimate.slackMinutes;
    final verdictLabel = switch (verdict) {
      Verdict.onTrack => 'On track (slack: ${slack}m)',
      Verdict.tight => 'Tight (slack: ${slack}m)',
      Verdict.overrun => 'Overrun (${-slack}m late)',
    };
    // ponytail: fixed light/dark palettes cover current opaque shells; derive
    // colors from resolved surface if custom user themes are introduced.
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final color = switch ((verdict, dark)) {
      (Verdict.onTrack, false) => const Color(0xFF2E7D32),
      (Verdict.tight, false) => const Color(0xFF9A3900),
      (Verdict.overrun, false) => const Color(0xFFC62828),
      (Verdict.onTrack, true) => const Color(0xFF81C784),
      (Verdict.tight, true) => const Color(0xFFFFB74D),
      (Verdict.overrun, true) => const Color(0xFFEF9A9A),
    };
    final conflicts = hasActuals
        ? tl.remaining.conflicts
        : tl.estimate.conflicts;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            verdictLabel,
            key: const Key('timeline-verdict'),
            style: TextStyle(fontWeight: FontWeight.bold, color: color),
          ),
          for (var i = 0; i < trip.stops.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '${i + 1}. ${trip.stops[i].name} · '
                '${hasActuals && trip.stops[i].actual != null ? '${trip.stops[i].actual!.status.name} · ' : ''}'
                '${_stamp(tl.remaining.stops[i].arrival)} to ${_stamp(tl.remaining.stops[i].departure)} · '
                'slack ${tl.remaining.stops[i].slackMinutes}m'
                '${trip.stops[i].anchor == null ? '' : ' · anchor ${_stamp(trip.stops[i].anchor!)}'}'
                '${conflicts.where((c) => c.stopIndex == i).isEmpty ? '' : ' · ${conflicts.where((c) => c.stopIndex == i).map((c) => _conflictLabel(c, trip.stops[i].actual == null)).join(', ')}'}',
                key: Key('timeline-stop-$i'),
              ),
            ),
          if (conflicts.isNotEmpty)
            Text(
              '${conflicts.length} conflict(s) · user-maintained opening notes and fixed anchors',
              key: const Key('timeline-conflicts-summary'),
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: dark ? const Color(0xFFEF9A9A) : const Color(0xFFC62828),
              ),
            ),
          if (hasActuals)
            Text(
              'Original estimate: ${tl.estimate.verdict.name} · slack ${tl.estimate.slackMinutes}m',
            ),
        ],
      ),
    );
  }
}

class PlanCompareScreen extends StatelessWidget {
  const PlanCompareScreen({
    super.key,
    required this.firstLabel,
    required this.secondLabel,
    required this.comparison,
  });

  final String firstLabel;
  final String secondLabel;
  final PlanComparison comparison;

  static String _duration(int minutes) => '${minutes ~/ 60}h ${minutes % 60}m';

  static String _difference(int minutes) =>
      '${minutes > 0 ? '+' : ''}$minutes min';

  Widget _variant(
    BuildContext context,
    String label,
    Schedule schedule,
    int duration,
  ) {
    final surface = isIOS
        ? CupertinoTheme.of(context).barBackgroundColor
        : isWindows
        ? fluent.FluentTheme.of(context)
              .resources
              .cardBackgroundFillColorDefault
        : Theme.of(context).colorScheme.surfaceContainerLow;
    return Container(
      decoration: BoxDecoration(
        color: surface,
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text('Total duration: ${_duration(duration)}'),
          Text('Overrun: ${schedule.overrunMinutes} min'),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final firstSchedule = comparison.firstSchedule;
    final secondSchedule = comparison.secondSchedule;
    final firstDuration = comparison.firstDurationMinutes;
    final secondDuration = comparison.secondDurationMinutes;
    return AdaptiveShell(
      title: 'Compare plans',
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide = isWindows || constraints.maxWidth >= 700;
          final first = _variant(
            context,
            firstLabel,
            firstSchedule,
            firstDuration,
          );
          final second = _variant(
            context,
            secondLabel,
            secondSchedule,
            secondDuration,
          );
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (wide)
                      Row(
                        key: const Key('compare-layout-wide'),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: first),
                          const SizedBox(width: 16),
                          Expanded(child: second),
                        ],
                      )
                    else ...[
                      Column(
                        key: const Key('compare-layout-narrow'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [first, const SizedBox(height: 12), second],
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text(
                      'Total duration difference (B - A): '
                      '${_difference(comparison.durationDifferenceMinutes)}',
                      key: const Key('compare-duration-difference'),
                    ),
                    Text(
                      'Overrun difference (B - A): '
                      '${_difference(comparison.overrunDifferenceMinutes)}',
                      key: const Key('compare-overrun-difference'),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// Right-click and keyboard-accessible More actions share the same native menu.
class DesktopTripMenu extends StatefulWidget {
  const DesktopTripMenu({
    super.key,
    required this.id,
    required this.onEdit,
    required this.onDelete,
    required this.child,
  });

  final String id;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final Widget child;

  @override
  State<DesktopTripMenu> createState() => _DesktopTripMenuState();
}

class _DesktopTripMenuState extends State<DesktopTripMenu> {
  final controller = fluent.FlyoutController();
  bool hovered = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _showMenu([Offset? position]) {
    controller.showFlyout<void>(
      position: position,
      builder: (_) => fluent.MenuFlyout(
        items: [
          fluent.MenuFlyoutItem(
            text: const Text('Edit trip'),
            onPressed: widget.onEdit,
          ),
          fluent.MenuFlyoutItem(
            text: const Text('Delete trip'),
            onPressed: widget.onDelete,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => fluent.FlyoutTarget(
    controller: controller,
    child: MouseRegion(
      onEnter: (_) => setState(() => hovered = true),
      onExit: (_) => setState(() => hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: (details) => _showMenu(details.globalPosition),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: hovered
                ? fluent.FluentTheme.of(context)
                      .resources
                      .subtleFillColorSecondary
                : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              widget.child,
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                child: fluent.Button(
                  key: Key('trip-menu-${widget.id}'),
                  onPressed: _showMenu,
                  child: const Text('More trip actions'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _StopDraft {
  _StopDraft([Stop? stop])
    : name = TextEditingController(text: stop?.name ?? ''),
      dwell = TextEditingController(text: '${stop?.dwellMinutes ?? 30}'),
      cost = TextEditingController(text: '${stop?.roughCost ?? 0}'),
      notes = TextEditingController(text: stop?.notes ?? ''),
      placeId = stop?.placeId,
      mode = stop?.leg?.mode ?? TravelMode.walk,
      travel = TextEditingController(text: '${stop?.leg?.minutes ?? 0}'),
      anchor = TextEditingController(
        text: stop?.anchor == null ? '' : _stamp(stop!.anchor!),
      ),
      opens = TextEditingController(
        text: stop?.opening?.opensAt == null
            ? ''
            : _clock(stop!.opening!.opensAt!),
      ),
      closes = TextEditingController(
        text: stop?.opening?.closesAt == null
            ? ''
            : _clock(stop!.opening!.closesAt!),
      ),
      closed = TextEditingController(
        text: stop?.opening == null
            ? ''
            : ([...stop!.opening!.closedWeekdays]..sort()).join(','),
      ),
      actualStatus = stop?.actual?.status,
      actualArrival = TextEditingController(
        text: stop?.actual?.arrival == null
            ? ''
            : _stamp(stop!.actual!.arrival!),
      ),
      actualDeparture = TextEditingController(
        text: stop?.actual == null ? '' : _stamp(stop!.actual!.departure),
      );
  final TextEditingController name,
      dwell,
      cost,
      notes,
      travel,
      anchor,
      opens,
      closes,
      closed,
      actualArrival,
      actualDeparture;
  String? placeId;
  TravelMode mode;
  StopStatus? actualStatus;

  static String _clock(int minutes) =>
      '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';
  static int? _time(String input) {
    if (input.trim().isEmpty) return null;
    final match = RegExp(r'^(\d{2}):(\d{2})$').firstMatch(input.trim());
    if (match == null) throw const FormatException('Opening hours: use HH:mm');
    final hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    if (hour > 24 || minute > 59 || (hour == 24 && minute != 0)) {
      throw const FormatException('Invalid opening hour');
    }
    return hour * 60 + minute;
  }

  Stop parse() {
    final weekdays = <int>{};
    if (closed.text.trim().isNotEmpty) {
      for (final part in closed.text.split(',')) {
        final day = int.tryParse(part.trim());
        if (day == null || day < 1 || day > 7) {
          throw const FormatException(
            'Closed weekdays: use comma-separated 1–7 (Monday=1)',
          );
        }
        weekdays.add(day);
      }
    }
    final open = _time(opens.text);
    final close = _time(closes.text);
    if ((open == null) != (close == null)) {
      throw const FormatException('Enter both opening and closing time');
    }
    if (name.text.trim().isEmpty) {
      throw const FormatException('Stop name required');
    }
    StopActual? actual;
    if (actualStatus != null) {
      final dep = actualDeparture.text.trim().isEmpty
          ? null
          : _date(actualDeparture.text);
      if (dep == null) {
        throw const FormatException('Actual departure required when marked');
      }
      final arr = actualArrival.text.trim().isEmpty
          ? null
          : _date(actualArrival.text);
      if (actualStatus == StopStatus.skipped && arr != null) {
        throw const FormatException('Skipped stop has no arrival time');
      }
      if (actualStatus != StopStatus.skipped && arr == null) {
        throw const FormatException(
          'Arrival time required for completed/late stop',
        );
      }
      actual = StopActual(status: actualStatus!, departure: dep, arrival: arr);
    }
    return Stop(
      name: name.text.trim(),
      dwellMinutes: _minutes(dwell.text, 'Dwell', positive: true),
      placeId: placeId,
      roughCost: _minutes(cost.text, 'Rough cost'),
      notes: notes.text,
      actual: actual,
      leg: Leg(mode: mode, minutes: _minutes(travel.text, 'Travel')),
      anchor: anchor.text.trim().isEmpty ? null : _date(anchor.text),
      opening: open == null && weekdays.isEmpty
          ? null
          : OpeningNote(
              opensAt: open,
              closesAt: close,
              closedWeekdays: weekdays,
            ),
    );
  }

  void dispose() {
    for (final controller in [
      name,
      dwell,
      cost,
      notes,
      travel,
      anchor,
      opens,
      closes,
      closed,
      actualArrival,
      actualDeparture,
    ]) {
      controller.dispose();
    }
  }
}

class TripEditor extends StatefulWidget {
  const TripEditor({super.key, required this.store, this.id, this.trip});
  final TripStore store;
  final String? id;
  final Trip? trip;
  @override
  State<TripEditor> createState() => _TripEditorState();
}

class _TripEditorState extends State<TripEditor> {
  late final TextEditingController title, start, end;
  late final List<_StopDraft> stops;
  Map<String, String> places = {};
  final Map<int, int> rememberedMinutes = {};
  String? error;
  String? placeError;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    title = TextEditingController(text: widget.trip?.title ?? '');
    start = TextEditingController(
      text: _stamp(
        widget.trip?.start ?? DateTime(now.year, now.month, now.day, 9),
      ),
    );
    end = TextEditingController(
      text: _stamp(
        widget.trip?.end ?? DateTime(now.year, now.month, now.day, 18),
      ),
    );
    stops = [
      for (final stop in widget.trip?.stops ?? <Stop>[]) _StopDraft(stop),
    ];
    _loadPlaces();
  }

  @override
  void dispose() {
    title.dispose();
    start.dispose();
    end.dispose();
    for (final stop in stops) {
      stop.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (saving) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (title.text.trim().isEmpty) {
        throw const FormatException('Trip title required');
      }
      final trip = Trip(
        title: title.text.trim(),
        start: _date(start.text),
        end: _date(end.text),
        stops: [for (final stop in stops) stop.parse()],
      );
      const ScheduleEngine().calculate(trip);
      await widget.store.saveTrip(
        widget.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
        trip,
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _loadPlaces() async {
    try {
      final next = await widget.store.snapshot();
      if (mounted) {
        setState(() {
          places = Map.of(next.places);
          placeError = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => placeError = 'Saved places unavailable: $e');
    }
  }

  Future<void> _selectSavedPlace(int index) async {
    if (places.isEmpty) {
      setState(() => placeError = 'Save a place first, then choose it here.');
      return;
    }
    final selected = await showAdaptivePrompt<String>(
      context,
      (context) => AdaptiveDialog(
        title: 'Choose a saved place',
        content: SizedBox(
          width: 360,
          height: 280,
          child: ListView(
            children: [
              for (final entry in places.entries)
                AdaptiveButton(
                  key: Key('select-place-${entry.key}'),
                  label: entry.value,
                  onPressed: () => Navigator.pop(context, entry.key),
                ),
            ],
          ),
        ),
        actions: [
          AdaptiveButton(
            label: 'Cancel',
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    final stop = stops[index];
    setState(() {
      stop.placeId = selected;
      stop.name.text = places[selected]!;
      placeError = null;
    });
    await _refreshAdjacentMemories(index);
  }

  Future<void> _savePlace(int index) async {
    final stop = stops[index];
    final name = stop.name.text.trim();
    if (name.isEmpty) {
      setState(() => placeError = 'Enter a stop name before saving it.');
      return;
    }
    try {
      var id = stop.placeId;
      id ??= places.entries
          .where(
            (entry) => entry.value.trim().toLowerCase() == name.toLowerCase(),
          )
          .firstOrNull
          ?.key;
      if (id == null) {
        final base = DateTime.now().microsecondsSinceEpoch.toString();
        id = base;
        var suffix = 1;
        while (places.containsKey(id)) {
          id = '$base-$suffix';
          suffix++;
        }
      }
      if (id == null) throw StateError('Could not create a saved place ID');
      final savedId = id;
      await widget.store.savePlace(savedId, name);
      if (!mounted) return;
      setState(() {
        stop.placeId = savedId;
        places[savedId] = name;
        placeError = null;
      });
      await _refreshAdjacentMemories(index);
    } catch (e) {
      if (mounted) setState(() => placeError = '$e');
    }
  }

  Future<void> _loadRememberedMinutes(int index) async {
    if (index == 0 ||
        stops[index - 1].placeId == null ||
        stops[index].placeId == null) {
      if (mounted) setState(() => rememberedMinutes.remove(index));
      return;
    }
    try {
      final minutes = await widget.store.legMemory(
        LegMemoryKey(
          fromPlaceId: stops[index - 1].placeId!,
          toPlaceId: stops[index].placeId!,
          mode: stops[index].mode,
        ),
      );
      if (mounted) {
        setState(() {
          if (minutes == null) {
            rememberedMinutes.remove(index);
          } else {
            rememberedMinutes[index] = minutes;
          }
          placeError = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => placeError = '$e');
    }
  }

  Future<void> _refreshAdjacentMemories(int index) async {
    await _loadRememberedMinutes(index);
    if (index + 1 < stops.length) {
      await _loadRememberedMinutes(index + 1);
    }
  }

  Future<void> _refreshRememberedMinutes() async {
    if (mounted) setState(() => rememberedMinutes.clear());
    for (var i = 0; i < stops.length; i++) {
      await _loadRememberedMinutes(i);
    }
  }

  Future<void> _saveRememberedMinutes(int index) async {
    if (index == 0 ||
        stops[index - 1].placeId == null ||
        stops[index].placeId == null) {
      return;
    }
    try {
      final key = LegMemoryKey(
        fromPlaceId: stops[index - 1].placeId!,
        toPlaceId: stops[index].placeId!,
        mode: stops[index].mode,
      );
      final minutes = _minutes(stops[index].travel.text, 'Travel');
      await widget.store.saveLegMemory(key, minutes);
      if (mounted) {
        setState(() {
          rememberedMinutes[index] = minutes;
          placeError = 'Saved $minutes minutes for this leg.';
        });
      }
    } catch (e) {
      if (mounted) setState(() => placeError = '$e');
    }
  }

  void _useRememberedMinutes(int index) {
    final minutes = rememberedMinutes[index];
    if (minutes == null) return;
    setState(() => stops[index].travel.text = '$minutes');
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: isWindows
        ? {
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (!saving) Navigator.pop(context);
            },
          }
        : {},
    child: Focus(
      autofocus: isWindows,
      child: AdaptiveShell(
        title: widget.trip == null ? 'New trip' : 'Edit trip',
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _field('Trip title', title, key: const Key('trip-title')),
                _field(
                  'Start (yyyy-MM-dd HH:mm)',
                  start,
                  key: const Key('trip-start'),
                  hint: '2026-10-25 09:00',
                ),
                _field(
                  'End (yyyy-MM-dd HH:mm)',
                  end,
                  key: const Key('trip-end'),
                  hint: '2026-10-25 18:00',
                ),
                const Text(
                  'Local clock times. For overnight trips, enter next-day end date.',
                ),
                if (placeError != null)
                  Text(placeError!, key: const Key('place-error')),
                for (var i = 0; i < stops.length; i++) _stopFields(i),
                _button(
                  'Add stop',
                  stops.length >= 1000
                      ? null
                      : () => setState(() => stops.add(_StopDraft())),
                  key: const Key('add-stop'),
                ),
                if (error != null)
                  Text('Error: $error', key: const Key('editor-error')),
                Wrap(
                  children: [
                    _button(
                      'Save trip',
                      saving ? null : _save,
                      key: const Key('save-trip'),
                    ),
                    _button('Cancel', () => Navigator.pop(context)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _stopFields(int index) {
    final stop = stops[index];
    return Semantics(
      label: 'Stop ${index + 1}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(),
          Text(
            'Stop ${index + 1}',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          Wrap(
            children: [
              _button(
                'Move up stop ${index + 1}',
                index == 0
                    ? null
                    : () {
                        setState(() {
                          final item = stops.removeAt(index);
                          stops.insert(index - 1, item);
                        });
                        _refreshRememberedMinutes();
                      },
              ),
              _button(
                'Move down stop ${index + 1}',
                index == stops.length - 1
                    ? null
                    : () {
                        setState(() {
                          final item = stops.removeAt(index);
                          stops.insert(index + 1, item);
                        });
                        _refreshRememberedMinutes();
                      },
              ),
              _button('Remove stop ${index + 1}', () {
                setState(() => stops.removeAt(index).dispose());
                rememberedMinutes.remove(index);
                _refreshRememberedMinutes();
              }),
            ],
          ),
          _field('Stop name', stop.name, key: Key('stop-name-$index')),
          Text(
            stop.placeId == null
                ? 'Not linked to a saved place'
                : 'Saved place: ${places[stop.placeId] ?? stop.name}',
          ),
          Wrap(
            children: [
              _button(
                'Choose saved place',
                () => _selectSavedPlace(index),
                key: Key('pick-place-$index'),
              ),
              _button(
                'Save as saved place',
                () => _savePlace(index),
                key: Key('save-place-$index'),
              ),
              if (stop.placeId != null)
                _button('Unlink saved place', () {
                  setState(() {
                    stop.placeId = null;
                  });
                  _refreshAdjacentMemories(index);
                }),
            ],
          ),
          _field(
            'Dwell minutes',
            stop.dwell,
            key: Key('stop-dwell-$index'),
            keyboard: TextInputType.number,
          ),
          _field(
            'Rough cost (whole units; your currency)',
            stop.cost,
            keyboard: TextInputType.number,
          ),
          _field('Notes', stop.notes, maxLines: 2),
          Text('Travel to this stop: ${stop.mode.name} (user estimate)'),
          Wrap(
            children: [
              for (final mode in TravelMode.values)
                _button(mode.name, () {
                  setState(() => stop.mode = mode);
                  _loadRememberedMinutes(index);
                }),
            ],
          ),
          _field(
            'Travel minutes to this stop',
            stop.travel,
            key: Key('travel-minutes-$index'),
            keyboard: TextInputType.number,
          ),
          if (index > 0 &&
              stops[index - 1].placeId != null &&
              stop.placeId != null) ...[
            if (rememberedMinutes.containsKey(index))
              _button(
                'Use remembered travel: ${rememberedMinutes[index]} min',
                () => _useRememberedMinutes(index),
                key: Key('use-memory-$index'),
              ),
            _button(
              'Save travel memory',
              () => _saveRememberedMinutes(index),
              key: Key('save-memory-$index'),
            ),
          ],
          _field('Fixed arrival (yyyy-MM-dd HH:mm; optional)', stop.anchor),
          _field('Opens (HH:mm; optional)', stop.opens),
          _field('Closes (HH:mm; optional)', stop.closes),
          _field('Closed weekdays (1–7; Monday=1)', stop.closed, hint: '6,7'),
          const Text('Day-of actual (entered by you):'),
          Wrap(
            children: [
              _button(
                'Pending stop ${index + 1}',
                () => setState(() {
                  stop.actualStatus = null;
                  stop.actualArrival.clear();
                  stop.actualDeparture.clear();
                }),
              ),
              for (final status in StopStatus.values)
                _button(
                  '${status.name} stop ${index + 1}',
                  () => setState(() {
                    stop.actualStatus = status;
                    if (status == StopStatus.skipped) {
                      stop.actualArrival.clear();
                    }
                  }),
                ),
            ],
          ),
          if (stop.actualStatus != null) ...[
            Text('Status: ${stop.actualStatus!.name}'),
            if (stop.actualStatus != StopStatus.skipped)
              _field(
                'Actual arrival (yyyy-MM-dd HH:mm)',
                stop.actualArrival,
                key: Key('actual-arrival-$index'),
              ),
            _field(
              'Actual departure (yyyy-MM-dd HH:mm)',
              stop.actualDeparture,
              key: Key('actual-departure-$index'),
            ),
          ],
          const Text(
            'Opening hours are your notes, not live venue data. Recheck legs after changing stop order.',
          ),
        ],
      ),
    );
  }
}
