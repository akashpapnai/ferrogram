import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/services/mcp_server_service.dart';

void main() {
  const token = 'ferrogram-test-token-123456789012345678901234';
  final now = DateTime.utc(2026, 1, 1);
  final file = DriveItem(
    id: 'file-1',
    name: 'report.txt',
    type: DriveItemType.file,
    size: 12,
    mimeType: 'text/plain',
    createdAt: now,
    updatedAt: now,
  );

  group('McpServerService', () {
    late McpServerService server;
    late McpClient client;
    var canAccessDrive = true;

    setUp(() async {
      canAccessDrive = true;
      server = McpServerService(
        port: 0,
        searchFiles: (query, limit) async => [file].take(limit).toList(),
        listFolder: (folderId, limit) async => [file].take(limit).toList(),
        getFileMetadata: (fileId) async => fileId == file.id ? file : null,
        canAccessDrive: () => canAccessDrive,
      );
      await server.start(token);
      client = McpClient(
        const Implementation(name: 'test-client', version: '1'),
      );
      await client.connect(
        StreamableHttpClientTransport(
          Uri.parse(server.endpoint),
          opts: const StreamableHttpClientTransportOptions(
            requestInit: {
              'headers': {'Authorization': 'Bearer $token'},
            },
          ),
        ),
      );
    });

    tearDown(() async {
      await client.close();
      await server.stop();
    });

    test('exposes read-only tools and returns file metadata', () async {
      final tools = await client.listTools();
      expect(
        tools.tools.map((tool) => tool.name),
        containsAll(['search_files', 'list_folder', 'get_file_metadata']),
      );

      final result = await client.callTool(
        CallToolRequest(
          name: 'search_files',
          arguments: {'query': 'report', 'limit': 1},
        ),
      );
      final text = (result.content.single as TextContent).text;
      final metadata = (jsonDecode(text) as List).single as Map;
      expect(metadata['id'], file.id);
      expect(metadata['name'], file.name);
      expect(metadata.containsKey('chunks'), isFalse);
    });

    test('denies MCP requests while the drive is locked', () async {
      canAccessDrive = false;
      await expectLater(
        client.callTool(
          CallToolRequest(name: 'list_folder', arguments: const {}),
        ),
        throwsA(anything),
      );
    });

    test('rejects clients without the bearer token', () async {
      final httpClient = HttpClient();
      try {
        final request = await httpClient.postUrl(Uri.parse(server.endpoint));
        request.headers
          ..set(HttpHeaders.authorizationHeader, 'Bearer invalid-token')
          ..contentType = ContentType.json;
        request.write('{"jsonrpc":"2.0","id":1,"method":"server/discover"}');
        final response = await request.close();
        await response.drain<void>();
        expect(response.statusCode, HttpStatus.forbidden);
      } finally {
        httpClient.close(force: true);
      }
    });

    test(
      'rejects the old bearer token after the server is restarted',
      () async {
        await client.close();
        await server.stop();
        const replacementToken =
            'ferrogram-replacement-token-1234567890123456789';
        await server.start(replacementToken);

        final httpClient = HttpClient();
        try {
          final request = await httpClient.postUrl(Uri.parse(server.endpoint));
          request.headers
            ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
            ..contentType = ContentType.json;
          request.write('{"jsonrpc":"2.0","id":1,"method":"server/discover"}');
          final response = await request.close();
          await response.drain<void>();
          expect(response.statusCode, HttpStatus.forbidden);
        } finally {
          httpClient.close(force: true);
        }

        final replacementClient = McpClient(
          const Implementation(name: 'replacement-client', version: '1'),
        );
        addTearDown(replacementClient.close);
        await replacementClient.connect(
          StreamableHttpClientTransport(
            Uri.parse(server.endpoint),
            opts: const StreamableHttpClientTransportOptions(
              requestInit: {
                'headers': {'Authorization': 'Bearer $replacementToken'},
              },
            ),
          ),
        );
        expect((await replacementClient.listTools()).tools, isNotEmpty);
      },
    );
  });
}
