import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../services/format_utils.dart';
import '../services/zip_service.dart';

/// Read-only in-app ZIP archive browser with folder navigation, search,
/// compression summary, safe single-file extract, and safe extract-all.
class ZipPreview extends StatefulWidget {
  const ZipPreview({
    super.key,
    required this.zipFile,
    required this.listing,
    required this.archiveName,
  });

  final File zipFile;
  final ZipListing listing;
  final String archiveName;

  @override
  State<ZipPreview> createState() => _ZipPreviewState();
}

class _ZipPreviewState extends State<ZipPreview> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _currentPrefix = ''; // e.g. "" or "src/components/"
  String _query = '';
  bool _busy = false;

  List<({String label, String fullPath, bool isDir, ZipEntryInfo? entry})>
      _visibleRows() {
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      return widget.listing.entries
          .where((e) => !e.isDirectory && e.name.toLowerCase().contains(q))
          .map(
            (e) => (
              label: e.name,
              fullPath: e.name,
              isDir: false,
              entry: e,
            ),
          )
          .toList();
    }

    final dirs = <String>{};
    final files = <ZipEntryInfo>[];
    for (final e in widget.listing.entries) {
      if (!e.name.startsWith(_currentPrefix)) continue;
      final rest = e.name.substring(_currentPrefix.length);
      if (rest.isEmpty) continue;
      final slashIdx = rest.indexOf('/');
      if (slashIdx != -1) {
        dirs.add(rest.substring(0, slashIdx));
      } else if (!e.isDirectory) {
        files.add(e);
      }
    }

    final sortedDirs = dirs.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final sortedFiles = files..sort((a, b) => a.baseName.toLowerCase().compareTo(b.baseName.toLowerCase()));

    return [
      for (final d in sortedDirs)
        (
          label: d,
          fullPath: '$_currentPrefix$d/',
          isDir: true,
          entry: null,
        ),
      for (final f in sortedFiles)
        (
          label: f.baseName,
          fullPath: f.name,
          isDir: false,
          entry: f,
        ),
    ];
  }

  Future<void> _extractOne(ZipEntryInfo entry) async {
    if (_busy) return;
    final dirUri = await FilePicker.pickDirectory(
      dialogTitle: 'Choose folder to extract "${entry.baseName}"',
    );
    if (dirUri == null || dirUri.scheme != 'file' || !mounted) return;
    final savePath = p.join(dirUri.toFilePath(), entry.baseName);
    setState(() => _busy = true);
    try {
      await ZipService.extractSingleEntry(
        zipFile: widget.zipFile,
        entryName: entry.name,
        destPath: savePath,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Extracted "${entry.baseName}"')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Extract failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _extractAll() async {
    if (_busy) return;
    final dirUri = await FilePicker.pickDirectory(
      dialogTitle: 'Extract "${widget.archiveName}" to folder',
    );
    if (dirUri == null || dirUri.scheme != 'file' || !mounted) return;
    final dirPath = dirUri.toFilePath();
    setState(() => _busy = true);
    try {
      final result = await ZipService.extractAll(
        zipFile: widget.zipFile,
        outputDir: dirPath,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.skipped > 0
                ? 'Extracted ${result.extracted} files (${result.skipped} skipped).'
                : 'Extracted ${result.extracted} files.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Extract all failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final listing = widget.listing;
    final rows = _visibleRows();
    final breadcrumbs = _currentPrefix.isEmpty
        ? const <String>[]
        : _currentPrefix.substring(0, _currentPrefix.length - 1).split('/');

    return Container(
      color: const Color(0xFF0D1117),
      child: Column(
        children: [
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF141923),
              border: Border(
                bottom: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
              ),
            ),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.folder_zip_rounded,
                      color: Color(0xFFD29922),
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${listing.totalEntries} entries · '
                      '${FormatUtils.formatBytes(listing.totalUncompressedBytes)} uncompressed',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.8),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _extractAll,
                  icon: const Icon(Icons.unarchive_outlined, size: 18),
                  label: const Text('Extract all…'),
                ),
              ],
            ),
          ),
          if (listing.truncated)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              color: Colors.amber.withValues(alpha: 0.14),
              child: Text(
                'Showing first ${listing.entries.length} of ${listing.totalEntries} archive entries.',
                style: const TextStyle(color: Colors.amberAccent, fontSize: 12.5),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        TextButton.icon(
                          onPressed: _currentPrefix.isEmpty
                              ? null
                              : () => setState(() => _currentPrefix = ''),
                          icon: const Icon(Icons.home_outlined, size: 16),
                          label: const Text('Archive root'),
                        ),
                        for (var i = 0; i < breadcrumbs.length; i++) ...[
                          const Icon(Icons.chevron_right_rounded,
                              color: Colors.white38, size: 18),
                          TextButton(
                            onPressed: i == breadcrumbs.length - 1
                                ? null
                                : () => setState(() {
                                      _currentPrefix =
                                          '${breadcrumbs.sublist(0, i + 1).join('/')}/';
                                    }),
                            child: Text(breadcrumbs[i]),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 210,
                  child: TextField(
                    controller: _searchCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Filter entries…',
                      hintStyle: TextStyle(
                        color: Colors.white.withValues(alpha: 0.45),
                      ),
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      suffixIcon: _query.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close_rounded, size: 16),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: Colors.white.withValues(alpha: 0.06),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Text(
                      _query.isNotEmpty
                          ? 'No matching entries.'
                          : 'Empty folder.',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    itemCount: rows.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.06),
                    ),
                    itemBuilder: (_, index) {
                      final row = rows[index];
                      final entry = row.entry;
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          row.isDir
                              ? Icons.folder_rounded
                              : FormatUtils.iconForMime(
                                  null,
                                  isFolder: false,
                                  fileName: row.label,
                                ),
                          color: row.isDir
                              ? const Color(0xFFD29922)
                              : FormatUtils.colorForMime(
                                  null,
                                  isFolder: false,
                                  fileName: row.label,
                                  folderColor: const Color(0xFFD29922),
                                ),
                        ),
                        title: Text(
                          row.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white),
                        ),
                        subtitle: entry == null
                            ? null
                            : Text(
                                '${FormatUtils.formatBytes(entry.uncompressedSize)}'
                                '${entry.encrypted ? ' · Password-protected' : ''}',
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.55),
                                  fontSize: 12,
                                ),
                              ),
                        trailing: row.isDir
                            ? const Icon(
                                Icons.chevron_right_rounded,
                                color: Colors.white38,
                              )
                            : IconButton(
                                tooltip: 'Extract file',
                                color: Colors.white70,
                                icon: const Icon(Icons.download_rounded, size: 20),
                                onPressed: (_busy || entry!.encrypted)
                                    ? null
                                    : () => _extractOne(entry),
                              ),
                        onTap: row.isDir
                            ? () => setState(() => _currentPrefix = row.fullPath)
                            : null,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
