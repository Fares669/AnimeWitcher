/// Opens the shared rating dialog and saves the user's rating.
library;

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/anime3rb_account_service.dart';
import '../../../../core/account/animewitcher_account_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/storage/anime3rb_library_service.dart';
import '../details_ratings.dart';
import 'scale_rating_bar.dart';

const String kRateLoginRequiredToast = 'يجب تسجيل الدخول';
const String kReviewsClosedToast = 'تم ايقاف المراجعات علي هذا الأنمي';

/// What came back from the rating dialog.
///
/// [changed] separates "left it as it was" from "cleared it", which a bare
/// nullable rating cannot say.
typedef AnimeRatingOutcome = ({bool changed, int? rating});

const AnimeRatingOutcome _unchanged = (changed: false, rating: null);

void _toast(WidgetRef ref, String message, {bool info = true}) {
  final notifications = ref.read(notificationServiceProvider);
  if (info) {
    notifications.showInfo(message);
  } else {
    notifications.showError(message);
  }
}

/// Asks for a rating and records it.
///
/// Returns what is on record afterwards, so a caller showing the score can
/// keep its own copy in step.
Future<AnimeRatingOutcome> openAnimeRatingDialog(
  BuildContext context,
  WidgetRef ref, {
  required AnimeDetailsRatings ratings,
  MultimediaItem? item,
  int initialRating = 0,
}) async {
  if ((ratings.isAnime3rb || item?.provider == Anime3rbProvider.id) &&
      item != null) {
    final a3Account = ref.read(anime3rbAccountServiceProvider);
    if (!a3Account.isSignedIn) {
      _toast(
        ref,
        appText(
          context,
          english: 'Sign in to Anime3rb to rate.',
          arabic: 'سجّل الدخول إلى حساب Anime3rb أولًا للتقييم.',
        ),
      );
      return _unchanged;
    }
    if (!ratings.canRate) return _unchanged;
    final selected = await showAnimeRatingDialog(
      context,
      initialRating: initialRating,
    );
    if (selected == null) return _unchanged;
    try {
      final saved = await ref
          .read(anime3rbLibraryServiceProvider)
          .setUserRating(item, selected == 0 ? null : selected);
      return (changed: true, rating: saved);
    } catch (error) {
      if (!context.mounted) return _unchanged;
      _toast(
        ref,
        appUsesEnglish(context)
            ? 'Could not save your rating'
            : error.toString(),
        info: false,
      );
      return _unchanged;
    }
  }

  final service = ref.read(animeWitcherAccountServiceProvider);
  if (!service.isSignedIn) {
    _toast(
      ref,
      appText(
        context,
        english: 'Sign in required',
        arabic: kRateLoginRequiredToast,
      ),
    );
    return _unchanged;
  }
  if (!ratings.canRate) return _unchanged;

  final selected = await showAnimeRatingDialog(
    context,
    initialRating: initialRating,
  );
  if (selected == null) return _unchanged;

  try {
    if (selected == 0) {
      await service.clearAnimeUserRating(ratings.animeId);
      return (changed: true, rating: null);
    }
    final saved = await service.saveAnimeUserRating(ratings.animeId, selected);
    return (changed: true, rating: saved);
  } catch (error) {
    if (!context.mounted) return _unchanged;
    if (error is AnimeWitcherAccountException &&
        error.code == 'not-signed-in') {
      _toast(
        ref,
        appText(
          context,
          english: 'Sign in required',
          arabic: kRateLoginRequiredToast,
        ),
      );
    } else {
      _toast(
        ref,
        appText(
          context,
          english: 'Could not save your rating',
          arabic: 'تعذر حفظ التقييم',
        ),
        info: false,
      );
    }
    return _unchanged;
  }
}

/// The dialog itself: ten stars, and clearing by choosing none.
Future<int?> showAnimeRatingDialog(
  BuildContext context, {
  required int initialRating,
}) {
  var rating = initialRating.clamp(0, 10);
  return showDialog<int>(
    context: context,
    // Nothing behind it is worth hiding, and a solid panel over the artwork
    // read as a plain grey box dropped on the page. The blur is what every
    // other surface in the app is made of.
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (dialogContext) {
      return StatefulBuilder(
        builder: (context, setDialogState) {
          final colors = Theme.of(context).colorScheme;
          return AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 24,
            ),
            backgroundColor: Colors.transparent,
            elevation: 0,
            contentPadding: EdgeInsets.zero,
            titlePadding: EdgeInsets.zero,
            actionsPadding: EdgeInsets.zero,
            content: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest.withValues(
                      // Keep the score legible over both bright and dark covers.
                      alpha: colors.brightness == Brightness.light ? 0.9 : 0.75,
                    ),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: colors.onSurfaceVariant.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
                    child: _ratingDialogBody(
                      context,
                      rating: rating,
                      initialRating: initialRating,
                      dialogContext: dialogContext,
                      // Read the mutable draft at activation, even before
                      // the next frame has repainted a newly tapped star.
                      onConfirm: () => Navigator.pop(dialogContext, rating),
                      onChanged: (value) =>
                          setDialogState(() => rating = value),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    },
  );
}

Widget _ratingDialogBody(
  BuildContext context, {
  required int rating,
  required int initialRating,
  required BuildContext dialogContext,
  required VoidCallback onConfirm,
  required ValueChanged<int> onChanged,
}) {
  // A width to aim for, not one to insist on: a narrow window would
  // otherwise be handed a 420px row of buttons and overflow it.
  final parts = buildAnimeRatingDialogParts(
    context,
    dialogContext: dialogContext,
    initialRating: initialRating,
    rating: rating,
    textAlign: TextAlign.center,
    onConfirm: onConfirm,
    onChanged: onChanged,
  );
  return ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 420),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          appText(context, english: 'Rate this', arabic: 'قيّم'),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        ...parts.inputs,
        const SizedBox(height: 14),
        if (parts.buttons.length >= 2)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: parts.buttons.sublist(0, parts.buttons.length - 1),
              ),
              parts.buttons.last,
            ],
          )
        else
          Wrap(
            alignment: WrapAlignment.start,
            spacing: 4,
            runSpacing: 4,
            children: parts.buttons,
          ),
      ],
    ),
  );
}

/// Both rating dialog designs return null on cancel and zero on removal.
({List<Widget> inputs, List<Widget> buttons}) buildAnimeRatingDialogParts(
  BuildContext context, {
  required BuildContext dialogContext,
  required int initialRating,
  required int rating,
  required VoidCallback onConfirm,
  required ValueChanged<int> onChanged,
  TextAlign? textAlign,
}) {
  // Animation leaves a dismissed route mounted briefly. Its callbacks
  // must never close a second screen or change a covered draft.
  final route = ModalRoute.of(dialogContext);
  bool active() => dialogContext.mounted && route?.isCurrent == true;
  VoidCallback guard(VoidCallback action) => () {
    if (active()) action();
  };
  return (
    inputs: [
      Semantics(
        liveRegion: true,
        excludeSemantics: true,
        label: rating == 0
            ? appText(
                context,
                english: 'No rating selected',
                arabic: 'لم تحدد تقييمًا بعد',
              )
            : appText(
                context,
                english: 'Rating: $rating out of 10',
                arabic: 'التقييم: $rating من 10',
              ),
        child: Text(
          '$rating /10',
          textDirection: TextDirection.ltr,
          textAlign: textAlign,
          style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
      ),
      const SizedBox(height: 12),
      ScaleRatingBar(
        rating: rating,
        starSize: 26,
        onChanged: (value) {
          if (active()) onChanged(value);
        },
        scorePicker: true,
      ),
    ],
    buttons: [
      if (initialRating > 0)
        TextButton(
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(0, 44),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: guard(() => Navigator.pop(dialogContext, 0)),
          child: Text(
            appText(context, english: 'Clear rating', arabic: 'مسح التقييم'),
          ),
        ),
      TextButton(
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(0, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: guard(() => Navigator.pop(dialogContext)),
        child: Text(appText(context, english: 'Cancel', arabic: 'إلغاء')),
      ),
      FilledButton(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          minimumSize: const Size(0, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: rating <= 0 ? null : guard(onConfirm),
        child: Text(appText(context, english: 'Confirm', arabic: 'تأكيد')),
      ),
    ],
  );
}
