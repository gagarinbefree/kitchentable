import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import 'web_update_view.dart';

const _installedCode = int.fromEnvironment(
  'FLUTTER_BUILD_NUMBER',
  defaultValue: 2000000,
);
const _installedVersion = String.fromEnvironment(
  'FLUTTER_BUILD_NAME',
  defaultValue: '2.0.0',
);

Future<String?> _availableVersion() async {
  final url = Uri.parse(web.document.baseURI)
      .resolve('version.json')
      .replace(
        queryParameters: {
          'check': DateTime.now().millisecondsSinceEpoch.toString(),
        },
      );
  final response = await http.get(url).timeout(const Duration(seconds: 8));
  if (response.statusCode != 200) {
    throw const FormatException('Version unavailable');
  }
  final data = jsonDecode(response.body) as Map<String, dynamic>;
  final code = int.parse(data['build_number'] as String);
  return code > _installedCode ? '${data['version']} (+$code)' : null;
}

Future<void> offerUpdate(BuildContext context, WidgetRef ref) async {
  try {
    final version = await _availableVersion();
    if (version != null &&
        context.mounted &&
        ModalRoute.isCurrentOf(context) == true) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => UpdatePage(available: version)),
      );
    }
  } on Exception {
    // An offline launch can still open settings.
  }
}

class UpdatePage extends StatelessWidget {
  const UpdatePage({this.available, super.key});
  final String? available;
  @override
  Widget build(BuildContext context) => WebUpdateView(
    available: available,
    installed: '$_installedVersion (+$_installedCode)',
    checkVersion: _availableVersion,
    apply: () => web.window.location.reload(),
  );
}
