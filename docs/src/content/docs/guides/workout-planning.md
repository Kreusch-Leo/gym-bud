---
title: Workout planning
description: How Gym Bud picks today's muscle groups and exercises from your history, fatigue, and the equipment at your current location.
---

There is no saved program in Gym Bud. Every time something changes, the **Hoje** tab recomputes the **Treino sugerido** (suggested workout) from scratch:

- a workout is logged or deleted;
- the exercise catalog is edited;
- the location changes;
- the app comes back to the foreground.

Because the starting point is always your real history, missed days and off-plan sessions are absorbed automatically. There is nothing to "get back on track" with.

## The inputs

| Input | Source |
| --- | --- |
| Exercise catalog | Each exercise's primary group, secondary groups, and the full set of equipment it needs |
| History | Every set logged in the last **30 days**, including the workout in progress |
| Available equipment | The equipment list of the current gym (GPS-matched or picked by hand). **Sem equipamentos** means an empty set |
| Weekly targets | A fixed target of sets per muscle group (below) |

### Weekly set targets

| Group | Label in app | Sets / week |
| --- | --- | ---: |
| `peito` | Peito (chest) | 10 |
| `costas` | Costas (back) | 10 |
| `quadriceps` | Quadríceps | 10 |
| `ombros` | Ombros (shoulders) | 8 |
| `posteriores` | Posteriores (hamstrings) | 8 |
| `gluteos` | Glúteos | 8 |
| `biceps` | Bíceps | 6 |
| `triceps` | Tríceps | 6 |
| `panturrilhas` | Panturrilhas (calves) | 6 |
| `abdomen` | Abdômen | 6 |

## Volume and fatigue

Every logged set counts **1** toward its exercise's primary group and **0.5** toward each secondary group. From the last 30 days the planner derives two numbers per group.

**Volume** blends the current week with the monthly average, so an old imbalance still nudges the plan:

```text
volume = 0.7 × sets(last 7 days) + 0.3 × sets(last 30 days) × 7/30
deficit = max(0, target − volume) / target        # 0 = on target, 1 = nothing done
```

**Fatigue** is the same sets with exponential decay and a **24-hour half-life**. A group whose fatigue is at or above **4** effective sets counts as not recovered, and no exercise for it can be added.

## The search

The planner is a small STRIPS-style planner written in pure Dart. It runs in a background isolate (`Isolate.run`) so the UI never stalls.

- **State:** volume and fatigue per group, plus the partial session plan.
- **Actions:** exercises. Applying one adds `3 sets` of volume and fatigue to its groups.
- **Preconditions:**
  - the group isn't fatigued;
  - the exercise isn't already in the plan;
  - the session stays at **3 muscle groups** or fewer.
- **Goal distance:** the sum of squared deficits across all ten groups. Squaring makes one badly neglected group weigh more than several slightly behind.

A **beam search** of width **12** builds the session one exercise at a time, up to **5 exercises × 3 sets**. Plans with the same exercises in a different order are merged, and ties are broken deterministically, so the same inputs always produce the same suggestion.

## Adapting to the equipment

The planner first searches with no equipment restriction to find the *ideal* session. Then it checks which exercises the current gym can actually support: an exercise is feasible only if the gym has **every** item it lists.

| Strategy | When | What you see |
| --- | --- | --- |
| `ideal` | Every exercise in the ideal plan is feasible here | "Os grupos mais atrasados e descansados da semana." |
| `substituteExercises` | Keeping the ideal groups with feasible exercises is at least as good as switching groups | "Faltam equipamentos aqui para o plano ideal: os grupos do dia foram mantidos e os exercícios incompatíveis, substituídos." |
| `switchGroups` | Switching to other groups balances the week better, even after a penalty of **0.05** per changed group | "O ideal para hoje seria …, mas não há equipamento suficiente aqui. Trocar os grupos do dia preserva melhor o equilíbrio." |
| `none` | Nothing is feasible: everything is fatigued, or no exercise fits this location | "Nenhum exercício viável agora: … Descanse ou escolha outro local." |

The penalty is small on purpose. For scale, one 3-set exercise for a group with nothing done reduces the distance by about 0.5. So the planner swaps groups only when the swap actually helps.

The final list is grouped by muscle group, in the order the groups entered the plan.

## Focus by group

Below **TREINO DO DIA**, **Foco por grupo** offers ready routines for one area at a time: **Peito**, **Costas**, **Pernas** (quadriceps, hamstrings, glutes, calves), **Ombros**, **Braços** (biceps, triceps) and **Abdômen**. Each area has three levels: **Iniciante** (4 exercises), **Intermediário** (6) and **Avançado** (8).

Routines use the same feasibility rule as the planner, so they only list exercises the current location supports. They are deterministic: compound lifts (with secondary groups) come first, multi-group areas alternate their groups, and repeated combinations of secondary groups and equipment are avoided. Each level extends the one before it. If the location has too few exercises, the card shows how many fit ("só 2 de 4 viáveis aqui") and the larger levels are hidden.

The builder is `lib/planner/routines.dart`, covered by `test/routines_test.dart`.

## Volume balance on screen

Below the routines, **Equilíbrio de volume** shows one bar per group, filled to `1 − deficit`, so a full bar means the group is on target for the week. Groups whose fatigue has reached the limit are flagged as still recovering.

## Making the suggestions better

- **Model the gym honestly.** Equipment is granular ("Halteres até 10kg" vs "Halteres até 30kg", "Leg Press 45" vs "Leg Press 90") so the plan only shows what you can really load.
- **Tag secondary groups.** In the exercise editor, secondary groups count at half weight. Without them, compound lifts under-report their volume.
- **Log what you actually did.** The plan is only as good as the history behind it. Exercises with no sets are dropped when you finish a workout.

The full implementation is in `lib/planner/planner.dart`, covered by `test/planner_test.dart`.
