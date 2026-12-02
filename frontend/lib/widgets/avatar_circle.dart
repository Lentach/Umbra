import 'package:flutter/material.dart';
import '../theme/rpg_theme.dart';
import '../models/profile_photo.dart';
import '../services/profile/profile_photo_cache.dart';

/// A round avatar: the decrypted E2E photo [avatar] names (decision 138),
/// else initials — also while this device does not hold the file.
class AvatarCircle extends StatelessWidget {
  final String displayName;
  final double radius;
  final ProfilePhotoRef? avatar;

  const AvatarCircle({
    super.key,
    required this.displayName,
    this.radius = 22,
    this.avatar,
  });

  @override
  Widget build(BuildContext context) {
    final letter = displayName.isNotEmpty
        ? displayName[0].toUpperCase()
        : '?';
    final isDark = RpgTheme.isDark(context);
    final gradientColors = isDark
        ? [
            Theme.of(context).colorScheme.secondary,
            Theme.of(context).colorScheme.primary,
          ]
        : [
            Theme.of(context).colorScheme.primary,
            Theme.of(context).colorScheme.secondary,
          ];
    // The letter sits on a primary->secondary gradient, so white is not a
    // given: on the light themes those fills are pale. Ask the same helper the
    // button/FAB foregrounds use, against the gradient's midpoint.
    final letterColor = RpgTheme.readableOn(
      Color.lerp(gradientColors[0], gradientColors[1], 0.5)!,
    );

    Widget initials() => _initialsCircle(
      gradientColors: gradientColors,
      letter: letter,
      letterColor: letterColor,
    );
    final ref = avatar;
    if (ref == null) return initials();
    return ListenableBuilder(
      listenable: ProfilePhotoCache.shared,
      builder: (context, _) {
        final bytes = ProfilePhotoCache.shared.bytesFor(ref);
        if (bytes == null) return initials();
        final size = radius * 2;
        return SizedBox(
          width: size,
          height: size,
          child: ClipOval(
            child: Image.memory(
              bytes,
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) => initials(),
            ),
          ),
        );
      },
    );
  }

  Widget _initialsCircle({
    required List<Color> gradientColors,
    required String letter,
    required Color letterColor,
  }) {
    return Container(
      width: radius * 2,
      height: radius * 2,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: gradientColors,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: RpgTheme.bodyFont(
          fontSize: radius * 0.8,
          color: letterColor,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
