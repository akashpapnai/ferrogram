part of 'drive_controller.dart';

enum AuthStep { credentials, phone, code, password, channelSelect, ready }

enum DuplicateResolution { overwrite, rename, skip }

typedef DuplicateConflictResolver = Future<DuplicateResolution> Function(
  DriveItem existing,
  String suggestedName,
  String targetFolderName,
);

class BreadcrumbEntry {
  const BreadcrumbEntry({required this.id, required this.name});
  final String? id;
  final String name;
}
