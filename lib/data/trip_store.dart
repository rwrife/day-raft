import 'dart:convert';
import 'dart:io';

import 'package:day_raft/domain/schedule.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite/sqflite.dart' as mobile;
import 'package:flutter/foundation.dart';

/// One SQLite transaction replaces a complete validated snapshot. The domain
/// has no trip IDs yet; IDs here remain stable across exports and imports.
class TripStore {
  TripStore(this.db, {this.maxEntries = TripSnapshot.maxEntries});
  final Database db;
  static const schemaVersion = 2;

  /// Per-collection cap shared by import, mutation and export so any stored
  /// state is guaranteed to have a parseable export. Lowerable in tests.
  final int maxEntries;

  static Future<TripStore> open() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = '${dir.path}${Platform.pathSeparator}day-raft.sqlite';
    final factory =
        defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux
        ? databaseFactoryFfi
        : mobile.databaseFactory;
    if (identical(factory, databaseFactoryFfi)) sqfliteFfiInit();
    return openAt(factory, file);
  }

  /// Forward migrations keyed by the version they produce. Step N runs when
  /// upgrading from N-1; a missing step aborts the open without changing data.
  static const Map<int, Future<void> Function(Database)> migrations = {
    2: _createLegMemoryTable,
  };

  static Future<void> _createLegMemoryTable(Database db) => db.execute(
    'CREATE TABLE leg_memories ('
    'from_place_id TEXT NOT NULL, '
    'to_place_id TEXT NOT NULL, '
    'mode TEXT NOT NULL, '
    'minutes INTEGER NOT NULL, '
    'PRIMARY KEY (from_place_id, to_place_id, mode))',
  );

  static Future<TripStore> openAt(
    DatabaseFactory factory,
    String path, {
    int version = schemaVersion,
    Map<int, Future<void> Function(Database)> steps = migrations,
    int maxEntries = TripSnapshot.maxEntries,
  }) async {
    return TripStore(
      await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: version,
          onCreate: (db, v) async {
            await db.execute(
              'CREATE TABLE trips (id TEXT PRIMARY KEY, payload TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE places (id TEXT PRIMARY KEY, name TEXT NOT NULL)',
            );
            if (v >= 2) await migrations[2]!(db);
          },
          onUpgrade: (db, from, to) async {
            for (var next = from + 1; next <= to; next++) {
              final step = steps[next];
              if (step == null) {
                throw StateError('Missing database migration to $next');
              }
              await step(db);
            }
          },
          onDowngrade: (db, from, to) =>
              throw StateError('Database is newer ($from) than app ($to)'),
        ),
      ),
      maxEntries: maxEntries,
    );
  }

  Future<void> close() => db.close();

  Future<TripSnapshot> snapshot() => db.transaction(_snapshot);

  Future<TripSnapshot> _snapshot(DatabaseExecutor executor) async {
    final trips = <String, Trip>{};
    for (final row in await executor.query('trips')) {
      trips[row['id']! as String] = decodeTrip(
        jsonDecode(row['payload']! as String),
      );
    }
    final places = <String, String>{};
    for (final row in await executor.query('places')) {
      places[row['id']! as String] = row['name']! as String;
    }
    final memories = <LegMemoryKey, int>{};
    for (final row in await executor.query('leg_memories')) {
      memories[LegMemoryKey(
            fromPlaceId: row['from_place_id']! as String,
            toPlaceId: row['to_place_id']! as String,
            mode: TravelMode.values.byName(row['mode']! as String),
          )] =
          row['minutes']! as int;
    }
    return TripSnapshot(trips, places, memories);
  }

  Future<void> _assertExportable(DatabaseExecutor txn) async {
    (await _snapshot(txn)).exportJson(maxEntries: maxEntries);
  }

  Future<void> saveTrip(String id, Trip trip) async {
    _id(id);
    // Validate at trust boundary before touching disk.
    const ScheduleEngine().calculate(trip);
    await db.transaction((txn) async {
      await txn.insert('trips', {
        'id': id,
        'payload': jsonEncode(encodeTrip(trip)),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await _assertExportable(txn);
    });
  }

  Future<void> deleteTrip(String id) async {
    await db.transaction(
      (txn) async => txn.delete('trips', where: 'id = ?', whereArgs: [id]),
    );
  }

  Future<void> savePlace(String id, String name) async {
    _id(id);
    if (name.trim().isEmpty) throw const FormatException('Empty place name');
    await db.transaction((txn) async {
      await txn.insert('places', {
        'id': id,
        'name': name,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await _assertExportable(txn);
    });
  }

  Future<void> deletePlace(String id) async {
    _id(id);
    await db.transaction((txn) async {
      await txn.delete(
        'leg_memories',
        where: 'from_place_id = ? OR to_place_id = ?',
        whereArgs: [id, id],
      );
      await txn.delete('places', where: 'id = ?', whereArgs: [id]);
    });
  }

  Future<void> saveLegMemory(LegMemoryKey key, int minutes) async {
    _id(key.fromPlaceId);
    _id(key.toPlaceId);
    if (minutes < 0 || minutes > 100000) {
      throw const FormatException(
        'Travel minutes must be between 0 and 100000',
      );
    }
    await db.transaction((txn) async {
      await txn.insert('leg_memories', {
        'from_place_id': key.fromPlaceId,
        'to_place_id': key.toPlaceId,
        'mode': key.mode.name,
        'minutes': minutes,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await _assertExportable(txn);
    });
  }

  Future<int?> legMemory(LegMemoryKey key) async {
    _id(key.fromPlaceId);
    _id(key.toPlaceId);
    final rows = await db.query(
      'leg_memories',
      columns: ['minutes'],
      where: 'from_place_id = ? AND to_place_id = ? AND mode = ?',
      whereArgs: [key.fromPlaceId, key.toPlaceId, key.mode.name],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['minutes']! as int;
  }

  Future<void> wipe() async {
    await db.transaction((txn) async {
      await txn.delete('trips');
      await txn.delete('places');
      await txn.delete('leg_memories');
    });
  }

  Future<void> import(TripSnapshot incoming, {required bool replace}) async {
    // Merge keeps local entries on ID collision; never silently overwrites.
    await db.transaction((txn) async {
      if (replace) {
        if (incoming.trips.length > maxEntries ||
            incoming.places.length > maxEntries ||
            incoming.legMemories.length > maxEntries) {
          throw const FormatException('Import exceeds entry limit');
        }
        await txn.delete('trips');
        await txn.delete('places');
        await txn.delete('leg_memories');
      }
      for (final entry in incoming.trips.entries) {
        await txn.insert(
          'trips',
          {'id': entry.key, 'payload': jsonEncode(encodeTrip(entry.value))},
          conflictAlgorithm: replace
              ? ConflictAlgorithm.replace
              : ConflictAlgorithm.ignore,
        );
      }
      for (final entry in incoming.places.entries) {
        await txn.insert(
          'places',
          {'id': entry.key, 'name': entry.value},
          conflictAlgorithm: replace
              ? ConflictAlgorithm.replace
              : ConflictAlgorithm.ignore,
        );
      }
      for (final entry in incoming.legMemories.entries) {
        await txn.insert(
          'leg_memories',
          {
            'from_place_id': entry.key.fromPlaceId,
            'to_place_id': entry.key.toPlaceId,
            'mode': entry.key.mode.name,
            'minutes': entry.value,
          },
          conflictAlgorithm: replace
              ? ConflictAlgorithm.replace
              : ConflictAlgorithm.ignore,
        );
      }
      await _assertExportable(txn);
    });
  }
}

class LegMemoryKey {
  const LegMemoryKey({
    required this.fromPlaceId,
    required this.toPlaceId,
    required this.mode,
  });

  final String fromPlaceId;
  final String toPlaceId;
  final TravelMode mode;

  @override
  bool operator ==(Object other) =>
      other is LegMemoryKey &&
      other.fromPlaceId == fromPlaceId &&
      other.toPlaceId == toPlaceId &&
      other.mode == mode;

  @override
  int get hashCode => Object.hash(fromPlaceId, toPlaceId, mode);
}

class TripSnapshot {
  TripSnapshot(
    Map<String, Trip> trips,
    Map<String, String> places, [
    Map<LegMemoryKey, int> legMemories = const {},
  ]) : trips = Map.unmodifiable(trips),
       places = Map.unmodifiable(places),
       legMemories = Map.unmodifiable(legMemories) {
    for (final entry in trips.entries) {
      _id(entry.key);
      const ScheduleEngine().calculate(entry.value);
    }
    for (final entry in places.entries) {
      _id(entry.key);
      if (entry.value.trim().isEmpty) {
        throw const FormatException('Empty place name');
      }
    }
    for (final entry in legMemories.entries) {
      _id(entry.key.fromPlaceId);
      _id(entry.key.toPlaceId);
      if (entry.value < 0 || entry.value > 100000) {
        throw const FormatException('Invalid remembered travel minutes');
      }
      if (!places.containsKey(entry.key.fromPlaceId) ||
          !places.containsKey(entry.key.toPlaceId)) {
        throw const FormatException(
          'Remembered travel time needs saved places',
        );
      }
    }
  }
  final Map<String, Trip> trips;
  final Map<String, String> places;
  final Map<LegMemoryKey, int> legMemories;

  static const maxEntries = 10000;
  static const maxBytes = 10 * 1024 * 1024;
  static const backupSchemaVersion = 2;

  /// Export refuses a payload that [parse] callers (10 MB picker limit) could
  /// not restore, so a backup is never silently unrestorable.
  String exportJson({int maxEntries = TripSnapshot.maxEntries}) {
    if (trips.length > maxEntries ||
        places.length > maxEntries ||
        legMemories.length > maxEntries) {
      throw const FormatException('Backup exceeds entry limit');
    }
    final json = jsonEncode({
      'schemaVersion': backupSchemaVersion,
      'trips': {for (final e in trips.entries) e.key: encodeTrip(e.value)},
      'places': places,
      'legMemories': [
        for (final entry in legMemories.entries)
          {
            'fromPlaceId': entry.key.fromPlaceId,
            'toPlaceId': entry.key.toPlaceId,
            'mode': entry.key.mode.name,
            'minutes': entry.value,
          },
      ],
    });
    if (utf8.encode(json).length > maxBytes) {
      throw const FormatException('Backup exceeds 10 MB; delete entries first');
    }
    return json;
  }

  static TripSnapshot parse(String text) {
    final value = jsonDecode(text);
    final root = _object(value);
    final version = root['schemaVersion'];
    if (version != 1 && version != backupSchemaVersion) {
      throw const FormatException('Unsupported backup schemaVersion');
    }
    final rawTrips = _object(root['trips']);
    final rawPlaces = _object(root['places']);
    final rawMemories = root['legMemories'];
    if (rawMemories != null &&
        (rawMemories is! List || rawMemories.length > maxEntries)) {
      throw const FormatException('Invalid remembered travel times');
    }
    if (rawTrips.length > maxEntries || rawPlaces.length > maxEntries) {
      throw const FormatException('Backup exceeds entry limit');
    }
    final memories = <LegMemoryKey, int>{};
    for (final raw in rawMemories as List? ?? <Object?>[]) {
      final row = _object(raw);
      final key = _decodeLegMemory(row);
      if (memories.containsKey(key)) {
        throw const FormatException('Duplicate remembered travel time');
      }
      memories[key] = _int(row['minutes']);
    }
    return TripSnapshot(
      {for (final e in rawTrips.entries) e.key: decodeTrip(e.value)},
      {for (final e in rawPlaces.entries) e.key: _string(e.value)},
      memories,
    );
  }
}

LegMemoryKey _decodeLegMemory(Map<String, dynamic> row) {
  final mode = TravelMode.values
      .where((value) => value.name == row['mode'])
      .firstOrNull;
  if (mode == null) throw const FormatException('Invalid travel mode');
  return LegMemoryKey(
    fromPlaceId: _string(row['fromPlaceId']),
    toPlaceId: _string(row['toPlaceId']),
    mode: mode,
  );
}

void _id(String id) {
  if (id.trim().isEmpty || id.length > 128) {
    throw const FormatException('Invalid ID');
  }
}

Map<String, dynamic> _object(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Expected object');
  }
  return value;
}

String _string(Object? value) {
  if (value is! String) throw const FormatException('Expected string');
  return value;
}

int _int(Object? value) {
  if (value is! int) throw const FormatException('Expected integer');
  return value;
}

DateTime _date(Object? value) {
  final raw = _string(value);
  final date = DateTime.tryParse(raw);
  if (date == null || date.toIso8601String() != raw) {
    throw const FormatException('Invalid ISO date');
  }
  return date;
}

Map<String, dynamic> encodeTrip(Trip trip) => {
  'title': trip.title,
  'start': trip.start.toIso8601String(),
  'end': trip.end.toIso8601String(),
  'stops': [
    for (final stop in trip.stops)
      {
        'name': stop.name,
        'dwellMinutes': stop.dwellMinutes,
        'placeId': stop.placeId,
        'notes': stop.notes,
        'roughCost': stop.roughCost,
        'anchor': stop.anchor?.toIso8601String(),
        'actual': stop.actual == null
            ? null
            : {
                'status': stop.actual!.status.name,
                'arrival': stop.actual!.arrival?.toIso8601String(),
                'departure': stop.actual!.departure.toIso8601String(),
              },
        'leg': stop.leg == null
            ? null
            : {'mode': stop.leg!.mode.name, 'minutes': stop.leg!.minutes},
        'opening': stop.opening == null
            ? null
            : {
                'opensAt': stop.opening!.opensAt,
                'closesAt': stop.opening!.closesAt,
                'closedWeekdays': stop.opening!.closedWeekdays.toList()..sort(),
              },
      },
  ],
};

Trip decodeTrip(Object? value) {
  final root = _object(value);
  final rawStops = root['stops'];
  if (rawStops is! List || rawStops.length > 1000) {
    throw const FormatException('Invalid stops');
  }
  final trip = Trip(
    title: root['title'] == null ? '' : _string(root['title']),
    start: _date(root['start']),
    end: _date(root['end']),
    stops: [for (final raw in rawStops) _decodeStop(_object(raw))],
  );
  try {
    const ScheduleEngine().calculate(trip);
  } on ArgumentError catch (error) {
    throw FormatException('Invalid trip: $error');
  }
  return trip;
}

Stop _decodeStop(Map<String, dynamic> row) {
  final leg = row['leg'] == null ? null : _object(row['leg']);
  final actual = row['actual'] == null ? null : _object(row['actual']);
  final opening = row['opening'] == null ? null : _object(row['opening']);
  final days = opening?['closedWeekdays'];
  if (days != null && days is! List) {
    throw const FormatException('Invalid weekdays');
  }
  final modeName = leg?['mode'];
  final mode = leg == null
      ? null
      : TravelMode.values.where((v) => v.name == modeName).firstOrNull;
  if (leg != null && mode == null) {
    throw const FormatException('Invalid travel mode');
  }
  final actualStatusName = actual?['status'];
  final actualStatus = actual == null
      ? null
      : StopStatus.values.where((v) => v.name == actualStatusName).firstOrNull;
  if (actual != null && actualStatus == null) {
    throw const FormatException('Invalid stop status');
  }
  final stopActual = actual == null
      ? null
      : StopActual(
          status: actualStatus!,
          arrival: actual['arrival'] == null ? null : _date(actual['arrival']),
          departure: _date(actual['departure']),
        );
  return Stop(
    name: _string(row['name']),
    dwellMinutes: _int(row['dwellMinutes']),
    placeId: row['placeId'] == null ? null : _string(row['placeId']),
    notes: _string(row['notes']),
    roughCost: row['roughCost'] == null ? 0 : _int(row['roughCost']),
    anchor: row['anchor'] == null ? null : _date(row['anchor']),
    actual: stopActual,
    leg: leg == null ? null : Leg(mode: mode!, minutes: _int(leg['minutes'])),
    opening: opening == null
        ? null
        : OpeningNote(
            opensAt: opening['opensAt'] == null
                ? null
                : _int(opening['opensAt']),
            closesAt: opening['closesAt'] == null
                ? null
                : _int(opening['closesAt']),
            closedWeekdays: {for (final day in days as List? ?? []) _int(day)},
          ),
  );
}
