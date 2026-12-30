import 'dart:convert';
import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';

import '../models/drive_item.dart';

class McpServerService {
  McpServerService({
    this.port = defaultPort,
    required this._searchFiles,
    required this._listFolder,
    required this._getFileMetadata,
    required this._canAccessDrive,
  });

  static const int defaultPort = 8765;
  final int port;
  String get endpoint => 'http://127.0.0.1:${_server?.boundPort ?? port}/mcp';

  final Future<List<DriveItem>> Function(String query, int limit) _searchFiles;
  final Future<List<DriveItem>> Function(String? folderId, int limit)
      _listFolder;
  final Future<DriveItem?> Function(String fileId) _getFileMetadata;
  final bool Function() _canAccessDrive;

  StreamableMcpServer? _server;

  bool get isRunning => _server != null;

  Future<void> start(String bearerToken) async {
    if (!Platform.isLinux && !Platform.isMacOS && !Platform.isWindows) {
      throw UnsupportedError('FerroGram MCP is available on desktop only.');
    }
    if (_server != null) return;
    if (bearerToken.length < 32) {
      throw ArgumentError.value(
        bearerToken,
        'bearerToken',
        'MCP access token must be at least 32 characters.',
      );
    }

    final server = StreamableMcpServer(
      host: '127.0.0.1',
      port: port,
      path: '/mcp',
      allowedHosts: const {'127.0.0.1', 'localhost'},
      enableDnsRebindingProtection: true,
      authenticator: (request) {
        final authorization =
            request.headers.value(HttpHeaders.authorizationHeader);
        return _canAccessDrive() && authorization == 'Bearer $bearerToken';
      },
      serverFactory: (_) => _createMcpServer(),
    );
    await server.start();
    _server = server;
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.stop();
  }

  McpServer _createMcpServer() {
    final server = McpServer(
      const Implementation(name: 'ferrogram', version: '1.0.0'),
      options: const McpServerOptions(
        capabilities: ServerCapabilities(
          tools: ServerCapabilitiesTools(),
        ),
      ),
    );

    server.registerTool(
      'search_files',
      description:
          'Search active FerroGram files and folders by name or tag. Returns metadata only.',
      inputSchema: JsonSchema.object(
        properties: {
          'query': JsonSchema.string(
            description: 'Name or tag text to search for.',
          ),
          'limit': JsonSchema.integer(
            description: 'Maximum number of results (1–100).',
            minimum: 1,
            maximum: 100,
            defaultValue: 25,
          ),
        },
        required: ['query'],
      ),
      callback: (args, _) async {
        final rawQuery = args['query'];
        final query = rawQuery is String ? rawQuery.trim() : '';
        if (query.isEmpty) {
          return _toolError('Search query must not be empty.');
        }
        final limit = (args['limit'] as num?)?.toInt() ?? 25;
        final results = await _searchFiles(query, limit);
        return _jsonResult(results.map(_itemMetadata).toList());
      },
    );

    server.registerTool(
      'list_folder',
      description:
          'List direct children of a FerroGram folder, or the drive root when folder_id is omitted. Returns metadata only.',
      inputSchema: JsonSchema.object(
        properties: {
          'folder_id': JsonSchema.string(
            description: 'Folder ID; omit to list the drive root.',
          ),
          'limit': JsonSchema.integer(
            description: 'Maximum number of results (1–100).',
            minimum: 1,
            maximum: 100,
            defaultValue: 50,
          ),
        },
      ),
      callback: (args, _) async {
        final folderId = (args['folder_id'] as String?)?.trim();
        final limit = (args['limit'] as num?)?.toInt() ?? 50;
        final results = await _listFolder(
          folderId == null || folderId.isEmpty ? null : folderId,
          limit,
        );
        return _jsonResult(results.map(_itemMetadata).toList());
      },
    );

    server.registerTool(
      'get_file_metadata',
      description:
          'Get metadata for one active FerroGram file or folder. Does not read file contents.',
      inputSchema: JsonSchema.object(
        properties: {
          'file_id': JsonSchema.string(description: 'FerroGram item ID.'),
        },
        required: ['file_id'],
      ),
      callback: (args, _) async {
        final rawFileId = args['file_id'];
        final fileId = rawFileId is String ? rawFileId.trim() : '';
        if (fileId.isEmpty) {
          return _toolError('File ID must not be empty.');
        }
        final item = await _getFileMetadata(fileId);
        if (item == null) {
          return _toolError('No accessible active item was found.');
        }
        return _jsonResult(_itemMetadata(item));
      },
    );

    return server;
  }

  static Map<String, Object?> _itemMetadata(DriveItem item) => {
        'id': item.id,
        'name': item.name,
        'type': item.type.name,
        'parent_id': item.parentId,
        'size_bytes': item.size,
        'mime_type': item.mimeType,
        'encrypted': item.encrypted,
        'starred': item.starred,
        'tags': item.tags,
        'created_at': item.createdAt.toUtc().toIso8601String(),
        'updated_at': item.updatedAt.toUtc().toIso8601String(),
      };

  static CallToolResult _jsonResult(Object value) => CallToolResult(
        content: [TextContent(text: jsonEncode(value))],
      );

  static CallToolResult _toolError(String message) => CallToolResult(
        isError: true,
        content: [TextContent(text: message)],
      );
}
