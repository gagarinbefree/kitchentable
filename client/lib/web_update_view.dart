import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'activity_bar.dart';

class WebUpdateView extends StatefulWidget {
  const WebUpdateView({
    required this.installed,
    required this.checkVersion,
    required this.apply,
    this.available,
    super.key,
  });
  final String installed;
  final Future<String?> Function() checkVersion;
  final VoidCallback apply;
  final String? available;
  @override
  State<WebUpdateView> createState() => _WebUpdateViewState();
}

class _WebUpdateViewState extends State<WebUpdateView> {
  late Future<String?> check = widget.available != null
      ? Future.value(widget.available)
      : widget.checkVersion();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.strings.updates)),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(context.strings.installedVersion(widget.installed)),
              const SizedBox(height: 16),
              FutureBuilder<String?>(
                future: check,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const ActivityBar();
                  }
                  if (snapshot.hasError) {
                    return Column(
                      children: [
                        Text(
                          context
                              .strings
                              .couldNotCheckForUpdatesCheckYourConnectionDetail,
                        ),
                        OutlinedButton(
                          onPressed: () =>
                              setState(() => check = widget.checkVersion()),
                          child: Text(context.strings.labelRetry),
                        ),
                      ],
                    );
                  }
                  if (snapshot.data == null) {
                    return Text(context.strings.youHaveTheLatestVersion);
                  }
                  return Column(
                    children: [
                      Text(context.strings.availableVersion(snapshot.data!)),
                      FilledButton(
                        onPressed: widget.apply,
                        child: Text(context.strings.update),
                      ),
                    ],
                  );
                },
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(context.strings.cancel),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
