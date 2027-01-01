import 'package:flutter/material.dart';

@immutable
class CustomModelImportRequest {
  const CustomModelImportRequest({
    required this.id,
    required this.revision,
    required this.modelUri,
    required this.modelSha256,
    required this.vadUri,
    required this.vadSha256,
  });
  final String id;
  final String revision;
  final Uri modelUri;
  final String modelSha256;
  final Uri vadUri;
  final String vadSha256;
}

Uri? parseCustomModelHttpsUri(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    return null;
  }
  return uri;
}

bool isCustomModelSha256(String value) =>
    RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value.trim());

bool isCustomModelId(String value) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$').hasMatch(value.trim());

Future<CustomModelImportRequest?> showCustomModelImportDialog(
  BuildContext context,
) => showDialog<CustomModelImportRequest>(
  context: context,
  builder: (_) => const _CustomModelImportDialog(),
);

class _CustomModelImportDialog extends StatefulWidget {
  const _CustomModelImportDialog();
  @override
  State<_CustomModelImportDialog> createState() =>
      _CustomModelImportDialogState();
}

class _CustomModelImportDialogState extends State<_CustomModelImportDialog> {
  final _formKey = GlobalKey<FormState>();
  final _id = TextEditingController();
  final _revision = TextEditingController();
  final _modelUrl = TextEditingController();
  final _modelHash = TextEditingController();
  final _vadUrl = TextEditingController();
  final _vadHash = TextEditingController();

  @override
  void dispose() {
    _id.dispose();
    _revision.dispose();
    _modelUrl.dispose();
    _modelHash.dispose();
    _vadUrl.dispose();
    _vadHash.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.of(context).pop(
      CustomModelImportRequest(
        id: _id.text.trim(),
        revision: _revision.text.trim(),
        modelUri: parseCustomModelHttpsUri(_modelUrl.text)!,
        modelSha256: _modelHash.text.trim().toLowerCase(),
        vadUri: parseCustomModelHttpsUri(_vadUrl.text)!,
        vadSha256: _vadHash.text.trim().toLowerCase(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Import a custom recognizer'),
    content: SizedBox(
      width: 480,
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Download starts only after Import. The SDK verifies both '
                'SHA-256 values before installation. Use a source and model '
                'license you are authorized to use. The source server can '
                'observe this device request.',
              ),
              const SizedBox(height: 12),
              _field(
                _id,
                'Stable model ID',
                validator: (v) {
                  if (isCustomModelId(v ?? '')) return null;
                  return 'Enter an ID with 1 to 128 letters, digits, dots, underscores, or hyphens.';
                },
              ),
              _field(
                _revision,
                'Revision',
                validator: (v) => v?.trim().isNotEmpty == true
                    ? null
                    : 'Enter an immutable model revision.',
              ),
              _field(
                _modelUrl,
                'Recognizer HTTPS URL',
                keyboardType: TextInputType.url,
                validator: (v) => parseCustomModelHttpsUri(v ?? '') != null
                    ? null
                    : 'Enter an HTTPS URL without embedded credentials.',
              ),
              _field(
                _modelHash,
                'Recognizer SHA-256',
                validator: (v) => isCustomModelSha256(v ?? '')
                    ? null
                    : 'Enter the 64-character SHA-256 digest.',
              ),
              _field(
                _vadUrl,
                'VAD HTTPS URL',
                keyboardType: TextInputType.url,
                validator: (v) => parseCustomModelHttpsUri(v ?? '') != null
                    ? null
                    : 'Enter an HTTPS URL without embedded credentials.',
              ),
              _field(
                _vadHash,
                'VAD SHA-256',
                validator: (v) => isCustomModelSha256(v ?? '')
                    ? null
                    : 'Enter the 64-character SHA-256 digest.',
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Import')),
    ],
  );

  Widget _field(
    TextEditingController controller,
    String label, {
    TextInputType? keyboardType,
    required String? Function(String?) validator,
  }) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      validator: validator,
    ),
  );
}
