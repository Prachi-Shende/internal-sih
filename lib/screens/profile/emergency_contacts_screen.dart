import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/app_state.dart';

class EmergencyContactsScreen extends StatefulWidget {
  const EmergencyContactsScreen({super.key});

  @override
  State<EmergencyContactsScreen> createState() =>
      _EmergencyContactsScreenState();
}

class _EmergencyContactsScreenState extends State<EmergencyContactsScreen> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _phone;

  @override
  void initState() {
    super.initState();
    _phone = TextEditingController(
      text: context.read<AppState>().emergencyPhone,
    );
  }

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    try {
      await context.read<AppState>().saveEmergencyPhone(_phone.text.trim());
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the contact.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Trusted contact')),
    body: Form(
      key: _form,
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Save one number for the SMS composer in Safety Assist. You review and send each message from your phone.',
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Phone number',
              hintText: '+91 00000 00000',
            ),
            validator: (text) {
              final normalized = (text ?? '').replaceAll(RegExp(r'[ ()-]'), '');
              return normalized.isEmpty ||
                      RegExp(r'^\+?[0-9]{7,15}$').hasMatch(normalized)
                  ? null
                  : 'Enter a phone number or clear this field to remove it.';
            },
          ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _save, child: const Text('Save contact')),
        ],
      ),
    ),
  );
}
