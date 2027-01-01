import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart'; // 🔹 Imported shared_preferences
import 'core/services/local_notification_service.dart'; // notification service
import 'package:prism_app/features/auth/data/firebase_auth_repo.dart';
import 'package:prism_app/features/auth/presentation/cubits/auth_cubit.dart';
import 'package:prism_app/firebase_options.dart';
import 'package:prism_app/core/widgets/splash_screen.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'core/services/notification_services.dart';
import 'features/app_update/app_update_prompt.dart';
import 'features/feeding/data/firestore_feeding_record_repo.dart';
import 'features/feeding/presentation/cubits/feeding_history_cubit.dart';
import 'features/feeding/presentation/cubits/feeding_record_cubit.dart';
import 'features/medication/data/firestore_medicine_repo.dart';
import 'features/medication/presentation/cubits/medicine_cubit.dart';
import 'features/pig_management/data/firestore_pig_repo.dart';
import 'features/auth/data/firestore_profile_repo.dart';
import 'features/pig_management/presentation/cubits/pig_cubit.dart';
import 'features/auth/presentation/cubits/profile_cubit.dart';

void main() async {
  print("🚀 APP STARTING..."); // LOUD LOG
  WidgetsFlutterBinding.ensureInitialized();

  print("🔥 INITIALIZING FIREBASE...");
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  // Initialize Google Sign-In once
  await GoogleSignIn.instance.initialize(
    serverClientId:
        '666163168561-gugikgqvg7mhrruqj0clqmrlchrg45qn.apps.googleusercontent.com',
  );

  // Keep persistence available for the designated account. All app reads go
  // through AccountCachePolicy, which requires server data for other accounts.
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
    cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
  );

  // 🔹 1. Load the saved theme mode BEFORE the app runs
  final prefs = await SharedPreferences.getInstance();
  final savedThemeIndex =
      prefs.getInt('theme_mode') ?? 0; // Default to 0 (System)
  final initialThemeMode = ThemeMode.values[savedThemeIndex];

  // 🔹 2. Pass the saved theme into MyApp
  runApp(MyApp(initialTheme: initialThemeMode));

  // 🔹 3. Notifications request permissions (blocking until the user answers),
  // so initialize them after the first frame instead of before runApp().
  unawaited(_initNotifications());
}

Future<void> _initNotifications() async {
  try {
    print("🔔 INITIALIZING NOTIFICATIONS...");
    await initLocalNotifications();
    final notificationService = NotificationService(FirebaseProfileRepo());
    await notificationService.init();
  } catch (error, stackTrace) {
    print("Notification initialization failed: $error\n$stackTrace");
  }
}

class MyApp extends StatefulWidget {
  final ThemeMode initialTheme; // 🔹 Added to receive the loaded theme

  const MyApp({super.key, required this.initialTheme});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late ThemeMode _themeMode; // 🔹 Changed to late so we can set it in initState
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _startupReady = Completer<void>();
  final pigRepo = FirebasePigRepo();
  final feedingRepo = FirestoreFeedingRecordRepo();

  //auth repo
  final firebaseAuthRepo = FirebaseAuthRepo();

  @override
  void initState() {
    super.initState();
    _themeMode = widget.initialTheme; // 🔹 Apply the saved theme immediately
  }

  // 🔹 3. Replaced toggleTheme with updateTheme to handle ThemeMode and saving
  Future<void> updateTheme(ThemeMode newMode) async {
    setState(() {
      _themeMode = newMode;
    });

    // Save the user's choice so it remembers for next time
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('theme_mode', newMode.index);
  }

  @override
  Widget build(BuildContext context) {
    return RepositoryProvider<FirebasePigRepo>.value(
      // ✅ Expose repo to the whole tree
      value: pigRepo,
      child: MultiBlocProvider(
        providers: [
          BlocProvider<AuthCubit>(
            create: (context) =>
                AuthCubit(authRepo: firebaseAuthRepo)..checkAuth(),
          ),
          BlocProvider<ProfileCubit>(
            create: (context) =>
                ProfileCubit(profileRepo: FirebaseProfileRepo()),
          ),
          BlocProvider(
            create: (context) =>
                PigCubit(pigRepo: pigRepo), // ✅ Use shared instance
          ),
          // Declared before FeedingRecordCubit so saves can bust its cache
          BlocProvider<FeedingHistoryCubit>(
            create: (context) => FeedingHistoryCubit(repo: feedingRepo),
          ),
          BlocProvider<FeedingRecordCubit>(
            create: (context) => FeedingRecordCubit(
              feedingRepo: feedingRepo,
              onRecordSaved: () =>
                  context.read<FeedingHistoryCubit>().invalidateCache(),
            ),
          ),
          BlocProvider<MedicineCubit>(
            create: (context) =>
                MedicineCubit(repository: FirestoreMedicineRepo()),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: _themeMode,
          navigatorKey: _navigatorKey,
          builder: (context, child) => AppUpdatePrompt(
            navigatorKey: _navigatorKey,
            startupReady: _startupReady.future,
            child: child!,
          ),
          home: SplashScreen(
            onThemeToggle: updateTheme,
            onNavigated: () => _startupReady.complete(),
          ),
        ),
      ),
    );
  }
}
