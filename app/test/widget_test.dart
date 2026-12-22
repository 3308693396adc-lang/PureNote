import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/theme/app_theme.dart';

void main() {
  testWidgets('theme builds', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: recordingTheme(Brightness.light), home: const Text('Recording')));
    expect(find.text('Recording'), findsOneWidget);
  });
}
