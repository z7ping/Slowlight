/// Existing observation-tag presets, also used by user-defined record types.
/// Empty record-type values mean use the default presentation, not a new preset.
abstract final class ClassificationVisuals {
  static const List<String> icons = [
    '🏃',
    '💪',
    '🧘',
    '🧠',
    '📚',
    '✍️',
    '💡',
    '🎯',
    '💼',
    '🏠',
    '👨‍👩‍👧',
    '🎨',
    '🎵',
    '🌱',
    '🔧',
    '📊',
  ];
  static const List<String> colors = [
    '#52C41A',
    '#1890FF',
    '#FAAD14',
    '#FF6B6B',
    '#722ED1',
    '#13C2C2',
    '#EB2F96',
    '#FA8C16',
  ];

  static bool acceptsRecordIcon(String icon) => icon.isEmpty || icons.contains(icon);

  /// Keep canonical preset hex spelling; accept case-insensitive hex input.
  static String? normalizeRecordColor(String color) {
    if (color.isEmpty) return '';
    final normalized = color.toUpperCase();
    return colors.contains(normalized) ? normalized : null;
  }
}
