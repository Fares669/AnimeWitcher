import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/localized_text.dart';

/// Landscape news list shows two articles per row; portrait stays one.
int newsListColumnCount(Size size) {
  if (!size.width.isFinite || !size.height.isFinite) return 1;
  return size.width > size.height ? 2 : 1;
}

/// Card height so two landscape tiles fill the viewport, like the
/// current full-width card but side by side.
double newsListLandscapeMainAxisExtent({
  required Size size,
  required EdgeInsets padding,
  double toolbarHeight = kToolbarHeight,
}) {
  const verticalGridPadding = 12.0 + 28.0;
  final available =
      size.height - padding.vertical - toolbarHeight - verticalGridPadding;
  return available.clamp(188.0, 420.0);
}

/// Only web links can be news articles. Incomplete links offer no action.
Uri? newsArticleUri(NewsItem item) {
  final rawUrl = item.newsUrl?.trim();
  if (rawUrl == null || rawUrl.isEmpty) return null;
  final uri = Uri.tryParse(rawUrl);
  return uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty
      ? uri
      : null;
}

Future<bool> _launchArticle(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

/// One launcher per surface, so rapidly tapping a headline cannot open
/// two browser tabs. Results from a closed or covered route have no UI owner.
class NewsArticleOpener {
  bool _opening = false;

  Future<void> open(BuildContext context, NewsItem item) async {
    final uri = newsArticleUri(item);
    if (_opening || uri == null) return;
    final route = ModalRoute.of(context);
    if (route?.isCurrent == false) return;
    _opening = true;
    bool opened;
    try {
      opened = await _launchArticle(uri);
    } catch (_) {
      opened = false;
    } finally {
      _opening = false;
    }

    if (opened || !context.mounted || route?.isCurrent == false) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          appText(
            context,
            english: 'Could not open the article.',
            arabic: 'تعذّر فتح رابط الخبر.',
          ),
        ),
        action: SnackBarAction(
          label: appText(context, english: 'Retry', arabic: 'إعادة المحاولة'),
          onPressed: () {
            if (context.mounted && route?.isCurrent != false) {
              open(context, item);
            }
          },
        ),
      ),
    );
  }
}
