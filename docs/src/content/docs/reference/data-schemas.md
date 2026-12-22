---
title: Data schemas
description: The SQLite tables behind Gym Bud (Drift, schema v6) and the JSON format used for the seed catalog, backups and imports.
---

Gym Bud stores data in two places only:

- a **SQLite database** on the device, managed by Drift (`lib/data/database.dart`);
- **JSON files** that you export or import yourself (`lib/data/backup.dart`). The same format also ships the seed catalog in `assets/seed/exercises.json`: 168 exercises, each with a bundled animation in `assets/exercises/` (slug: lowercase name, accents removed, every other non-alphanumeric run turned into `-`).

## Enumerations

Enums are stored by their Dart `name`, both in the database and in JSON. The names are part of the format and are never renamed.

| Enum | Values (stored) | Shown as |
| --- | --- | --- |
| `MuscleGroup` | `peito`, `costas`, `ombros`, `biceps`, `triceps`, `quadriceps`, `posteriores`, `gluteos`, `panturrilhas`, `abdomen` | Peito, Costas, Ombros, Bíceps, Tríceps, Quadríceps, Posteriores, Glúteos, Panturrilhas, Abdômen |
| `TrackingMode` | `reps`, `time` | Repetições, Tempo |
| `Effort` | `hard`, `right`, `easy` | Muito difícil, Na medida, Muito fácil |

## Database (schema v6)

Foreign keys are enforced (`PRAGMA foreign_keys = ON`). Deletes cascade unless noted.

### Catalog

**`Equipments`**

| Column | Type | Notes |
| --- | --- | --- |
| `id` | int | Primary key |
| `name` | text | Unique |

**`Exercises`**

| Column | Type | Notes |
| --- | --- | --- |
| `id` | int | Primary key |
| `name` | text | Unique |
| `primaryMuscle` | `MuscleGroup` | Counts 1 per set |
| `secondaryMuscles` | text (JSON list of `MuscleGroup`) | Each counts 0.5 per set. Default `[]` |
| `mediaPath` | text? | Local GIF or image file, or a bundled asset written `asset:assets/exercises/<slug>.webp` |
| `trackingMode` | `TrackingMode` | Default `reps` |
| `archived` | bool | Default `false`. Deleting an exercise that has workouts archives it: it leaves lists and suggestions, its history stays. Creating an exercise with the same name brings it back. Added in v6 |

**`ExerciseEquipments`** (`exerciseId`, `equipmentId`; composite key). This is everything an exercise needs. All of it must be present for the exercise to be feasible.

### Locations

**`Gyms`**

| Column | Type | Notes |
| --- | --- | --- |
| `id` | int | Primary key |
| `name` | text | Unique |
| `latitude`, `longitude` | real? | Optional. Without them the gym can only be picked by hand |
| `radiusM` | real | Match radius. Default `100` |

**`GymEquipments`** (`gymId`, `equipmentId`; composite key). This is what the gym has.

### Training

**`Workouts`**

| Column | Type | Notes |
| --- | --- | --- |
| `id` | int | Primary key |
| `startedAt` | datetime | |
| `endedAt` | datetime? | `null` marks the single active workout |
| `gymId` | int? | Set to `null` if the gym is deleted |
| `restCustomSec` | int? | Custom rest; `null` = smart rest |
| `restEndsAt` | datetime? | End of the current rest |
| `timerEndsAt` | datetime? | End of the current time-mode set |
| `timerPausedMs` | int? | Time left on a paused time-mode set. Added in v6 |
| `currentExerciseId` | int? | The `WorkoutExercises` row in progress, which the timer belongs to; `null` = first pending. Not a foreign key. Added in v6 |
| `effort` | `Effort`? | Added in v3 |

**`WorkoutExercises`**

| Column | Type | Default |
| --- | --- | --- |
| `id`, `workoutId`, `exerciseId` | int | |
| `position` | int | Order within the session |
| `targetSets` | int | `3` |
| `mode` | `TrackingMode` | `reps` |
| `targetReps` | int | `12` |
| `targetSeconds` | int | `30` |
| `targetWeightKg` | real | `0` |
| `done` | bool | `false` |

**`WorkoutSets`**

| Column | Type | Notes |
| --- | --- | --- |
| `id`, `workoutExerciseId` | int | |
| `weightKg` | real | `0` for bodyweight |
| `reps` | int? | Reps mode |
| `durationSec` | int? | Time mode |
| `doneAt` | datetime | Used for the 7/30-day windows and fatigue decay |

### Body

**`BodyMetrics`** has `id`, `date` and the optional reals `weightKg`, `heightCm`, `bodyFatPct`, `chestCm`, `waistCm`, `hipCm`, `armCm`, `thighCm`. BMI is never stored; it is computed from weight and the latest height recorded up to that date.

## JSON format

One format serves the seed, backups and imports. Every top-level key is optional, so a file holding only `exercises` is a valid import.

```json
{
  "equipment": ["Barra Olímpica 20kg", "Anilhas até 100kg", "Banco Reto"],
  "exercises": [
    {
      "name": "Supino Reto com Barra",
      "primary": "peito",
      "secondary": ["triceps", "ombros"],
      "equipment": ["Barra Olímpica 20kg", "Anilhas até 100kg", "Banco Reto"],
      "media": "asset:assets/exercises/supino-reto-com-barra.webp",
      "mode": "reps"
    }
  ],
  "gyms": [
    {
      "name": "Academia do bairro",
      "lat": -23.5505,
      "lng": -46.6333,
      "radius": 100,
      "equipment": ["Barra Olímpica 20kg", "Anilhas até 100kg", "Banco Reto"]
    }
  ],
  "workouts": [
    {
      "startedAt": "2026-11-10T21:00:00.000Z",
      "endedAt": "2026-11-10T21:48:00.000Z",
      "gym": "Academia do bairro",
      "effort": "right",
      "exercises": [
        {
          "exercise": "Supino Reto com Barra",
          "sets": [
            { "weight": 40, "reps": 12, "at": "2026-11-10T21:04:10.000Z" },
            { "weight": 40, "reps": 10, "at": "2026-11-10T21:06:05.000Z" }
          ]
        }
      ]
    }
  ],
  "metrics": [
    { "date": "2026-11-10T00:00:00.000Z", "weightKg": 78.4, "heightCm": 178 }
  ]
}
```

| Object | Fields |
| --- | --- |
| exercise | `name`, `primary` (required); `secondary`, `equipment`, `media`, `mode`, `archived` |
| gym | `name`; `lat`, `lng`, `radius` (default 100), `equipment` |
| workout | `startedAt`; `endedAt`, `gym`, `effort`, `exercises[]` |
| workout exercise | `exercise` (exercise name), `sets[]` |
| set | `weight`; `reps` or `seconds`; `at` |
| metric | `date`; `weightKg`, `heightCm`, `bodyFatPct`, `chestCm`, `waistCm`, `hipCm`, `armCm`, `thighCm` |

References between objects use **names**, never database ids, so a file can move between devices.

### Import rules

- **Additive by default.** Nothing is deleted. Equipment, exercises and gyms are matched by name, and existing ones are left alone. If any exercise or gym differs from the file, the app then asks whether to keep yours or use the file's data; fields the file leaves out stay as they are.
- A workout is skipped if one with the same `startedAt` (to the second) exists, and a metric if one with the same `date` and the same values exists. Re-importing the same file is a no-op.
- Importing old workouts doesn't change your next targets, which come from the most recent set by date.
- **All or nothing.** The import runs in one transaction. Any error rolls back the whole file.
- Unknown equipment names are created on the fly.
- `media` is kept if it is a bundled asset (`asset:` prefix) or a file that exists on the device; otherwise it is dropped. Export writes it back unchanged.
- A workout without `endedAt`, or with one earlier than `startedAt`, is closed at `startedAt`, and a set without `at` takes the workout's `startedAt`.

The import fails with a message for:

| Error | Cause |
| --- | --- |
| `Grupo muscular inválido em "…"` | `primary` is not a `MuscleGroup` name |
| `Treino referencia exercício desconhecido: "…"` | A workout names an exercise that is neither in the file nor in the database |
| `… com valor inválido: …` | A number out of range: weight below 0, reps or seconds below 1, a metric or radius not above 0, latitude beyond ±90 or longitude beyond ±180 |
| `… sem repetições nem tempo` | A set has neither `reps` nor `seconds` |
| `Arquivo fora do formato esperado (…)` | Wrong types or missing required fields |

### Export rules

- Everything is exported **except a workout still in progress**.
- Dates are UTC ISO 8601, and the file is indented with 2 spaces.
- `archived` is written only for archived exercises.
- Sets include only the fields they have: `reps` for reps mode, `seconds` for time mode.
