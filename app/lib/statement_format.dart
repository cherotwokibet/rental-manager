// PDF, Excel or CSV: the choice shown wherever a statement can be downloaded.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'ui/theme.dart';

enum StatementFormat {
  pdf('PDF', Icons.picture_as_pdf_outlined, 'To print, send or keep'),
  xlsx('Excel', Icons.table_chart_outlined, 'Opens in Excel or Google Sheets, with totals'),
  csv('CSV', Icons.data_object_outlined, 'A plain list, for accounting software');

  const StatementFormat(this.label, this.icon, this.use);
  final String label, use;
  final IconData icon;
}

/// The file in a statement function's answer.
({String name, Uint8List bytes, String type}) statementFile(Map<Object?, Object?> data) => (
  name: data['fileName'] as String,
  bytes: base64Decode((data['fileBase64'] ?? data['pdfBase64']) as String),
  type: (data['contentType'] as String?) ?? 'application/pdf',
);

/// PDF | Excel | CSV, with a line on what the chosen one is for.
class StatementFormatPicker extends StatelessWidget {
  const StatementFormatPicker({super.key, required this.value, required this.onChanged});
  final StatementFormat value;
  final ValueChanged<StatementFormat>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('File type', style: t.labelLarge),
        const SizedBox(height: 6),
        SegmentedButton<StatementFormat>(
          showSelectedIcon: false,
          segments: [
            for (final f in StatementFormat.values)
              ButtonSegment(
                value: f,
                icon: Icon(f.icon, size: 18),
                label: Text(f.label, key: Key('stmt-format-${f.name}')),
              ),
          ],
          selected: {value},
          onSelectionChanged: onChanged == null ? null : (s) => onChanged!(s.first),
        ),
        const SizedBox(height: 6),
        Text(value.use, style: t.bodySmall?.copyWith(color: context.brand.textMuted)),
      ],
    );
  }
}

/// A Download button that opens to PDF, Excel and CSV.
class StatementDownloadMenu extends StatelessWidget {
  const StatementDownloadMenu({super.key, required this.onPick, this.busy, this.formats = StatementFormat.values});
  final ValueChanged<StatementFormat> onPick;

  /// The one being made now; the button waits for it.
  final StatementFormat? busy;
  final List<StatementFormat> formats;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return MenuAnchor(
      menuChildren: [
        for (final f in formats)
          MenuItemButton(
            key: Key('download-${f.name}'),
            leadingIcon: Icon(f.icon, size: 20),
            onPressed: () => onPick(f),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(f.label, style: t.titleSmall),
                  Text(f.use, style: t.bodySmall?.copyWith(color: context.brand.textMuted)),
                ],
              ),
            ),
          ),
      ],
      builder: (context, menu, _) => FilledButton.tonalIcon(
        key: const Key('statement-download'),
        onPressed: busy != null ? null : () => menu.isOpen ? menu.close() : menu.open(),
        icon: busy != null
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.download_rounded, size: 18),
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(busy != null ? 'Making the ${busy!.label} file…' : 'Download'),
            if (busy == null) const Icon(Icons.arrow_drop_down, size: 20),
          ],
        ),
      ),
    );
  }
}
