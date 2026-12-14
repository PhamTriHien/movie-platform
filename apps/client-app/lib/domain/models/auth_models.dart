class AuthSession {
  const AuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.userId,
    this.email,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String userId;
  final String? email;

  bool get isExpired =>
      DateTime.now().toUtc().isAfter(expiresAt.subtract(const Duration(seconds: 30)));

  factory AuthSession.fromSupabaseJson(Map<String, dynamic> json) {
    final user = json['user'] as Map<String, dynamic>?;
    final expiresIn = (json['expires_in'] as num?)?.toInt() ?? 3600;
    final expiresAtEpoch = (json['expires_at'] as num?)?.toInt();
    final expiresAt = expiresAtEpoch != null
        ? DateTime.fromMillisecondsSinceEpoch(expiresAtEpoch * 1000, isUtc: true)
        : DateTime.now().toUtc().add(Duration(seconds: expiresIn));

    return AuthSession(
      accessToken: json['access_token'] as String,
      refreshToken: (json['refresh_token'] as String?) ?? '',
      expiresAt: expiresAt,
      userId: (user?['id'] as String?) ?? '',
      email: user?['email'] as String?,
    );
  }
}

class UserProfile {
  const UserProfile({
    required this.id,
    required this.role,
    this.email,
    this.displayName,
    this.avatarUrl,
  });

  final String id;
  final String? email;
  final String? displayName;
  final String? avatarUrl;
  final String role;

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'] as String,
      email: json['email'] as String?,
      displayName: json['displayName'] as String?,
      avatarUrl: json['avatarUrl'] as String?,
      role: json['role'] as String,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'email': email,
        'displayName': displayName,
        'avatarUrl': avatarUrl,
        'role': role,
      };
}

class UserDevice {
  const UserDevice({
    required this.id,
    required this.deviceFingerprint,
    required this.platform,
    required this.deviceName,
    required this.lastActiveAt,
    this.revokedAt,
  });

  final String id;
  final String deviceFingerprint;
  final String platform;
  final String deviceName;
  final DateTime lastActiveAt;
  final DateTime? revokedAt;

  bool get isRevoked => revokedAt != null;

  factory UserDevice.fromJson(Map<String, dynamic> json) {
    return UserDevice(
      id: json['id'] as String,
      deviceFingerprint: json['deviceFingerprint'] as String,
      platform: json['platform'] as String,
      deviceName: json['deviceName'] as String,
      lastActiveAt: DateTime.parse(json['lastActiveAt'] as String),
      revokedAt: json['revokedAt'] != null
          ? DateTime.parse(json['revokedAt'] as String)
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'deviceFingerprint': deviceFingerprint,
        'platform': platform,
        'deviceName': deviceName,
        'lastActiveAt': lastActiveAt.toIso8601String(),
        'revokedAt': revokedAt?.toIso8601String(),
      };
}
