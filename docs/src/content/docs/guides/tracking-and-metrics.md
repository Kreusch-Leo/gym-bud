---
title: Tracking and metrics
description: Running a workout in Gym Bud, step by step, with smart rest and crash-proof timers, then reviewing history and body measurements.
---

## Before you start: the overview

Opening the day's workout or a routine shows an overview: the name (the routine, or the muscle groups), **≈ 42 min** and **5 exercícios**, then the exercise list with each animation as a thumbnail. The buttons reflect the session's state:

| Button | State |
| --- | --- |
| **Iniciar** | No workout in progress |
| **Continuar** · N% concluído | A workout is in progress. N is the share of planned sets already done |
| **Reiniciar** | Start the active workout over: same exercises and targets, sets cleared, clock back to zero, back to **Prepare-se** |

**Editar** turns on edit mode, before starting or with the workout in progress: drag the handle to reorder, **⇄** swaps an exercise for another of the same main group that fits the current location, and the bin removes it. An exercise that already has sets can't be swapped (remove it instead).

The estimate counts each exercise's target sets × (work + rest). Work is the target time in time mode, or **3 s per rep** in reps mode. Rest uses the smart-rest rule below, or your custom rest if you set one.

## During the session

The active workout runs **one step at a time**. Each step is either an exercise or a rest.

### Prepare-se

Starting or restarting a workout with exercises opens a **15 s** countdown before the first set: **PREPARE-SE!**, the exercise, its first set and target, and a circular timer. **Começar agora** skips it. It is the same persisted rest as between sets, so it survives the app going to the background and notifies you when it ends; a time-mode exercise starts counting by itself. A free workout (no exercises) starts without it.

### Exercise step

- The header reads **Série 2 de 3** (set 2 of 3). Sets past the target show as **Série extra**.
- Each exercise has a tracking mode: **Repetições** (reps) or **Tempo** (time). You can switch it during the workout.
  - In reps mode you log reps and load.
  - In time mode a countdown runs for the target seconds.
- Adjust the target with steppers: sets, reps, load in **2.5 kg** steps, time in **5 s** steps.
- Targets start from **the last set you logged for that exercise**. With no history they start at 3 × 12 reps (or 30 s) at 0 kg.
- Tap **Concluir série** to log the set and start the rest.

### Rest step

The rest screen counts down and previews what comes next (**PRÓXIMO 2/5** plus the exercise name). **+20s** adds time and **Pular** skips the rest.

**Smart rest** (*Descanso inteligente*) chooses the length:

| Mode | Rest |
| --- | ---: |
| Time | 30 s |
| Reps, bodyweight (0 kg) | 45 s |
| Reps, with load | 75 s |
| …moving on to a different exercise | +30 s |

Prefer a fixed rest? Use **Editar descanso** in the workout menu and switch to **Personalizado**. The change applies from the next rest on.

### Timers that survive anything

Rest and time-mode timers are not in-memory countdowns. When one starts, its **end time is written to the database** (`restEndsAt`, `timerEndsAt` on the workout row), and the screen derives the remaining time from it. A paused timer stores the time left, so it stays paused. Backgrounding the app, a process kill or a reboot all leave the timer correct when you come back.

Two local notifications cover the time away from the screen:

- **Descanso encerrado** fires when the rest ends;
- on Android, a persistent **Treino em andamento** notification shows while a session is active.

### Finishing

From the workout menu:

- **Finalizar treino** saves the session. Exercises with no logged sets are removed, and a workout with no sets at all is discarded rather than saved.
- **Descartar treino** throws the session away.

## Completion screen

A finished workout gets **Boa! Treino concluído!**, with confetti and three stats:

| Stat | How it's computed |
| --- | --- |
| Exercícios | Exercises with at least one set |
| Tempo | Wall-clock duration of the session |
| Calorias (est.) | MET 5 × body weight (kg) × hours. Uses your latest weight, or 70 kg if none is recorded. An approximation, not a measurement |

Two optional prompts follow:

- **Como foi o treino?** records perceived effort: **Muito difícil**, **Na medida** or **Muito fácil**. It is stored with the workout (schema v3).
- **Seu peso agora** records today's weight. A BMI gauge from 15 to 40 updates live as you type, using your latest height and the WHO bands.

**Próximo** takes you to the history with the new workout marked **Treino salvo**. **Concluir** returns to **Hoje**.

## History

**Histórico** has three parts:

- a **monthly calendar** marking training days;
- a **Resumo semanal** (weekly summary) for each Sunday–Saturday week: number of workouts, total duration and ≈ kcal;
- the workout list, with the groups trained and each exercise's sets. Each workout shows its total sets and **volume** (Σ weight × reps, in kg).

Deleting a workout removes its sets from history, and the planner recomputes right away.

## Body metrics

**Corpo** (*Evolução corporal*) stores dated measurements. Every field is optional:

| Field | Unit |
| --- | --- |
| Peso (weight) | kg |
| Altura (height) | cm |
| % Gordura (body fat) | % |
| Peito, Cintura, Quadril (chest, waist, hip) | cm |
| Braço, Coxa (arm, thigh) | cm |

Pick a series with the chips (**Peso, IMC, % Gordura, Peito, Cintura, Quadril, Braço, Coxa**) to see it as a line chart.

**IMC** (BMI) is derived, not entered. For each date it uses the most recent height recorded up to that date, so changing your height later doesn't rewrite past BMI.

| BMI | Category |
| --- | --- |
| < 18.5 | abaixo do peso (underweight) |
| 18.5 – 24.9 | peso normal (normal) |
| 25 – 29.9 | sobrepeso (overweight) |
| ≥ 30 | obesidade (obesity) |

## Your data, your file

Everything above lives in one local SQLite database. **Exportar backup (JSON)** on **Hoje** writes all of it, except a workout still in progress, to a single file you can keep or move to another device. See [Data schemas](/gym-bud/reference/data-schemas/) for the format.
