// ignore_for_file: camel_case_types

import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:prism_app/core/widgets/build_tab_bar.dart';
import 'package:prism_app/features/medication/presentation/components/pig_med_card.dart';
import 'package:prism_app/features/medication/presentation/pages/meds_intake_history.dart';
import 'package:prism_app/features/pig_management/presentation/cubits/pig_states.dart';
import 'package:prism_app/features/pig_management/presentation/cubits/pig_cubit.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../../core/widgets/header.dart';
import '../../../pig_management/presentation/components/pig_profile_card.dart';
import '../cubits/medicine_cubit.dart';
import 'meds_intake_schedule.dart';

class pig_meds extends StatefulWidget {
  final VoidCallback? onSwitchToStock;
  final bool showBackButton;

  const pig_meds({
    super.key,
    this.onSwitchToStock,
    this.showBackButton = false,
  });

  @override
  State<pig_meds> createState() => _pig_medsState();
}

class _pig_medsState extends State<pig_meds> {
  int _selectedTab = 1;

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;

    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppTopBar(
            title: 'Healthcare',
            showBackButton: widget.showBackButton,
          ),
          const SizedBox(height: 11),

          CustomFeatureHeader(
            title: 'Healthcare',
            icon: Symbols.vaccines,
            trailing: Semantics(
              button: true,
              label: 'Open Medicine Schedule',
              child: IconButton(
                tooltip: 'Open Medicine Schedule',
                icon: const Icon(Icons.calendar_month_outlined, size: 28),
                onPressed: () {
                  // 🔹 Get the logged-in user's ID
                  final String? uid = FirebaseAuth.instance.currentUser?.uid;

                  if (uid != null) {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => MedsIntakeScheduleScreen(
                          // 🔹 Pass the uid to the stream method
                          intakeStream: context.read<MedicineCubit>().repository.streamUpcomingIntakes(uid),
                        ),
                      ),
                    );
                  }
                },
              ),
            ),
          ),

          const SizedBox(height: 10),

          Expanded(
            child: Column(
              children: [
                CustomTabBar(
                  selectedIndex: _selectedTab,
                  tabs: const ["Stock", "Pig Medications"],
                  onTabSelected: (index) {
                    setState(() => _selectedTab = index);
                    if (index == 0) widget.onSwitchToStock?.call();
                  },
                ),
                const SizedBox(height: 8),

                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () {
                      final state = context.read<PigCubit>().state;
                      if (state is PigLoaded) {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => MedsIntakeHistoryScreen(
                              pigs: state.allPigs,
                            ),
                          ),
                        );
                      }
                    },
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      'View Medicine history',
                      style: TextStyle(
                        color: Color(0xFF3B82F6),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),

                Expanded(
                  child: BlocBuilder<PigCubit, PigState>(
                    builder: (context, state) {
                      if (state is PigLoading) {
                        return const Center(child: CircularProgressIndicator());
                      }

                      if (state is PigError) {
                        return Center(
                          child: Text(
                            state.message,
                            style: const TextStyle(color: Colors.red),
                          ),
                        );
                      }

                      if (state is PigLoaded) {
                        final activePigs = state.allPigs
                            .where((pig) => !pig.isInactive)
                            .toList();

                        if (activePigs.isEmpty) {
                          return Center(
                            child: Text(
                              'No active pigs found.',
                              style: TextStyle(
                                color: isDarkMode ? Colors.white70 : Colors.black54,
                                fontSize: 16,
                              ),
                            ),
                          );
                        }

                        return ListView.separated(
                          itemCount: activePigs.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 12),
                          itemBuilder: (context, index) {
                            final pig = activePigs[index];
                            // Same palette and indexing as the other pig lists
                            return PigMedCard(
                              key: ValueKey(pig.pigId),
                              pig: pig,
                              accentColor: pigAccentColor(index),
                              onAdd: () {},
                            );
                          },
                        );
                      }

                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}