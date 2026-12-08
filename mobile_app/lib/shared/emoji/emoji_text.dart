import 'package:flutter/widgets.dart';

// One emoji "character" (grapheme cluster) may combine pictographs, ZWJ,
// variation selectors, skin tones, flags (regional indicators), keycaps and
// subdivision-flag tags. Anything else in the cluster means it is text.
final RegExp _emojiCluster = RegExp(
  r'^(?:[#*0-9]️?⃣|[\p{Extended_Pictographic}\p{Regional_Indicator}‍️\u{1F3FB}-\u{1F3FF}\u{E0020}-\u{E007F}])+$',
  unicode: true,
);
final RegExp _hasPictograph = RegExp(
  r'[\p{Extended_Pictographic}\p{Regional_Indicator}⃣]',
  unicode: true,
);

bool isEmojiCluster(String cluster) =>
    _emojiCluster.hasMatch(cluster) && _hasPictograph.hasMatch(cluster);

/// The emoji of a message made of nothing but 1..[max] emoji (spaces allowed),
/// which messengers show large and animated instead of in a text bubble;
/// null for any other text.
List<String>? jumboEmojiClusters(String text, {int max = 3}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.length > 64) return null;
  final result = <String>[];
  for (final cluster in trimmed.characters) {
    if (cluster.trim().isEmpty) continue;
    if (!isEmojiCluster(cluster)) return null;
    result.add(cluster);
    if (result.length > max) return null;
  }
  return result.isEmpty ? null : result;
}

/// Noto's file name for an emoji: its code points in lowercase hex joined by
/// "_", without the U+FE0F presentation selector ("❤️" → "2764").
String notoEmojiCode(String emoji) => emoji.runes
    .where((rune) => rune != 0xFE0F)
    .map((rune) => rune.toRadixString(16))
    .join('_');
