import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import 'services/storage.dart';
import 'state/app_state.dart';
import 'state/settings.dart';
import 'ui/screens/home_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await Settings.load();
  final dir = await getApplicationDocumentsDirectory();
  final app = AppState(settings: settings, repo: TourRepository(dir));
  unawaited(app.refresh());
  runApp(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: settings),
      ChangeNotifierProvider.value(value: app),
    ],
    child: const VeloSmApp(),
  ));
}

class VeloSmApp extends StatelessWidget {
  const VeloSmApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VeloSM',
      debugShowCheckedModeBanner: false,
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      home: const HomeScreen(),
    );
  }
}
