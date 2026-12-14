import 'package:flutter/foundation.dart';

import '../models/auth_models.dart';

abstract class AuthSessionPort implements Listenable {
  AuthSession? get currentSession;
  bool get isSignedIn;
  String? get currentEmail;
  String? get currentUserId;
  String get apiBaseUrl;
  bool get pendingPasswordRecovery;

  Future<void> initialize();
  Future<void> reloadFromStorage();
  void clearPendingPasswordRecovery();
  Future<String> getOrCreateDeviceFingerprint();
  String getPlatformName();
  String getDeviceName();
  Future<String?> getValidAccessToken();
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  });
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  });
  Future<void> resendConfirmationEmail(String email);
  Future<void> signOut();
  Future<void> deleteAccount();
  Future<void> sendPasswordResetEmail(String email);
  Future<void> updatePassword(String newPassword);
  Future<Set<String>> fetchEnabledOAuthProviders({bool forceRefresh = false});
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo});
  Future<AuthSession> completeOAuthCallback(Uri callbackUri);
  Future<void> updateApiBaseUrl(String url);
}
