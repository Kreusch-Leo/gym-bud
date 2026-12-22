---
title: Architecture
description: How Gym Bud is put together. Flutter UI, Riverpod state, a Drift/SQLite store, and a pure-Dart planner running in an isolate.
---

Gym Bud is about 5,200 lines of Dart (excluding generated code) in a single Flutter package. There is no server, no account system and no network code. Everything runs on the device.

## Stack

| Layer | Package | Role |
| --- | --- | --- |
| UI | Flutter (dark theme) | Five tabs plus the workout flow |
| State | `flutter_riverpod` 3 | Stream/Future providers and one `Notifier` for location |
| Storage | `drift` 2 + SQLite | Typed tables, reactive queries, versioned migrations |
| Charts | `fl_chart` | Body metric line charts |
| Location | `geolocator` | Foreground GPS fix, matched to saved gyms |
| Notifications | `flutter_local_notifications` + `timezone` | Rest-end alert and an ongoing-session notification |
| Files | `file_picker` | Exercise media, JSON import/export |
| Formatting | `intl` | pt-BR dates and numbers |

## Data flow

```mermaid
flowchart LR
  subgraph Device
    GPS[(GPS)] --> LOC[LocationController<br/>locating · gps · manual · unknown]
    DB[(SQLite<br/>Drift schema v6)] --> REPO[Repositories<br/>Catalog · Gym · Workout · Metrics]
    REPO -->|watch streams| PROV[Riverpod providers]
    LOC --> SUG[suggestionProvider]
    PROV -->|catalog · gyms · last 30 days| SUG
    SUG -->|Isolate.run| PLAN[[planner.dart<br/>STRIPS + beam search]]
    PLAN -->|Suggestion| SUG
    SUG --> UI[Hoje tab]
    PROV --> UI2[Exercícios · Histórico · Corpo · Locais]
    UI -->|start / log set / finish| REPO
    REPO -->|restEndsAt| NOTIF[Local notifications]
    JSON[/backup.json/] <-->|import adds · export all| DB
  end
```

## Layout of `lib/`

| Path | Contents |
| --- | --- |
| `main.dart`, `app.dart` | Bootstrap, notification setup, tab shell, app-resume handling |
| `core/` | Enums (`MuscleGroup`, `TrackingMode`, `Effort`), formatting, the equipment checklist widget |
| `data/database.dart` | Drift tables and migrations |
| `data/repositories.dart` | All reads and writes, plus the rest, duration and kcal estimators |
| `data/backup.dart` | The single JSON format: seed, backup, import |
| `planner/planner.dart` | The planner. Pure Dart with no Flutter imports, so it can run in an isolate and be unit-tested in isolation |
| `providers.dart` | Riverpod wiring |
| `services/` | GPS and notifications |
| `features/` | One folder per screen: `today`, `exercises`, `history`, `metrics`, `gyms`, `workout` |

## State management

Riverpod providers mirror the database:

- **Repositories** (`catalogProvider`, `gymRepoProvider`, `workoutRepoProvider`, `metricsRepoProvider`) wrap the one `AppDatabase`.
- **`StreamProvider`s** watch Drift queries: equipment, exercises, gyms, the active workout, history and metrics. A write anywhere updates every screen that watches it, with no manual refresh.
- **`latestBodyProvider`** finds the most recent weight and height, each taken from the last measurement that recorded it. The completion screen and kcal estimates read from it.
- **`LocationController`** (a `Notifier`) runs GPS detection on start. A manual choice made while it is still searching wins.
- **`suggestionProvider`** (a `FutureProvider`) watches location, the catalog, gyms and a 30-day window of workouts, then calls `Isolate.run(() => plan(input))`. Only plain data crosses into the isolate, never `ref`.

When the app returns to the foreground, `app.dart` re-runs GPS detection (unless the location was picked by hand) and invalidates the suggestion. Time has passed, so fatigue has decayed, and you may be somewhere else.

## The planner

The planner turns history into a session. The full explanation is in [Workout planning](/gym-bud/guides/workout-planning/). In brief:

```text
state     = (volume[g], fatigue[g]) for 10 groups + partial plan
actions   = exercises; effect: +3 sets (primary) / +1.5 (each secondary)
pre       = fatigue[primary] < 4  ∧  not already planned  ∧  ≤ 3 groups
distance  = Σ_g ( max(0, target_g − volume_g) / target_g )²
search    = beam search, width 12, depth 5, order-insensitive dedup
adapt     = ideal → substituteExercises → switchGroups (+0.05/group) → none
```

The search is deterministic: ties are broken by exercise ids. So `test/planner_test.dart` can assert exact plans.

## Crash-proof workout state

The active workout is an ordinary row in `Workouts` with `endedAt = null`. At most one exists at a time. No state lives only in memory:

- logging a set inserts a `WorkoutSets` row and writes `restEndsAt` in the same transaction;
- time-mode exercises write `timerEndsAt`, or `timerPausedMs` while paused;
- `currentExerciseId` records which exercise is in progress, so a timer always logs its set on the right one;
- the UI computes "time left" as `endsAt − now` on every tick.

Kill the app mid-rest and reopen it, and the countdown resumes at the right second. A local notification is scheduled for the same instant.

## Migrations

`schemaVersion` is **6**. Drift's `MigrationStrategy` upgrades in place:

| From | Change |
| --- | --- |
| v1 → v2 | Tracking modes: `trackingMode` on exercises; `mode`, `targetReps`, `targetSeconds`, `targetWeightKg` on workout exercises. `Workouts` is rebuilt (fixed rest columns replaced by `restCustomSec` and `timerEndsAt`), and `WorkoutSets` gains `durationSec`, with `reps` becoming optional |
| v2 → v3 | `effort` column on `Workouts` |
| v3 → v4 | No schema change. The seed catalog is applied additively in one transaction: new exercises and equipment are added by name, existing exercises only get the bundled animation when their `mediaPath` is empty. Muscle groups and mode of existing exercises are left alone |
| v4 → v5 | No schema change. Same additive seed step, bringing the catalog from 96 to 168 exercises and from 28 to 48 equipment items. A database coming from v3 or older runs the step once |
| v5 → v6 | `archived` on `Exercises`; `timerPausedMs` and `currentExerciseId` on `Workouts` |

`PRAGMA foreign_keys = ON` runs on every open, so deleting a workout cascades to its links and sets. An exercise with workouts is archived instead of deleted, which keeps its history.

## Tests

| File | Covers |
| --- | --- |
| `test/planner_test.dart` | Empty history, equipment feasibility, fatigue exclusion, balance goal, every adaptation strategy |
| `test/data_test.dart` | Seed, tracking modes and rest, smart rest, v1, v2 and v3 migrations, seed assets on disk, backup round-trip (bundled media included) and rejection, BMI, estimates, restart and effort |
| `test/active_workout_screen_test.dart` | Step-by-step session UI, rest and timers |
| `test/workout_flow_test.dart` | Overview → session → completion → history |
| `test/regression_data_test.dart` | Exercise in progress and pause, reopening a done exercise, archiving, backup restore and validation, v5 migration |
| `test/regression_screen_test.dart` | Timer after reopening or removing an exercise, pause, workout ending with a sheet or dialog open, delete confirmations |

Run them with `flutter test`.
