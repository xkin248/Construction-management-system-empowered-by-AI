import '../services/app_settings.dart';

/// Worker specialty vocabulary.
///
/// Mirrors the backend `app/specialties.py`: ten real trades plus the explicit
/// `none` option that every account is allowed to pick. The backend collapses a
/// list that mixes `none` with real trades into `["none"]`, so the pickers apply
/// the same rule on the client through [toggle].
class Specialties {
  /// Explicit "no specialty" value accepted by the backend.
  static const none = 'none';

  /// The ten real trades.
  static const trades = <String>[
    'electrical', 'plumbing', 'welding', 'carpentry', 'masonry',
    'painting', 'tiling', 'scaffolding', 'roofing', 'equipment',
  ];

  /// Every selectable value, `none` included. Use this list for pickers.
  static const all = <String>[...trades, none];

  static const _en = <String, String>{
    'electrical': 'Electrical',
    'plumbing': 'Plumbing',
    'welding': 'Welding',
    'carpentry': 'Carpentry',
    'masonry': 'Masonry',
    'painting': 'Painting',
    'tiling': 'Tiling',
    'scaffolding': 'Scaffolding',
    'roofing': 'Roofing',
    'equipment': 'Equipment',
    'none': 'None',
  };

  static const _zh = <String, String>{
    'electrical': '电工',
    'plumbing': '水喉',
    'welding': '焊接',
    'carpentry': '木工',
    'masonry': '砌筑',
    'painting': '油漆',
    'tiling': '瓷砖',
    'scaffolding': '脚手架',
    'roofing': '屋面',
    'equipment': '机械操作',
    'none': '无',
  };

  static const _ms = <String, String>{
    'electrical': 'Elektrik',
    'plumbing': 'Paip',
    'welding': 'Kimpalan',
    'carpentry': 'Pertukangan kayu',
    'masonry': 'Kerja bata',
    'painting': 'Cat',
    'tiling': 'Jubin',
    'scaffolding': 'Perancah',
    'roofing': 'Bumbung',
    'equipment': 'Peralatan',
    'none': 'Tiada',
  };

  /// English label (kept for lists and exports that are English only).
  static String label(String value) => _en[value] ?? value;

  /// Label localised to the current app language (EN / 中文 / BM).
  static String tr(String value) => AppSettings.t(
        _en[value] ?? value,
        _zh[value] ?? value,
        _ms[value] ?? value,
      );

  /// Applies one chip tap to [current].
  ///
  /// Picking `none` clears every real trade, picking a real trade clears `none`,
  /// so the selection always stays valid for the backend normaliser.
  static void toggle(Set<String> current, String value, bool selected) {
    if (!selected) {
      current.remove(value);
      return;
    }
    if (value == none) {
      current
        ..clear()
        ..add(none);
    } else {
      current
        ..remove(none)
        ..add(value);
    }
  }
}
