import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/widgets/snackbar.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lottie/lottie.dart';
import 'package:prism_app/features/auth/presentation/pages/landing_page.dart';
import 'loading.dart';
import '../../features/auth/presentation/cubits/auth_cubit.dart';
import '../../features/auth/presentation/cubits/auth_states.dart';
import 'bottom_nav_and_drawer.dart';

class SplashScreen extends StatefulWidget {
  // 1. Define the parameter to receive the function from main.dart
  final Function(ThemeMode) onThemeToggle;

  const SplashScreen({super.key, required this.onThemeToggle});

  @override
  SplashScreenState createState() => SplashScreenState();
}

class SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  bool _appLoaded = false;
  bool _navigated = false;
  bool _animationDone = false;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    );

    _loadApp();
  }

  Future<void> _loadApp() async {
    try {
      await Future.delayed(const Duration(seconds: 3));
    } finally {
      _appLoaded = true;
    }

    if (!mounted) return;

    setState(() {});
    _goNextIfReady();
  }

  void _goNextIfReady() {
    if (!mounted) return;
    if (_navigated || !_appLoaded || !_animationDone) return;

    _navigated = true;

    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => BlocConsumer<AuthCubit, AuthState>(
          listener: (context, state) {
            if (state is AuthError) {
              CustomSnackbar.show(
                context: context,
                isError: true,
                message: state.message,
              );
            }
          },
          builder: (context, state) {
            // 🔹 FIX: Make sure there are NO parentheses after widget.onThemeToggle!
            // It must be passed exactly as `widget.onThemeToggle` without (true) or (false)

            if (state is Unauthenticated) {
              return LandingPage(onThemeToggle: widget.onThemeToggle);
            }

            if (state is Authenticated) {
              return AppNav(onThemeToggle: widget.onThemeToggle);
            }

            return const LoadingScreen();
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // This part  detects theme for the Lottie file
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;

    final animationPath = isDarkMode
        ? 'assets/lottie/prism_dark.json'
        : 'assets/lottie/prism.json';

    return Scaffold(
      body: Center(
        child: Lottie.asset(
          animationPath,
          controller: _controller,
          repeat: false,
          fit: BoxFit.contain,
          onLoaded: (composition) {
            _controller
              ..duration = composition.duration
              ..forward().whenComplete(() {
                if (!mounted) return;
                setState(() {
                  _animationDone = true;
                });
                _goNextIfReady();
              });
          },
        ),
      ),
    );
  }
}
