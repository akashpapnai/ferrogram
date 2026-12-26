import 'dart:convert';

class StorageChannel {
  const StorageChannel({
    required this.id,
    required this.accessHash,
    required this.title,
    this.username,
    this.isBroadcast = true,
  });

  final int id;
  final int accessHash;
  final String title;
  final String? username;
  final bool isBroadcast;

  bool get isPrivate => username == null || username!.isEmpty;

  Map<String, dynamic> toJson() => {
        'id': id,
        'accessHash': accessHash,
        'title': title,
        'username': username,
        'isBroadcast': isBroadcast,
      };

  factory StorageChannel.fromJson(Map<String, dynamic> json) => StorageChannel(
        id: (json['id'] as num).toInt(),
        accessHash: (json['accessHash'] as num).toInt(),
        title: (json['title'] as String?) ?? '',
        username: json['username'] as String?,
        isBroadcast: (json['isBroadcast'] as bool?) ?? true,
      );
}

class TelegramSessionData {
  const TelegramSessionData({
    required this.apiId,
    required this.apiHash,
    required this.dcId,
    required this.dcIp,
    required this.dcPort,
    this.authKeyJson,
    this.userDisplayName,
    this.userPhone,
    this.channel,
    this.indexMessageId,
  });

  final int apiId;
  final String apiHash;
  final int dcId;
  final String dcIp;
  final int dcPort;
  final String? authKeyJson;
  final String? userDisplayName;
  final String? userPhone;
  final StorageChannel? channel;
  final int? indexMessageId;

  bool get isAuthorized => authKeyJson != null && authKeyJson!.isNotEmpty;
  bool get hasChannel => channel != null;

  TelegramSessionData copyWith({
    int? apiId,
    String? apiHash,
    int? dcId,
    String? dcIp,
    int? dcPort,
    String? authKeyJson,
    bool clearAuthKey = false,
    String? userDisplayName,
    String? userPhone,
    StorageChannel? channel,
    bool clearChannel = false,
    int? indexMessageId,
    bool clearIndexMessageId = false,
  }) {
    return TelegramSessionData(
      apiId: apiId ?? this.apiId,
      apiHash: apiHash ?? this.apiHash,
      dcId: dcId ?? this.dcId,
      dcIp: dcIp ?? this.dcIp,
      dcPort: dcPort ?? this.dcPort,
      authKeyJson: clearAuthKey ? null : (authKeyJson ?? this.authKeyJson),
      userDisplayName: userDisplayName ?? this.userDisplayName,
      userPhone: userPhone ?? this.userPhone,
      channel: clearChannel ? null : (channel ?? this.channel),
      indexMessageId:
          clearIndexMessageId ? null : (indexMessageId ?? this.indexMessageId),
    );
  }

  Map<String, dynamic> toJson() => {
        'apiId': apiId,
        'apiHash': apiHash,
        'dcId': dcId,
        'dcIp': dcIp,
        'dcPort': dcPort,
        'authKeyJson': authKeyJson,
        'userDisplayName': userDisplayName,
        'userPhone': userPhone,
        'channel': channel?.toJson(),
        'indexMessageId': indexMessageId,
      };

  String encode() => jsonEncode(toJson());

  factory TelegramSessionData.decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return TelegramSessionData(
      apiId: (json['apiId'] as num).toInt(),
      apiHash: json['apiHash'] as String,
      dcId: (json['dcId'] as num?)?.toInt() ?? 2,
      dcIp: (json['dcIp'] as String?) ?? '149.154.167.50',
      dcPort: (json['dcPort'] as num?)?.toInt() ?? 443,
      authKeyJson: json['authKeyJson'] as String?,
      userDisplayName: json['userDisplayName'] as String?,
      userPhone: json['userPhone'] as String?,
      channel: json['channel'] is Map<String, dynamic>
          ? StorageChannel.fromJson(json['channel'] as Map<String, dynamic>)
          : null,
      indexMessageId: (json['indexMessageId'] as num?)?.toInt(),
    );
  }
}
