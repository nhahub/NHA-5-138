import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:streakly_app/main.dart';
import 'package:streakly_app/providers/app_state.dart';

void main() {
  testWidgets('Dawem smoke test', (WidgetTester tester) async {
    // بناء التطبيق وتغليفه بالـ Provider عشان ميضربش Exception
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (context) => AppState(),
        child: const MyApp(),
      ),
    );
    
    // التحقق من وجود الـ MyApp في شجرة الـ widgets
    expect(find.byType(MyApp), findsOneWidget);
  });
}