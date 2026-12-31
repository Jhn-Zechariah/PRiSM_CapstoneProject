import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:prism_app/core/services/account_cache_policy.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/confirmation_box.dart';
import 'package:prism_app/features/sprinkler/data/sprinkler_repository.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_controller.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_logs_page.dart';
import 'package:prism_app/core/widgets/text.dart';
import 'package:prism_app/core/widgets/theme_seting.dart';
import 'package:prism_app/features/auth/presentation/pages/landing_page.dart';
import 'package:prism_app/features/dashboard/presentation/pages/Dashboard_Screen.dart';
import 'package:prism_app/features/auth/presentation/pages/user_profile.dart';
import 'package:prism_app/features/medication/presentation/pages/pig_meds.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../features/auth/presentation/cubits/auth_states.dart';
import '../../features/medication/presentation/cubits/medicine_cubit.dart';
import '../../features/medication/presentation/pages/meds_stocks.dart';
import '../../features/monitoring/presentation/pages/IoTControlsDialog.dart';
import '../../features/monitoring/presentation/pages/NotificationControlsDialog.dart';
import '../../features/feeding/presentation/pages/feedingrecord.dart';
import '../../features/auth/data/firestore_profile_repo.dart';
import '../../features/auth/presentation/cubits/auth_cubit.dart';
import '../../features/pig_management/presentation/cubits/pig_cubit.dart';
import '../../features/pig_management/presentation/pages/pig_profiles.dart';
import '../../features/auth/presentation/cubits/profile_cubit.dart';
import '../../features/monitoring/presentation/pages/monitoring_screen.dart';

class AppNav extends StatefulWidget {
  final Function(ThemeMode selectedMode) onThemeToggle;

  const AppNav({super.key, required this.onThemeToggle});

  @override
  State<AppNav> createState() => _AppNavState();
}

class _AppNavState extends State<AppNav> {
  // Primary tabs: Pigs (0), Monitoring (1), Home (2, center), Feeding (3),
  // Healthcare (4).
  static const int _monitoringTab = 1;
  static const int _homeTab = 2;

  int selectedIndex = _homeTab;
  // Build a tab the first time it is opened so data-heavy screens such as
  // Analytics and Reports do not load before the user visits them.
  final Set<int> _visitedTabs = {_homeTab};
  MonitoringSection _monitoringSection = MonitoringSection.temperature;
  StreamSubscription<User?>? _authSubscription;
  String? _sensorAccessUid;
  SprinklerController? _sprinklerController;
  int _sensorAccessRequest = 0;

  bool get _canAccessSensors =>
      _sensorAccessUid != null &&
      _sensorAccessUid == FirebaseAuth.instance.currentUser?.uid;

  bool get _canAccessSprinklerHistory => _sprinklerController?.isActive == true;

  static const List<NavigationDestination> _destinations = [
    NavigationDestination(
      icon: Icon(Icons.savings_outlined),
      selectedIcon: Icon(Icons.savings),
      label: 'Pigs',
    ),
    NavigationDestination(
      icon: Icon(Icons.sensors_outlined),
      selectedIcon: Icon(Icons.sensors),
      label: 'Monitoring',
    ),
    NavigationDestination(
      icon: Icon(Icons.home_outlined),
      selectedIcon: Icon(Icons.home),
      label: 'Home',
    ),
    NavigationDestination(
      icon: Icon(Icons.restaurant_outlined),
      selectedIcon: Icon(Icons.restaurant),
      label: 'Feeding',
    ),
    NavigationDestination(
      icon: Icon(Icons.monitor_heart_outlined),
      selectedIcon: Icon(Icons.monitor_heart),
      label: 'Healthcare',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _authSubscription = FirebaseAuth.instance.authStateChanges().listen(
      _refreshSensorAccess,
    );
  }

  Future<void> _refreshSensorAccess(User? user) async {
    final request = ++_sensorAccessRequest;
    if (!mounted) return;
    if ((_sensorAccessUid != null && _sensorAccessUid != user?.uid) ||
        (_sprinklerController != null &&
            _sprinklerController!.repository.uid != user?.uid)) {
      _sprinklerController?.dispose();
      setState(() {
        _sensorAccessUid = null;
        _sprinklerController = null;
      });
    }
    if (user == null) return;

    try {
      IdTokenResult token;
      var verifiedOnline = true;
      try {
        token = await user.getIdTokenResult(true);
      } on FirebaseAuthException catch (error) {
        if (error.code != 'network-request-failed' ||
            !AccountCachePolicy.allowsUid(user.uid)) {
          rethrow;
        }
        verifiedOnline = false;
        token = await user.getIdTokenResult();
      }
      if (!mounted ||
          request != _sensorAccessRequest ||
          FirebaseAuth.instance.currentUser?.uid != user.uid) {
        return;
      }
      if (token.claims?['farm'] == true) {
        final controller =
            _sprinklerController ??
            SprinklerController(
              repository: SprinklerRepository(
                user.uid,
                FirebaseFirestore.instance,
              ),
              readTelemetry: LiveSensorService.readRecommendationTelemetry,
              telemetryUpdates: Listenable.merge([
                LiveSensorService.recommendationTelemetry,
                LiveSensorService.sensorStatus,
              ]),
            );
        setState(() {
          _sensorAccessUid = verifiedOnline ? user.uid : null;
          _sprinklerController = controller;
        });
      } else if (token.claims?['farm'] != true &&
          _sprinklerController != null) {
        _sprinklerController?.dispose();
        setState(() {
          _sensorAccessUid = null;
          _sprinklerController = null;
        });
      }
    } catch (error) {
      debugPrint('Could not refresh sensor access: $error');
    }
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _sprinklerController?.dispose();
    super.dispose();
  }

  void _selectTab(int index) {
    setState(() {
      selectedIndex = index;
      _visitedTabs.add(index);
    });
  }

  void _openMonitoring({required bool showHumidity}) {
    setState(() {
      selectedIndex = _monitoringTab;
      _visitedTabs.add(_monitoringTab);
      _monitoringSection = showHumidity
          ? MonitoringSection.humidity
          : MonitoringSection.temperature;
    });
  }

  void _pushPage(Widget page) {
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
  }

  void _openUserProfile() {
    _pushPage(
      BlocProvider(
        create: (_) => ProfileCubit(profileRepo: FirebaseProfileRepo()),
        child: const MyProfile(),
      ),
    );
  }

  void _openIoTControl() {
    if (!_canAccessSensors) return;
    showDialog<void>(
      context: context,
      builder: (_) => const IoTControlsDialog(),
    );
  }

  void _openSprinklerLogs() {
    final controller = _sprinklerController;
    if (controller == null || !controller.isActive) return;
    _pushPage(SprinklerLogsPage(controller: controller));
  }

  void _openNotifications() {
    showDialog<void>(
      context: context,
      builder: (_) => NotificationControlsDialog(
        canAccessSensors: _canAccessSensors,
      ),
    );
  }

  Future<void> _openThemeSettings({bool closeDrawer = false}) async {
    if (closeDrawer) Navigator.pop(context);
    final prefs = await SharedPreferences.getInstance();
    final savedThemeIndex = prefs.getInt('theme_mode') ?? 0;
    final actualCurrentTheme =
        savedThemeIndex >= 0 && savedThemeIndex < ThemeMode.values.length
        ? ThemeMode.values[savedThemeIndex]
        : ThemeMode.system;
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (_) => ThemeSettingsDialog(
        currentTheme: actualCurrentTheme,
        onThemeSelected: widget.onThemeToggle,
      ),
    );
  }

  Future<void> _confirmLogout({bool closeDrawer = false}) async {
    final authCubit = context.read<AuthCubit>();
    if (closeDrawer) Navigator.pop(context);
    final shouldLogout = await showDialog<bool>(
      context: context,
      builder: (_) => const CustomConfirmDialog(
        title: 'Confirm Logout',
        content: 'Are you sure you want to log out?',
        confirmText: 'Yes',
        confirmColor: Colors.red,
      ),
    );
    if (shouldLogout == true && mounted) {
      authCubit.logout();
    }
  }

  @override
  Widget build(BuildContext context) {
    final sprinklerController = _canAccessSprinklerHistory
        ? _sprinklerController
        : null;
    final List<Widget> screens = [
      const PigProfilesScreen(showBackButton: false),
      MonitoringScreen(
        section: _monitoringSection,
        onSectionChanged: (section) {
          if (_monitoringSection == section) return;
          setState(() => _monitoringSection = section);
        },
        canAccessReports: _canAccessSensors,
        sprinklerController: sprinklerController,
      ),
      DashboardScreen(
        sprinklerController: sprinklerController,
        onOpenMonitoring: () => _openMonitoring(showHumidity: false),
        onOpenHumidityMonitoring: () => _openMonitoring(showHumidity: true),
      ),
      const FeedingRecordsPage(showBackButton: false),
      const _HealthcareFlow(startOnPigMeds: true, showBackButton: false),
    ];

    return BlocListener<AuthCubit, AuthState>(
      listener: (context, state) {
        if (state is Unauthenticated) {
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute(
              builder: (context) =>
                  LandingPage(onThemeToggle: widget.onThemeToggle),
            ),
            (route) => false,
          );
        } else if (state is Authenticated) {
          // Explicit, trusted reload — don't rely solely on
          // userChanges() firing reliably during rapid logout/login cycles.
          context.read<PigCubit>().forceReload(state.user.uid);
          context.read<MedicineCubit>().forceReload(state.user.uid);
        }
      },
      child: Scaffold(
        drawer: _buildCustomDrawer(),
        // IndexedStack keeps each tab's state alive when switching tabs, so
        // scroll position and selected filters are not lost.
        body: SafeArea(
          child: IndexedStack(
            index: selectedIndex,
            children: [
              for (var i = 0; i < screens.length; i++)
                TickerMode(
                  enabled: i == selectedIndex,
                  child: _visitedTabs.contains(i)
                      ? screens[i]
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
        bottomNavigationBar: _buildBottomNav(),
      ),
    );
  }

  Widget _buildCustomDrawer() {
    final c = context.prism;
    return Drawer(
      child: Container(
        // Brand navy works in both themes and keeps white text readable.
        color: c.brandNavy,
        child: Column(
          children: [
            const SizedBox(height: 60),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: Row(
                children: [
                  const CircleAvatar(
                    radius: 30,
                    backgroundColor: Colors.white24,
                    child: Icon(
                      Icons.person_outline,
                      color: Colors.white,
                      size: 35,
                    ),
                  ),
                  const SizedBox(width: 15),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CustomText(
                          type: TextType.username,
                          textColor: Colors.white,
                          fontSize: 18,
                        ),
                        CustomText(
                          type: TextType.email,
                          textColor: Colors.white,
                          fontSize: 11,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const Divider(
              color: Colors.white24,
              thickness: 1,
              indent: 20,
              endIndent: 20,
            ),
            _drawerTile(Icons.person_outline, 'My Profile', () {
              Navigator.pop(context);
              _openUserProfile();
            }),
            _drawerTile(
              Icons.settings_input_antenna,
              'IoT Control',
              _canAccessSensors
                  ? () {
                      Navigator.pop(context);
                      _openIoTControl();
                    }
                  : null,
              subtitle: _canAccessSensors
                  ? null
                  : 'Available on farm accounts only',
            ),
            if (_canAccessSprinklerHistory)
              _drawerTile(Icons.water_drop_outlined, 'Sprinkler Logs', () {
                Navigator.pop(context);
                _openSprinklerLogs();
              }),
            _drawerTile(Icons.notifications_active_outlined, 'Notification', () {
              Navigator.pop(context);
              _openNotifications();
            }),
            _drawerTile(Icons.brightness_6_outlined, 'Theme Settings', () {
              _openThemeSettings(closeDrawer: true);
            }),
            const Spacer(),
            const Divider(color: Colors.white24),
            _drawerTile(Icons.logout, 'Log Out', () {
              _confirmLogout(closeDrawer: true);
            }),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  Widget _drawerTile(
    IconData icon,
    String title,
    VoidCallback? onTap, {
    String? subtitle,
  }) {
    final enabled = onTap != null;
    return ListTile(
      enabled: enabled,
      iconColor: enabled ? Colors.white : Colors.white70,
      textColor: enabled ? Colors.white : Colors.white70,
      leading: Icon(icon, size: 24),
      title: Text(title, style: const TextStyle(fontSize: 16)),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
      onTap: onTap,
    );
  }

  Widget _buildBottomNav() {
    final c = context.prism;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: NavigationBar(
        selectedIndex: selectedIndex,
        destinations: _destinations,
        onDestinationSelected: _selectTab,
      ),
    );
  }
}

/// Keeps the Healthcare and Medicine & Vaccination tabs in one route/tab.
class _HealthcareFlow extends StatefulWidget {
  const _HealthcareFlow({
    required this.startOnPigMeds,
    this.showBackButton = true,
  });

  final bool startOnPigMeds;
  final bool showBackButton;

  @override
  State<_HealthcareFlow> createState() => _HealthcareFlowState();
}

class _HealthcareFlowState extends State<_HealthcareFlow> {
  late bool _showPigMeds;

  @override
  void initState() {
    super.initState();
    _showPigMeds = widget.startOnPigMeds;
  }

  @override
  Widget build(BuildContext context) {
    if (_showPigMeds) {
      return pig_meds(
        showBackButton: widget.showBackButton,
        onSwitchToStock: () => setState(() => _showPigMeds = false),
      );
    }
    return MedicineStocksPage(
      showBackButton: widget.showBackButton,
      onSwitchToPigMeds: () => setState(() => _showPigMeds = true),
    );
  }
}
