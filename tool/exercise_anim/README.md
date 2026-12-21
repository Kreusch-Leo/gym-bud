# Animações de exercícios

Gera um loop curto (WebP animado, 320×320, 20 fps) de um boneco de perfil para cada
exercício de `poses.json`, em `assets/exercises/<slug>.webp`, e uma folha de revisão em
`out/contact.png` (quadro do meio de cada um renderizado na execução). O destaque do músculo vem
do `primary` de `reference/exercicios/pesquisa.json` (ou `"highlight"` na pose).

## Rodar

```sh
python3 -m venv tool/exercise_anim/.venv
tool/exercise_anim/.venv/bin/pip install Pillow
tool/exercise_anim/.venv/bin/python tool/exercise_anim/render.py            # todos
tool/exercise_anim/.venv/bin/python tool/exercise_anim/render.py --only "Barra Fixa"
tool/exercise_anim/.venv/bin/python tool/exercise_anim/render.py --group costas   # lote por grupo (pesquisa.json)
tool/exercise_anim/.venv/bin/python tool/exercise_anim/render.py --new --group costas   # só os "novo": true
```

Avisos `não alcança o alvo` indicam membro esticado: ajuste a pose.

## Convenções

- Metros, y para cima, chão em y=0. Em pé o boneco olha para +x.
- Ângulos em graus: `0` = para baixo, `90` = para frente (+x), `180` = para cima, `270` = para trás.
- `hip`: posição da raiz (quadril). `torso`: ângulo absoluto quadril→ombro
  (180 em pé, <180 inclinado à frente, 90 de bruços com cabeça em +x, 270 de costas com cabeça em −x).
- Fixar uma articulação e resolver o resto (mãos/pés se fixam com `target`, abaixo):
  - `"shoulder": [x, y]` + `"torso"` — ombro fixo (ex.: ombro no banco), quadril calculado;
  - `"shoulder"` + `"hip"` — ombro fixo, tronco aponta do quadril para ele (elevação pélvica, ponte);
  - `"line_from": [x, y]` (tornozelo) + `"shoulder"` — corpo reto do tornozelo ao ombro (prancha, flexão).
- `"view": "front"`: vista de frente para movimentos laterais (elevação lateral, polichinelo, abdutora);
  o lado afastado é o espelho do próximo (ângulos positivos = para fora). `"torso_scale"` encurta o
  tronco (ex.: quatro apoios visto de trás).
  Em vista de frente, glúteo destaca a faixa do quadril; para abdução use `"scale"` na coxa
  (encurtamento) e ângulos grandes para o joelho sair claramente para o lado.
- `head`: relativo ao tronco (positivo = queixo para cima).
- Membros `arm`, `leg` (e `arm_far`, `leg_far`; se omitidos copiam o lado próximo, levemente deslocados):
  - `{"angles": [a1, a2]}` — ombro/quadril relativo ao tronco (0 = ao longo do tronco, 90 = à frente) e
    flexão do cotovelo/joelho (≥ 0).
  - `{"target": <ponto>, "offset": [dx, dy]}` — IK de 2 ossos; mão (pegada) ou tornozelo vai ao alvo.
    `"flip": true` usa a outra dobra (ex.: mãos na barra atrás do pescoço). `"scale": [s1, s2]` encurta
    os ossos para simular escorço (cotovelos abertos no supino).
  - Perna: `"foot"` = ângulo absoluto do pé (padrão: apoiado no chão com alvo, ou 65° da canela). Na ponta
    dos pés (flexão/prancha) use ~336 com o tornozelo a ~0,155 m.
- `<ponto>`: `[x, y]`, junta (`shoulder`, `hip`, `neck`, `head`, `hand`, `elbow`, `knee`, `ankle`, `toe`,
  com `_far`) — offset no referencial do tronco `[frente, cima]` — ou id de prop (offset no mundo).

## Adicionar um exercício

```json
"Nome Exato do Exercício": {
  "duration": 2.0,               // ciclo em s (1,6–2,4); "hold": fração de pausa em cada extremo (0.1)
  "zoom": 1.0,                   // opcional: aumenta a escala máxima (cenas compactas)
  "highlight": "peito",          // peito, costas, lombar, abdomen, gluteos, quadriceps, posteriores,
                                 // panturrilha, biceps, triceps, ombros, antebraco
  "props": [ {"id": "floor", "type": "floor"}, ... ],
  "base": { ...valores comuns a todos os keyframes... },
  "keyframes": [ {início}, {"t": 0.5, ...opcional...}, {fim} ]
}
```

O loop vai do primeiro ao último keyframe e volta, com ease-in-out e pausa nos extremos. Números
(inclusive posições de props em `"props": {"id": [x, y]}`) são interpolados; membros são substituídos
por inteiro em cada keyframe (alvo × ângulos entre keyframes é convertido em ângulos, sem salto).
Movimento alternado (rosca alternada, dead bug): 3 keyframes — lado próximo, neutro, lado afastado.

**Ciclo contínuo** (cardio: pedalar, correr, remo): `"cycle": true` percorre os keyframes em
velocidade constante, sem pausa nem volta; repita o primeiro keyframe no fim para fechar o loop.
Alongamento/mobilidade: 2 keyframes (entrada → posição) com `"duration"` ~4 e `"hold"` ~0.3.

**Isométrico** (Prancha, Cadeira na Parede): um único keyframe → respiração leve (`"breath"`, graus,
padrão 0.9) e pulso no destaque do músculo.

`"far_arm_front": true` desenha o braço afastado por cima de tudo (mão que puxa o braço cruzado).

Ordem de desenho: fundo → props `far` → membros afastados → tronco → membros próximos → props
`near` → cabeça (nunca coberta). A barra desenha a anilha afastada atrás do corpo e a próxima (aro)
na frente. `"layer"`: `back` (padrão de bancos/máquinas), `far`, `near` (padrão de halter, kettlebell,
pegada, elástico, rolo). `"pair": true` duplica o prop no lado afastado (um halter por mão).

| type | campos |
|---|---|
| `floor` | `y` |
| `pad` (banco, assento, encosto, apoio) | `points` (polilinha; aceita pontos de referência), `thickness`, `legs` (x dos pés) |
| `rod` (coluna, trilho, parede, alavanca) | `points`, `thickness` |
| `roller` (rolo da extensora/flexora, apoio de ombro) | `at`, `r`; `"frame": "shin"` → offset `[frente, ao longo]` da canela |
| `barbell` / `dumbbell` | `at`, `offset`, `r` (raio da anilha) |
| `kettlebell` | `at` (pegada) |
| `grip` (puxador de cabo) | `at` |
| `pulley` | `at` (roldana), `to` (ponto do cabo), `mount` |
| `pullup_bar` (seção da barra + trave em L) | `at`, `mount` (`[dx, dy]`: braço horizontal, depois vertical) |
| `parallel_bars` | `at` |
| `band` (elástico) | `at`, `to` |
| `ball` (bola medicinal, roda) | `at`, `r` |
| `loop` (mini band nas coxas, perfil) | `at`, `r`; de frente use `band` de `knee` a `knee_far` |
| `rope` (corda de pular, em arco) | `at` (ponta, anime com o ciclo), `from`/`to` (padrão `hand`/`hand_far`), `bulge` |
| `point` (âncora invisível: ponta da corda, fixação animada) | `at` |
| `platform` (leg press) | `at`, `angle`, `len`, `rails` (`[[ângulo, comprimento]]`) |

Para mão/pé acompanharem um equipamento, anime o prop (`"props": {"bar": [x, y]}`) e use
`"target": "bar"` no membro; para o equipamento acompanhar a mão, use `"at": "hand"` no prop.

Fluxo: edite a pose, rode com `--only`, olhe `out/contact.png` (ou abra o .webp) e repita.
