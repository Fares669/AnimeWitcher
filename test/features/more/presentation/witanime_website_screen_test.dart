import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/more/presentation/witanime_website_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('English support labels preserve the original destinations', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          builder: (_, child) => M3ToastOverlay(child: child!),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: WitanimeWebsiteScreen(
            openLink: (uri) async {
              opened.add(uri);
              return false;
            },
          ),
        ),
      ),
    );
    expect(find.text('Witanime account on the website'), findsOneWidget);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(opened.single.path, '/login');
    expect(find.text('Could not open the Witanime website.'), findsOneWidget);
    expect(find.text('تعذر فتح موقع Witanime.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Witanime account and support open their official browser pages',
    (tester) async {
      final opened = <Uri>[];
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            builder: (_, child) => M3ToastOverlay(child: child!),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: WitanimeWebsiteScreen(
              openLink: (uri) async {
                opened.add(uri);
                return uri.path != '/contact';
              },
            ),
          ),
        ),
      );
      expect(find.text('حساب Witanime على الموقع'), findsOneWidget);
      for (final title in [
        'تسجيل الدخول',
        'إنشاء حساب',
        'استعادة كلمة المرور',
      ]) {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }
      await tester.drag(find.byType(ListView), const Offset(0, -390));
      await tester.pumpAndSettle();
      await tester.tap(find.text('التواصل'));
      await tester.pumpAndSettle();
      expect(find.text('تعذر فتح موقع Witanime.'), findsOneWidget);
      expect(opened.map((uri) => uri.toString()), [
        'https://witanime.site/login',
        'https://witanime.site/register',
        'https://witanime.site/forgot-password',
        'https://witanime.site/contact',
      ]);
    },
  );
}
