import 'package:material_ui/material_ui.dart';
import '../../../../core/widgets/button.dart';
import '../../../../core/widgets/textfield.dart';


class UpdatePigWeightDialog extends StatefulWidget {
  final String pigLabel;
  final double currentWeight;
  final Color accentColor;


  const UpdatePigWeightDialog({
    super.key,
    required this.pigLabel,
    required this.currentWeight,
    required this.accentColor,
  });


  @override
  State<UpdatePigWeightDialog> createState() => _UpdatePigWeightDialogState();
}




class _UpdatePigWeightDialogState extends State<UpdatePigWeightDialog> {
  final _controller = TextEditingController();
  final _formKey = GlobalKey<FormState>();


  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }


  void _submit() {
    if (_formKey.currentState!.validate()) {
      Navigator.of(context).pop(double.parse(_controller.text));
    }
  }


  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Left accent stripe
              Container(width: 10, color: widget.accentColor),


              // Dialog content
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 16, 20),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Title row with X button
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Update weight',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            GestureDetector(
                              onTap: () => Navigator.of(context).pop(),
                              child: const Icon(Icons.close, size: 20),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),


                        // Pig label
                        Text(
                          widget.pigLabel,
                          style: const TextStyle(fontSize: 14),
                        ),
                        const SizedBox(height: 10),


                        // Current weight
                        Text(
                          'Current weight: ${widget.currentWeight == 0.0 ? '' : '${widget.currentWeight} kg'}',
                          style: const TextStyle(fontSize: 14),
                        ),
                        const SizedBox(height: 10),


                        // Updated weight label
                        const Text(
                          'Updated weight:',
                          style: TextStyle(fontSize: 14),
                        ),
                        const SizedBox(height: 6),


                        // Text input
                        CustomTextField(
                          keyboardType: TextInputType.number,
                          controller: _controller,
                          border: 10,
                          validator: (value) {
                            if (value == null || value.isEmpty) {
                              return 'Required';
                            }

                            final parsed = double.tryParse(value);

                            if (parsed == null) {
                              return 'Invalid number';
                            }

                            if (parsed <= 0) {
                              return 'Weight must be greater than 0';
                            }

                            if (parsed > 400) {
                              return 'Weight cannot exceed 400 kg';
                            }

                            if (parsed == widget.currentWeight) {
                              return 'Weight unchanged';
                            }

                            return null;
                          },
                        ),
                        const SizedBox(height: 20),


                        // Update button (full width, amber)
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: CustomButton(
                            text: 'Update',
                            backgroundColor: Colors.blue,
                            color: Colors.black87,
                            border: 10,
                            onPressed: _submit,
                          ),
                        ),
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