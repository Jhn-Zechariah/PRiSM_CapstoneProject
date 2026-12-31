import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../pig_management/domain/model/app_pig.dart';
import '../cubits/feeding_record_cubit.dart';
import '../pages/pigfeedcardpopup.dart';
import '../pages/extendedfeedingrecord.dart';

class FeedingCard extends StatelessWidget {
  final AppPig pig;
  final Color color;
  final bool isExpanded;
  final VoidCallback onToggleExpand;

  const FeedingCard({
    super.key,
    required this.pig,
    required this.color,
    required this.isExpanded,
    required this.onToggleExpand,
  });

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDarkMode ? Colors.white : Colors.black87;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(color: Colors.black12, blurRadius: 6, offset: Offset(0, 3)),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 12, color: color),

              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 12, top: 12, bottom: 16, right: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${pig.breed} | ${pig.displayId}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: textColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isExpanded)
                                Tooltip(
                                  message: 'Add Feeding Record',
                                  excludeFromSemantics: true,
                                  child: Semantics(
                                    button: true,
                                    label:
                                        'Add feeding record for ${pig.displayId}',
                                    child: IconButton(
                                      constraints: const BoxConstraints(
                                        minWidth: 44,
                                        minHeight: 44,
                                      ),
                                      padding: EdgeInsets.zero,
                                      icon: Icon(
                                        Icons.add,
                                        size: 26,
                                        color: textColor,
                                      ),
                                      onPressed: () {
                                        final feedingCubit = context
                                            .read<FeedingRecordCubit>();

                                        showDialog(
                                          context: context,
                                          builder: (dialogContext) {
                                            return BlocProvider.value(
                                              value: feedingCubit,
                                              child: PigFeedCardPopUp(
                                                pig: pig, // 🔹 Passing the whole pig object
                                                pigColor: color,
                                              ),
                                            );
                                          },
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              Tooltip(
                                message: isExpanded
                                    ? 'Collapse Feeding Details'
                                    : 'Expand Feeding Details',
                                excludeFromSemantics: true,
                                child: Semantics(
                                  button: true,
                                  label: isExpanded
                                      ? 'Collapse feeding details for ${pig.displayId}'
                                      : 'Expand feeding details for ${pig.displayId}',
                                  child: IconButton(
                                    constraints: const BoxConstraints(
                                      minWidth: 44,
                                      minHeight: 44,
                                    ),
                                    padding: EdgeInsets.zero,
                                    icon: Icon(
                                      isExpanded
                                          ? Icons.keyboard_arrow_up
                                          : Icons.keyboard_arrow_down,
                                      size: 28,
                                      color: textColor,
                                    ),
                                    onPressed: onToggleExpand,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),

                      if (isExpanded) ...[
                        const SizedBox(height: 12),
                        FeedingRecordExpandedPreview(
                          pig: pig,
                          pigColor: color,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
