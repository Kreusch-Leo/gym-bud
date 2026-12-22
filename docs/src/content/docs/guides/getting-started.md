---
title: Getting started
description: Build Gym Bud from source, install it on a phone, and set up your first gym so the planner knows what equipment you have.
---

Gym Bud is a Flutter app with no backend. You build it yourself, install it, and everything it knows lives in a SQLite database on the device.

:::note[Interface language]
The app's interface is in Brazilian Portuguese. This site is in English and quotes the on-screen labels as they appear in the app, for example **Hoje** (Today) or **Treino sugerido** (Suggested workout).
:::

## Requirements

| What | Version / note |
| --- | --- |
| Flutter SDK | Dart `^3.13.7` (see `pubspec.yaml`) |
| Targets in the repo | Android, iOS, Linux |
| Android permissions | Location (fine/coarse), notifications, exact alarms, boot completed |

## Build and run

```sh
git clone https://github.com/Kreusch-Leo/gym-bud.git
cd gym-bud
flutter pub get
dart run build_runner build   # generates lib/data/database.g.dart (Drift)
flutter run
```

### Android release builds

`build_android.sh` handles the whole Android pipeline: `pub get`, Drift code generation, then `flutter build`.

```sh
./build_android.sh                 # release APK (default)
./build_android.sh appbundle       # AAB for the Play Store
./build_android.sh apk --debug     # any extra args go to `flutter build`
```

The script uses `flutter` from your `PATH`. If it isn't there, it falls back to the SDK named by `flutter.sdk` in `android/local.properties`.

## First launch

On the very first launch the app creates its database and loads `assets/seed/exercises.json`. That gives you **168 exercises**, each with a bundled animation, across the ten muscle groups and **48 equipment items**, from "Barra Olímpica 20kg" and "Halteres até 30kg" down to "Elásticos". The seed runs through the same importer used for backups, on first launch and, additively, when an update ships a larger catalog: your own exercises and edits are never overwritten.

Bottom navigation tabs:

| Tab | What it is |
| --- | --- |
| **Hoje** | Today's suggested workout, volume balance, location, backup menu |
| **Exercícios** | Exercise catalog: search, filter by group, edit |
| **Histórico** | Calendar, weekly summary, past workouts |
| **Corpo** | Body measurements and charts |
| **Locais** | Gyms and the equipment each one has |

## Set up your gym

The planner only suggests exercises that the current location can support, so this step matters.

1. Open **Locais** and add a gym. Give it a name.
2. Tap **Usar minha localização atual** while you're at the gym to store its coordinates. You can also type latitude and longitude in by hand.
3. Adjust the tolerance radius if needed (default **100 m**).
4. Tick the equipment that gym has. If an item is missing from the list, add it there.

Next time the app opens near that gym, the GPS fix is matched to it automatically. If no saved gym is in range, or location is unavailable, choose a gym by hand on **Hoje**. You can also choose **Sem equipamentos**, which plans a bodyweight-only session.

## Bring your data

If you have a backup from another device, use the menu on **Hoje** and pick **Importar JSON**. Import never deletes anything. Exercises and gyms you already have (matched by name) are left alone; if the file's version differs, the app asks whether to use it. The format is documented in [Data schemas](/gym-bud/reference/data-schemas/).

## Next

- [Workout planning](/gym-bud/guides/workout-planning/): how today's session is chosen.
- [Tracking and metrics](/gym-bud/guides/tracking-and-metrics/): running a session and logging your body.
