import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:prism_app/core/widgets/button.dart';
import 'package:prism_app/core/widgets/snackbar.dart';

import '../../../../core/widgets/confirmation_box.dart';
import '../../../../core/widgets/dropdown.dart';
import '../../../../core/widgets/error_dialog.dart';
import '../../../../core/widgets/textfield.dart';
import '../../domain/model/app_medicine.dart';
import '../../domain/model/app_medicine_stock.dart';
import '../cubits/medicine_cubit.dart';

// Sentinel value used wherever no expiry date has been set (FIX #9).
const _kNoExpiry = MedicineStock.noExpiry;

class UpdateMedicineDialog extends StatefulWidget {
  final Color accentColor;
  final Medicine medicine;

  const UpdateMedicineDialog({
    super.key,
    required this.medicine,
    this.accentColor = const Color(0xFF002D44),
  });

  @override
  State<UpdateMedicineDialog> createState() => _UpdateMedicineDialogState();
}

class _UpdateMedicineDialogState extends State<UpdateMedicineDialog> {
  bool _isLoading = false;
  static const _fieldPadding =
  EdgeInsets.symmetric(horizontal: 12, vertical: 13);

  final _nameController = TextEditingController();
  final _qtyController = TextEditingController();
  final _expiryController = TextEditingController();
  final _reorderController = TextEditingController();

  String _unitLabel = 'tablet';

  List<MedicineStock> _availableStocks = [];
  MedicineStock? _selectedStock;
  String? _selectedExpiryDate;
  bool _isFetchingStocks = true;

  @override
  void initState() {
    super.initState();
    _nameController.text = widget.medicine.name;
    _reorderController.text =
        widget.medicine.reorderLevel.round().toString();
    _unitLabel = widget.medicine.measurementUnit;
    _fetchStocks();
  }

  String get _amount {
    if (widget.medicine.measurementUnit == 'tablet') return 'Tablet/s:';
    if (widget.medicine.measurementUnit == 'mL') return 'Amount (mL):';
    return 'Amount (g):';
  }

  Future<void> _fetchStocks() async {
    List<MedicineStock> stocks;
    try {
      stocks = await context
          .read<MedicineCubit>()
          .getStocksForMedicine(widget.medicine.medId ?? '');
    } catch (e) {
      if (!mounted) return;
      setState(() => _isFetchingStocks = false);
      CustomErrorDialog.show(
          context: context, message: 'Failed to load stock batches.');
      return;
    }

    if (mounted) {
      setState(() {
        _availableStocks = stocks;
        _isFetchingStocks = false;

        if (stocks.isNotEmpty) {
          _onStockSelected(stocks.last.expiryDate);
        }
      });
    }
  }

  void _onStockSelected(String? expiryDateValue) {
    if (expiryDateValue == null || expiryDateValue == 'No Stock') return;

    final stock = _availableStocks.firstWhere(
          (s) => s.expiryDate == expiryDateValue,
    );

    setState(() {
      _selectedExpiryDate = expiryDateValue;
      _selectedStock = stock;

      // FIX #8: Use toString() instead of .round().toString().
      // The old code silently truncated fractional amounts, e.g. 2.5 mL → "2".
      _qtyController.text = stock.amount.toString();

      // FIX #9: Keep the sentinel value consistent.
      // Previously we stored '' in the text field for no-expiry batches,
      // then _onSave sent '' back to Firestore. This diverged from the
      // 'No Expiry Date Set' sentinel stored in the database and caused
      // updateMedicineAndStock to create a second orphan document instead
      // of merging into the existing no-expiry batch.
      //
      // Now: '' is never written. We always display the human-readable
      // sentinel in the field and always write the same sentinel to Firestore.
      if (stock.expiryDate == _kNoExpiry) {
        _expiryController.text = ''; // display blank so it looks empty to the user
      } else {
        _expiryController.text = stock.expiryDate;
      }
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _qtyController.dispose();
    _expiryController.dispose();
    _reorderController.dispose();
    super.dispose();
  }

  Future<void> _selectDate() async {
    final DateTime now = DateTime.now();
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now,
      lastDate: DateTime(2101),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: ColorScheme.light(
            primary: widget.accentColor,
            onPrimary: Colors.white,
            onSurface: Colors.black,
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() {
        _expiryController.text = '${picked.toLocal()}'.split(' ')[0];
      });
    }
  }

  Future<void> _onSave() async {
    if (_isLoading) return;
    if (_nameController.text.trim().isEmpty) {
      CustomErrorDialog.show(
          context: context, message: 'Please enter a medicine name.');
      return;
    }

    if (_selectedStock == null) {
      CustomErrorDialog.show(
          context: context,
          message: 'No stock batch selected to update.');
      return;
    }

    if (_qtyController.text.trim().isEmpty) {
      CustomErrorDialog.show(
          context: context, message: 'Please enter the stock amount.');
      return;
    }

    final double? parsedQty = double.tryParse(_qtyController.text.trim());
    if (parsedQty == null) {
      CustomErrorDialog.show(
          context: context,
          message: 'Amount must be a valid number.');
      return;
    }

    // 🔹 FIXED: Changed from `<= 0` to `< 0` so users can enter "0"
    if (parsedQty < 0) {
      CustomErrorDialog.show(
          context: context,
          message: 'Amount cannot be negative.');
      return;
    }

    // Re-order level is optional (empty = 0), but must be a number if given
    final reorderText = _reorderController.text.trim();
    final double? parsedReorder =
        reorderText.isEmpty ? 0.0 : double.tryParse(reorderText);
    if (parsedReorder == null) {
      CustomErrorDialog.show(
          context: context,
          message: 'Re-order alert level must be a valid number.');
      return;
    }
    if (parsedReorder < 0) {
      CustomErrorDialog.show(
          context: context,
          message: 'Re-order alert level cannot be negative.');
      return;
    }

    final bool isDeleting = parsedQty == 0;

    // 🔹 UX POLISH: Dynamically turn the dialog into a red "Delete Warning" if they typed 0
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => CustomConfirmDialog(
        title: isDeleting ? 'Delete Stock Batch' : 'Update Item',
        content: isDeleting
            ? 'Setting the amount to 0 will permanently delete this specific batch. Continue?'
            : 'Are you sure you want to update this item?',
        confirmText: isDeleting ? 'Delete' : 'Update',
        cancelText: 'Cancel',
        confirmColor: isDeleting ? Colors.red.shade700 : const Color(0xFF002D44),
      ),
    );

    if (confirmed == true && mounted) {
      final updatedMedicine = widget.medicine.copyWith(
        name: _nameController.text.trim(),
        reorderLevel: parsedReorder,
      );

      final expiryToSave = _expiryController.text.trim().isEmpty
          ? _kNoExpiry
          : _expiryController.text.trim();

      final updatedStock = _selectedStock!.copyWith(
        amount: parsedQty,
        expiryDate: expiryToSave,
      );

      final stockDocId = _selectedStock!.id ?? '';
      final oldStockAmount = _selectedStock!.amount;

      setState(() => _isLoading = true);
      try {
        await context.read<MedicineCubit>().updateMedicineItem(
          medicine: updatedMedicine,
          updatedStock: updatedStock,
          stockDocId: stockDocId,
          oldStockAmount: oldStockAmount,
        );
        if (!mounted) return;
        Navigator.pop(context);
        CustomSnackbar.show(context: context, message: 'Item updated successfully!');
      } catch (e) {
        if (!mounted) return;
        setState(() => _isLoading = false);
        CustomSnackbar.show(
          context: context,
          isError: true,
          message: MedicineCubit.errorMessage(e),
        );
      }
    }
  }

  TextStyle _labelStyle(BuildContext context) {
    return TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: Theme.of(context).textTheme.bodySmall?.color,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool hasStocks = _availableStocks.isNotEmpty;

    final List<String> dropdownItems = hasStocks
        ? _availableStocks.map((s) => s.expiryDate).toList()
        : ['No Stock'];

    final String dropdownValue =
    hasStocks && _selectedExpiryDate != null
        ? _selectedExpiryDate!
        : 'No Stock';

    return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20),
        shape:
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(width: 12, color: widget.accentColor),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(20.0),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment:
                            MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Update Medicine',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w900,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyLarge
                                      ?.color,
                                ),
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.close,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.color,
                                ),
                                onPressed: () => Navigator.pop(context),
                              ),
                            ],
                          ),

                          if (_isFetchingStocks)
                            const Padding(
                              padding:
                              EdgeInsets.symmetric(vertical: 40.0),
                              child: Center(
                                  child: CircularProgressIndicator()),
                            )
                          else ...[
                            CustomTextField(
                              label: 'Medicine Name:',
                              controller: _nameController,
                              border: 8,
                              contentPadding: _fieldPadding,
                            ),

                            const SizedBox(height: 12),

                            Row(
                              crossAxisAlignment:
                              CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  flex: 3,
                                  child: CustomDropdown(
                                    label:
                                    'Select Batch (Expiry Date):',
                                    value: dropdownValue,
                                    border: 8,
                                    enabled: hasStocks,
                                    contentPadding: _fieldPadding,
                                    items: dropdownItems,
                                    onChanged: hasStocks
                                        ? _onStockSelected
                                        : (val) {},
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  flex: 2,
                                  child: Row(
                                    crossAxisAlignment:
                                    CrossAxisAlignment.end,
                                    children: [
                                      Expanded(
                                        child: CustomTextField(
                                          label: 'Re-order:',
                                          controller:
                                          _reorderController,
                                          border: 8,
                                          keyboardType:
                                          TextInputType.number,
                                          contentPadding:
                                          _fieldPadding,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Padding(
                                        padding:
                                        const EdgeInsets.only(
                                            bottom: 14),
                                        child: Text(_unitLabel,
                                            style:
                                            _labelStyle(context)),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),

                            const SizedBox(height: 12),

                            Row(
                              crossAxisAlignment:
                              CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: CustomTextField(
                                    label: _amount,
                                    controller: _qtyController,
                                    border: 8,
                                    enabled: hasStocks,
                                    keyboardType:
                                    TextInputType.number,
                                    contentPadding: _fieldPadding,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: CustomTextField(
                                    label: 'Expiry date:',
                                    controller: _expiryController,
                                    border: 8,
                                    enabled: hasStocks,
                                    readonly: true,
                                    onTap:
                                    hasStocks ? _selectDate : () {},
                                    contentPadding: _fieldPadding,
                                    suffixIcon: IconButton(
                                      icon: const Icon(
                                        Icons
                                            .calendar_month_outlined,
                                        size: 20,
                                      ),
                                      onPressed: hasStocks
                                          ? _selectDate
                                          : null,
                                    ),
                                  ),
                                ),
                              ],
                            ),

                            const SizedBox(height: 20),
                            CustomButton(
                              text: _isLoading
                                  ? 'Updating...'
                                  : 'Update Item',
                              border: 8,
                              backgroundColor:
                              const Color(0xFF2563EB),
                              color: Colors.white,
                              borderColor: false,
                              onPressed: _onSave,
                            ),
                          ],
                        ],
                      ),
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