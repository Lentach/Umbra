// Device bug (lock by default, 0.2.114): in the 420 px column of the keep-keys
// screen the wrong-words error under the field was cut off with an ellipsis.
// The error must wrap fully wherever the shared field is used.

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/widgets/recovery_words_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The test font is wide (every glyph is its font size), so this is several
  // lines at either width, far past the single line an unset
  // `errorMaxLines` allows.
  const longError =
      'To nie wygląda na kompletny 12-słowny klucz odzyskiwania. '
      'Sprawdź słowa i spróbuj jeszcze raz.';

  Future<void> pumpAt(WidgetTester tester, double width) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: RecoveryWordsField(
                controller: TextEditingController(),
                enabled: true,
                errorText: longError,
                onSubmitted: () {},
                onChanged: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  // Mutation: remove `errorMaxLines` from the field's decoration.
  for (final width in [420.0, 320.0]) {
    testWidgets('the error wraps fully in a ${width.toInt()} px column',
        (tester) async {
      await pumpAt(tester, width);

      final paragraph = tester.renderObject<RenderParagraph>(
        find.text(longError),
      );
      expect(paragraph.size.height, greaterThan(20), reason: 'wrapped');
      expect(
        paragraph.didExceedMaxLines,
        isFalse,
        reason: 'the error text was cut off',
      );
    });
  }
}
