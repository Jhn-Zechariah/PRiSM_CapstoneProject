import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:prism_app/features/pig_management/presentation/pages/pig_weight_history.dart';
import '../../../../core/widgets/header.dart';
import '../../../../core/widgets/textlink.dart';
import '../../data/firestore_pig_repo.dart';
import '../../../../core/widgets/app_top_bar.dart';
import '../components/pig_profile_card.dart';
import '../cubits/pig_cubit.dart';
import '../cubits/pig_states.dart';
import '../cubits/weight_history_cubit.dart';
import 'pig_information.dart';

class PigProfilesScreen extends StatelessWidget {
  final bool showBackButton;

  const PigProfilesScreen({super.key, this.showBackButton = false});

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;

    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Custom App Bar
          AppTopBar(
            title: 'Pig Profiles',
            showBackButton: showBackButton,
          ),
          const SizedBox(height: 16),

          CustomFeatureHeader(
            title: 'Pig Profiles',
            icon: Icons.savings_outlined,
            trailing: Semantics(
              button: true,
              label: 'Add Pig',
              child: IconButton(
                tooltip: 'Add Pig',
                icon: const Icon(Icons.add, size: 28),
                color: isDarkMode ? Colors.white : Colors.black,
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const PigInformationScreen(),
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 5),

          //Wrap the Rest in BlocBuilder so the whole section reacts to the Cubit!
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
                  // Use the filtered list from your Cubit
                  final displayPigs = state.filteredPigs;

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Dropdown & Weight History Row
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // LEFT SIDE: Active/Inactive Dropdown
                          DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: state.currentFilter, // Read from state!
                              icon: Icon(Icons.filter_list, size: 18, color: isDarkMode ? Colors.white : Colors.black87),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: isDarkMode ? Colors.white : Colors.black87,
                              ),
                              items: const [
                                DropdownMenuItem(value: 'Active', child: Text('Current Pigs')),
                                DropdownMenuItem(value: 'Inactive', child: Text('Removed Pigs')),
                              ],
                              onChanged: (value) {
                                if (value != null) {
                                  // Tell Cubit to change the filter!
                                  context.read<PigCubit>().changeFilter(value);
                                }
                              },
                            ),
                          ),

                          // RIGHT SIDE: View Weight History Link Using Global Component
                          CustomTextLink(
                            text: 'View weight history',
                            onPressed: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) => BlocProvider(
                                    create: (context) => WeightHistoryCubit(
                                      pigRepo: context.read<FirebasePigRepo>(), // ✅ shared singleton from tree
                                    ),
                                    child: WeightHistoryScreen(
                                      // Pass ALL pigs to history so it can show everything
                                      availablePigs: state.allPigs,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      //The List of Filtered Pig Cards
                      Expanded(
                        child: displayPigs.isEmpty
                            ? Center(
                          child: Text(
                            state.currentFilter == 'Active'
                                ? 'No active pigs added yet. Click + to add one!'
                                : 'No inactive pigs found.',
                            style: TextStyle(
                              color: isDarkMode ? Colors.white70 : Colors.black54,
                              fontSize: 16,
                            ),
                          ),
                        )
                            : ListView.separated(
                          // Added your 100px padding to clear the BottomNav!
                          padding: const EdgeInsets.only(bottom: 100),
                          itemCount: displayPigs.length,
                          separatorBuilder: (context, index) =>
                          const SizedBox(height: 16),
                          itemBuilder: (context, index) {
                            final pig = displayPigs[index];
                            return PigProfileCard(
                              // Keyed by id so card state (ML results) follows
                              // its pig when the list shifts or is refiltered
                              key: ValueKey(pig.pigId),
                              pig: pig,
                              accentColor: pigAccentColor(index),
                              isDarkMode: isDarkMode,
                            );
                          },
                        ),
                      ),
                    ],
                  );
                }

                // Fallback for PigInitial or any other unhandled state
                return const SizedBox.shrink();
              },
            ),
          ),
        ],
      ),
    );
  }
}