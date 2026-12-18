// Meshkeep: add or edit a planned depot. Adding first says what a depot runs
// on, with links to the depot guide and the firmware releases, and offers to
// paste an invite mkhost updated. Depot IDs are never typed: they come from
// provisioning or from that invite.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../provision/frames.dart' show hex, parseAreaPath, maxAreaPaths;
import 'organiser_text.dart';
import 'plan.dart';
import 'visit/area_path_editor.dart';

final Uri depotGuideUrl = Uri.parse(
  'https://meshkeep.github.io/guides/depot.html',
);
final Uri firmwareReleasesUrl = Uri.parse(
  'https://github.com/meshkeep/meshkeep-firmware/releases',
);

/// Opens a web page outside the app.
typedef OpenLink = Future<void> Function(Uri uri);

Future<void> openExternalLink(Uri uri) async {
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// What [DepotScreen] returns when saved.
class DepotEdit {
  const DepotEdit(this.label, this.paths, this.notes);

  final String label;
  final List<Uint8List> paths;
  final String notes;
}

/// What [DepotScreen] returns when the organiser chose to paste an invite
/// from mkhost instead.
class DepotPaste {
  const DepotPaste();
}

class DepotScreen extends StatefulWidget {
  const DepotScreen({
    super.key,
    this.existing,
    this.choices = const [],
    this.openLink = openExternalLink,
  });

  /// Null adds a depot.
  final PlannedDepot? existing;
  final List<RepeaterChoice> choices;
  final OpenLink openLink;

  @override
  State<DepotScreen> createState() => _DepotScreenState();
}

class _DepotScreenState extends State<DepotScreen> {
  late final TextEditingController _label;
  late final TextEditingController _paths;
  late final TextEditingController _notes;
  String? _labelError;
  String? _pathError;

  bool get _adding => widget.existing == null;

  @override
  void initState() {
    super.initState();
    final d = widget.existing;
    _label = TextEditingController(text: d?.label ?? '');
    _paths = TextEditingController(
      text: d?.areaPaths.map(hex).join('\n') ?? '',
    );
    _notes = TextEditingController(text: d?.notes ?? '');
  }

  @override
  void dispose() {
    _label.dispose();
    _paths.dispose();
    _notes.dispose();
    super.dispose();
  }

  void _save() {
    final labelOk = labelFits(_label.text);
    final paths = <Uint8List>[];
    String? pathError;
    for (final line in _paths.text.split('\n')) {
      if (line.trim().isEmpty) continue;
      final p = parseAreaPath(line);
      if (p == null) {
        pathError = OrgText.badPath;
        break;
      }
      paths.add(p);
    }
    if (pathError == null && paths.length > maxAreaPaths) {
      pathError = OrgText.tooManyPaths;
    }
    setState(() {
      _labelError = labelOk ? null : OrgText.needLabel;
      _pathError = pathError;
    });
    if (labelOk && pathError == null) {
      Navigator.pop<Object>(
        context,
        DepotEdit(_label.text.trim(), paths, _notes.text),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(_adding ? OrgText.addDepot : OrgText.editDepotTitle),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              if (_adding) ...[
                Text(OrgText.depotKinds, style: muted),
                const SizedBox(height: 12),
                _Kind(
                  key: const Key('depot-kind-host'),
                  icon: Icons.computer_outlined,
                  title: OrgText.hostTitle,
                  body: OrgText.hostBody,
                  actions: [
                    _LinkButton(
                      key: const Key('depot-guide'),
                      label: OrgText.hostGuide,
                      onPressed: () => widget.openLink(depotGuideUrl),
                    ),
                    TextButton(
                      key: const Key('depot-paste'),
                      onPressed: () =>
                          Navigator.pop<Object>(context, const DepotPaste()),
                      child: const Text(OrgText.hostPaste),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _Kind(
                  key: const Key('depot-kind-firmware'),
                  icon: Icons.cell_tower,
                  title: OrgText.firmwareTitle,
                  body: OrgText.firmwareBody,
                  status: OrgText.firmwareBoards,
                  actions: [
                    _LinkButton(
                      key: const Key('depot-firmware'),
                      label: OrgText.firmwareReleases,
                      onPressed: () => widget.openLink(firmwareReleasesUrl),
                    ),
                  ],
                ),
                const SizedBox(height: 28),
                Text(OrgText.planTitle, style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(OrgText.plannedNote, style: muted),
                const SizedBox(height: 16),
              ],
              TextField(
                key: const Key('depot-label'),
                controller: _label,
                decoration: InputDecoration(
                  labelText: OrgText.label,
                  hintText: OrgText.labelHint,
                  errorText: _labelError,
                ),
              ),
              const SizedBox(height: 16),
              AreaPathField(
                controller: _paths,
                choices: widget.choices,
                error: _pathError,
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('depot-notes'),
                controller: _notes,
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(labelText: OrgText.notes),
              ),
              const SizedBox(height: 24),
              FilledButton(
                key: const Key('depot-save'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                ),
                onPressed: _save,
                child: Text(_adding ? OrgText.addAction : OrgText.save),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One thing a depot can run on.
class _Kind extends StatelessWidget {
  const _Kind({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.status,
  });

  final IconData icon;
  final String title;
  final String body;
  final String? status;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 28, color: scheme.primary),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    body,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (status != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      status!,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  // Buttons sit flush with the text above them.
                  TextButtonTheme(
                    data: TextButtonThemeData(
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(0, 48),
                        tapTargetSize: MaterialTapTargetSize.padded,
                      ),
                    ),
                    child: Wrap(spacing: 24, children: actions),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LinkButton extends StatelessWidget {
  const _LinkButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      iconAlignment: IconAlignment.end,
      padding: EdgeInsets.zero,
      minimumSize: const Size(0, 48),
    ),
    icon: const Icon(Icons.open_in_new, size: 18),
    label: Text(label),
  );
}
