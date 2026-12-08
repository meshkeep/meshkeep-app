import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/helpers/message_url_image_helper.dart';
import 'package:meshcore_open/l10n/app_localizations.dart';
import 'package:meshcore_open/models/app_settings.dart';
import 'package:meshcore_open/widgets/gif_message.dart';

Widget _host() {
  return const MaterialApp(
    localizationsDelegates: [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: GifMessage(
        url: 'https://media.giphy.com/media/abc123/giphy.gif',
        backgroundColor: Colors.transparent,
        fallbackTextColor: Colors.grey,
      ),
    ),
  );
}

void main() {
  testWidgets('received GIF shows a tap-to-load placeholder by default', (
    tester,
  ) async {
    MessageUrlImageHelper.loadLinkImages.value = AppSettings().loadLinkImages;
    addTearDown(() => MessageUrlImageHelper.loadLinkImages.value = true);
    expect(MessageUrlImageHelper.loadLinkImages.value, isFalse);
    await tester.pumpWidget(_host());
    await tester.pump();

    expect(find.text('Tap to load GIF'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
