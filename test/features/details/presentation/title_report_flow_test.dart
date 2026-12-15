import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_title_report.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/animewitcher_report_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../home/presentation/discovery/phone_render.dart';

const _submit = 'إرسال البلاغ';
const _draft = 'ترتيب الحلقات غير صحيح';
const _stale = 'تغيّر الحساب. أغلق البلاغ وافتحه من جديد.';
const _empty = 'اكتب وصفًا للمشكلة قبل الإرسال.';

class _Reports implements AnimeWitcherAccountService {
  final launches = <String>[];
  final sent = <String>[];
  final notifications = NotificationService();
  Future<void> Function()? response;

  @override
  bool get isSignedIn => true;

  @override
  Future<void> Function(String) beginTitleReport(
    AnimeWitcherTitleReportTarget target,
  ) {
    launches.add(target.collection);
    return (message) async {
      sent.add(message);
      await response?.call();
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// The same Details entry and glass route in both an Arabic phone layout and
// large text. Only the account boundary is replaced with an in-memory sink.
Future<_Reports> _page(
  WidgetTester t, {
  double scale = 1,
  bool doubleTap = false,
  String title = 'القمر',
}) async {
  t.view.physicalSize = const Size(354, 852);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  final account = _Reports();
  addTearDown(account.notifications.clearToasts);
  final target = AnimeWitcherTitleReportTarget.fromItem(
    MultimediaItem(
      title: title,
      url: 'https://animewitcher.com/watch/fiction',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    ),
  )!;
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        notificationServiceProvider.overrideWithValue(account.notifications),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => RepaintBoundary(
          key: phoneRegion,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => IconButton(
              tooltip: animeWitcherReportLabel,
              icon: const Icon(Icons.flag_outlined),
              onPressed: () => showAnimeWitcherReportDialog(
                context,
                ref,
                target: target,
                title: title,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  final flag = t.getCenter(find.byTooltip(animeWitcherReportLabel));
  await t.tapAt(flag);
  // A second physical tap lands in the same position, even if a modal
  // barrier now covers it.
  if (doubleTap) await t.tapAt(flag);
  await t.pumpAndSettle();
  return account;
}

Future<void> _submitText(WidgetTester t, String text) async {
  await t.enterText(find.byType(TextField), text);
  await t.tap(find.text(_submit));
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'a burst on the native title flag creates only one report identity',
    (t) async {
      final account = await _page(t, doubleTap: true);
      expect(account.launches, ['anime_list/fiction/reports']);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherReportDialog), findsNothing);
    },
  );
  testWidgets('the first of opposite actions owns a native title report', (
    t,
  ) async {
    final account = await _page(t);
    await t.enterText(find.byType(TextField), _draft);
    final submitPosition = t.getCenter(find.text(_submit));
    await t.tap(find.text('إلغاء'));
    await t.tapAt(submitPosition);
    await t.pumpAndSettle();
    expect(account.sent, isEmpty);
    await t.tap(find.byTooltip(animeWitcherReportLabel));
    await t.pumpAndSettle();
    final pending = Completer<void>();
    account.response = () => pending.future;
    await t.enterText(find.byType(TextField), _draft);
    await t.tap(find.text(_submit));
    await t.tap(find.text('إلغاء'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byType(AnimeWitcherReportDialog), findsOneWidget);
    pending.complete();
    await t.pumpAndSettle();
    expect(account.sent, [_draft]);
    expect(account.notifications.toasts.single.type, ToastType.success);
    account.notifications.clearToasts();
  });
  testWidgets(
    'a report bound to a previous account cannot be resubmitted under a fresh identity',
    (t) async {
      final account = await _page(t);
      account.response = () async =>
          throw const AnimeWitcherAccountException('session-changed', '');
      await _submitText(t, _draft);
      expect(find.text(_stale), findsOneWidget);
      final field = t.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, _draft);
      expect(
        field.enabled,
        isNot(false),
        reason: 'The draft must still be selectable to copy it.',
      );
      expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      account.response = null;
      await t.tap(find.byTooltip(animeWitcherReportLabel));
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await _submitText(t, 'النسخة الثانية');
      expect(account.sent, [_draft, 'النسخة الثانية']);
      account.notifications.clearToasts();
    },
  );
  testWidgets(
    'a signed-out viewer sees the full recovery instruction at 200 percent',
    (t) async {
      final account = await _page(t, scale: 2);
      account.response = () async =>
          throw const AnimeWitcherAccountException('not-signed-in', '');
      await _submitText(t, _draft);
      await t.ensureVisible(find.text(_stale));
      await t.pumpAndSettle();
      await captureDiscovery(t, 'account-recovery');
      final rich = find.descendant(
        of: find.text(_stale),
        matching: find.byType(RichText),
      );
      final error = t.renderObject<RenderParagraph>(rich);
      expect(error.didExceedMaxLines, isFalse);
      expect(find.text(_stale).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'copying only directional marks from an Arabic title cannot create a blank report',
    (t) async {
      final account = await _page(t);
      await _submitText(t, ' \u200f \u200b\u061c \u2066\u2069 ');
      expect(account.sent, isEmpty);
      expect(find.text(_empty), findsOneWidget);
      const legitimate = 'الفصول لا تظهر في \u2066Part 2\u2069.';
      await _submitText(t, legitimate);
      expect(account.sent, [legitimate]);
      account.notifications.clearToasts();
    },
  );
  testWidgets(
    'empty submission returns keyboard focus to the required description',
    (t) async {
      final account = await _page(t);
      await t.tap(find.text(_submit));
      await t.pumpAndSettle();
      expect(find.text(_empty), findsOneWidget);
      expect(
        t.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
        isTrue,
      );
      expect(account.sent, isEmpty);
    },
  );
  testWidgets(
    'Report reading: Wide account instructions do not compete with the character count',
    (t) async {
      final account = await _page(t, scale: 2);
      account.response = () async =>
          throw const AnimeWitcherAccountException('session-changed', '');
      await _submitText(t, _draft);
      final instruction = find.text(_stale);
      await t.ensureVisible(instruction);
      await t.pumpAndSettle();
      final rect = t.getRect(instruction);
      final counter = t.getRect(find.text('${_draft.characters.length}/2000'));
      expect(
        rect.width,
        greaterThan(t.getSize(find.byType(TextField)).width * .7),
      );
      expect(rect.bottom, lessThanOrEqualTo(counter.top));
      expect(instruction.hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'Report reading: A Latin title keeps its punctuation inside the Arabic form',
    (t) async {
      const title = '2025: Luna (Part 2)!';
      await _page(t, title: title);
      final text = t.renderObject<RenderParagraph>(
        find.descendant(of: find.text(title), matching: find.byType(RichText)),
      );
      expect(text.textDirection, TextDirection.ltr);
      expect(
        Directionality.of(t.element(find.text(_submit))),
        TextDirection.rtl,
      );
    },
  );
  testWidgets(
    'Report reading: Mixed language drafts track direction without disturbing edits',
    (t) async {
      final account = await _page(t);
      final field = find.byType(TextField);
      TextDirection direction() => t
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable
          .textDirection;
      await t.enterText(field, '12: Episode 7 (نسخة ثانية).');
      await t.pumpAndSettle();
      expect(direction(), TextDirection.ltr);
      final controller = t.widget<TextField>(field).controller!;
      expect(controller.selection.baseOffset, controller.text.length);
      await t.enterText(field, '12: الحلقة 7!');
      await t.pumpAndSettle();
      expect(direction(), TextDirection.rtl);
      await t.enterText(field, '');
      await t.pumpAndSettle();
      expect(direction(), TextDirection.rtl);
      await _submitText(t, 'Episode 7!');
      expect(account.sent, ['Episode 7!']);
    },
  );
}
