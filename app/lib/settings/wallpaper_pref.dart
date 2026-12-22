/// One home-page wallpaper. The image file lives in app support, not a cache.
class WallpaperPref {
  const WallpaperPref({
    this.file = '',
    this.opacity = .28,
    this.blur = 6,
  });

  final String file;
  final double opacity;
  final double blur;

  bool get enabled => file.isNotEmpty;

  WallpaperPref copyWith({String? file, double? opacity, double? blur}) =>
      WallpaperPref(
        file: file ?? this.file,
        opacity: opacity ?? this.opacity,
        blur: blur ?? this.blur,
      );

  Map<String, Object?> toJson() => {
    'file': file,
    'opacity': opacity,
    'blur': blur,
  };

  static WallpaperPref fromJson(Object? value) {
    if (value is! Map) return const WallpaperPref();
    final opacity = value['opacity'];
    final blur = value['blur'];
    return WallpaperPref(
      file: value['file'] is String ? value['file'] as String : '',
      opacity: opacity is num ? opacity.toDouble().clamp(0.08, .72) : .28,
      blur: blur is num ? blur.toDouble().clamp(0, 24) : 6,
    );
  }
}

const wallpaperSlots = ['records', 'assistant', 'knowledge'];
