import 'package:flutter_test/flutter_test.dart';

import 'package:mini_alarm/main.dart';

void main() {
  testWidgets('Alarm controller UI smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const AlarmControllerApp(enableMqtt: false));

    expect(find.text('ALARM OS'), findsOneWidget);
    expect(find.text('MQTT CONNECTION'), findsOneWidget);
    expect(find.text('STATUS'), findsOneWidget);
  });
}
