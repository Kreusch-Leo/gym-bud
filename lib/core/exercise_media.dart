import 'dart:io';

import 'package:flutter/material.dart';

/// Prefixo de `mediaPath` para mídia empacotada no app (`asset:assets/exercises/x.webp`);
/// sem ele, o valor é o caminho de um arquivo copiado para a pasta do app.
const assetMediaPrefix = 'asset:';

/// O valor, se aponta para algo exibível (asset empacotado ou arquivo existente).
String? usableMedia(String? value) =>
    value != null &&
        (value.startsWith(assetMediaPrefix) || File(value).existsSync())
    ? value
    : null;

/// Imagem/animação de um exercício: asset empacotado, arquivo ou, sem mídia, um ícone.
class ExerciseMedia extends StatelessWidget {
  const ExerciseMedia(this.mediaPath, {super.key, this.fit = BoxFit.contain});

  final String? mediaPath;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final media = usableMedia(mediaPath);
    Widget placeholder(BuildContext context, Object _, StackTrace? _) =>
        const _Placeholder();
    if (media == null) return const _Placeholder();
    if (media.startsWith(assetMediaPrefix)) {
      return Image.asset(
        media.substring(assetMediaPrefix.length),
        fit: fit,
        errorBuilder: placeholder,
      );
    }
    return Image.file(File(media), fit: fit, errorBuilder: placeholder);
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder();

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Icon(
        Icons.fitness_center,
        size: 96,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}
