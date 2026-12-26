import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';

/// Copy a confirmed link without showing the URL or clipboard errors in a toast.
Future<void> copyDownloadLink(BuildContext context, String url) async {
  try {
    await Clipboard.setData(ClipboardData(text: url));
  } catch (_) {
    if (!context.mounted) return;
    notificationServiceOf(context).showError(
      appText(
        context,
        english: 'Could not copy the download link',
        arabic: 'تعذّر نسخ رابط التنزيل',
      ),
    );
    return;
  }
  if (!context.mounted) return;
  notificationServiceOf(context).showSuccess(
    appText(context, english: 'Link copied', arabic: 'تم نسخ الرابط'),
    duration: const Duration(seconds: 2),
  );
}

/// Opens confirmation immediately and resolves only a small group of episodes
/// at once. Returning the accepted results lets the caller start exactly the
/// prepared downloads, without resolving the same links again on this tap.
Future<List<T?>?> showBatchDownloadConfirmation<T extends Object>(
  BuildContext context, {
  required String summary,
  required List<String> episodeLabels,
  required Future<T?> Function(int index, bool Function() isOpen) resolve,
  required String Function(T value) urlOf,
  VoidCallback? onClosed,
}) {
  return showDialog<List<T?>>(
    context: context,
    builder: (_) => _BatchDownloadConfirmation<T>(
      summary: summary,
      episodeLabels: episodeLabels,
      resolve: resolve,
      urlOf: urlOf,
      onClosed: onClosed,
    ),
  );
}

enum _LinkStatus { pending, ready, failed }

class _BatchDownloadConfirmation<T extends Object> extends StatefulWidget {
  const _BatchDownloadConfirmation({
    required this.summary,
    required this.episodeLabels,
    required this.resolve,
    required this.urlOf,
    this.onClosed,
  });

  final String summary;
  final List<String> episodeLabels;
  final Future<T?> Function(int index, bool Function() isOpen) resolve;
  final String Function(T value) urlOf;
  final VoidCallback? onClosed;

  @override
  State<_BatchDownloadConfirmation<T>> createState() =>
      _BatchDownloadConfirmationState<T>();
}

class _BatchDownloadConfirmationState<T extends Object>
    extends State<_BatchDownloadConfirmation<T>> {
  static const _parallelResolutions = 4;
  final _scrollController = ScrollController();
  final _waiting = ListQueue<int>();
  late final _results = List<T?>.filled(widget.episodeLabels.length, null);
  late final _status = List<_LinkStatus>.filled(
    widget.episodeLabels.length,
    _LinkStatus.pending,
  );
  late var _pending = widget.episodeLabels.length;
  var _inFlight = 0;
  var _ready = 0;
  var _closed = false;

  @override
  void initState() {
    super.initState();
    _waiting.addAll(List<int>.generate(widget.episodeLabels.length, (i) => i));
    WidgetsBinding.instance.addPostFrameCallback((_) => _startWaiting());
  }

  void _startWaiting() {
    while (mounted &&
        !_closed &&
        _inFlight < _parallelResolutions &&
        _waiting.isNotEmpty) {
      _inFlight++;
      unawaited(_resolve(_waiting.removeFirst()));
    }
  }

  Future<void> _resolve(int index) async {
    T? result;
    final route = ModalRoute.of(context);
    try {
      result = await widget.resolve(
        index,
        () => mounted && !_closed && (route?.isActive ?? true),
      );
    } catch (_) {
      // Do not surface exceptions: providers may include credentials or URLs.
    }
    _inFlight--;
    if (!mounted || _closed) return;
    setState(() {
      _pending--;
      _results[index] = result;
      _status[index] = result == null ? _LinkStatus.failed : _LinkStatus.ready;
      if (result != null) _ready++;
    });
    _startWaiting();
  }

  void _retry(int index) {
    if (_closed || _status[index] != _LinkStatus.failed) return;
    setState(() {
      _pending++;
      _status[index] = _LinkStatus.pending;
      _waiting.addLast(index);
    });
    _startWaiting();
  }

  void _stop() {
    if (_closed) return;
    _closed = true;
    _waiting.clear();
    widget.onClosed?.call();
  }

  @override
  void dispose() {
    _stop();
    _scrollController.dispose();
    super.dispose();
  }

  void _close([List<T?>? accepted]) {
    _stop();
    Navigator.of(context).pop(accepted);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final complete = _ready == widget.episodeLabels.length;
    final preferredHeight = 94.0 + 74.0 * widget.episodeLabels.length;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.53;
    return PopScope<List<T?>>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _stop();
      },
      child: AlertDialog(
        title: Text(l10n.confirmDownload),
        contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        content: SizedBox(
          width: 420,
          height: preferredHeight.clamp(0, maxHeight).toDouble(),
          child: Scrollbar(
            controller: _scrollController,
            child: CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.summary),
                        const SizedBox(height: 12),
                        Text(
                          appText(
                            context,
                            english: 'Download links',
                            arabic: 'روابط التنزيل',
                          ),
                          style: theme.textTheme.labelLarge,
                        ),
                      ],
                    ),
                  ),
                ),
                SliverList.builder(
                  itemCount: widget.episodeLabels.length,
                  itemBuilder: (context, index) {
                    final result = _results[index];
                    final url = result == null ? null : widget.urlOf(result);
                    final status = _status[index];
                    final auxiliary = switch (status) {
                      _LinkStatus.failed => IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: l10n.retry,
                        onPressed: () => _retry(index),
                        icon: const Icon(Icons.refresh_rounded, size: 20),
                      ),
                      _LinkStatus.ready => IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: appText(
                          context,
                          english: 'Copy download link',
                          arabic: 'نسخ رابط التنزيل',
                        ),
                        onPressed: () => copyDownloadLink(context, url!),
                        icon: const Icon(Icons.copy_rounded, size: 17),
                      ),
                      _LinkStatus.pending => null,
                    };
                    return Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        12,
                        8,
                        4,
                        8,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHighest.withValues(
                          alpha: 0.55,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.episodeLabels[index],
                                  style: theme.textTheme.labelLarge,
                                ),
                                const SizedBox(height: 3),
                                if (url != null)
                                  Text(
                                    url,
                                    textDirection: TextDirection.ltr,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  )
                                else
                                  Text(
                                    status == _LinkStatus.failed
                                        ? appText(
                                            context,
                                            english: 'Could not extract link',
                                            arabic: 'تعذّر استخراج الرابط',
                                          )
                                        : appText(
                                            context,
                                            english: 'Extracting link…',
                                            arabic: 'جارٍ استخراج الرابط…',
                                          ),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: status == _LinkStatus.failed
                                          ? colors.error
                                          : colors.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          ?auxiliary,
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => _close(), child: Text(l10n.cancel)),
          FilledButton(
            onPressed: _pending == 0 && _ready > 0
                ? () => _close(List<T?>.unmodifiable(_results))
                : null,
            child: Text(
              _pending > 0 || _ready == 0 || complete
                  ? l10n.downloadNow
                  : appText(
                      context,
                      english: 'Download $_ready ready',
                      arabic: 'تنزيل المتاح ($_ready)',
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
