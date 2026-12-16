import 'package:flutter/foundation.dart';

class UserActivityBus extends ChangeNotifier {
  int _watchProgressVersion = 0;
  int _watchlistVersion = 0;
  int _searchHistoryVersion = 0;
  int _entitlementVersion = 0;
  int _notificationsVersion = 0;

  int get watchProgressVersion => _watchProgressVersion;
  int get watchlistVersion => _watchlistVersion;
  int get searchHistoryVersion => _searchHistoryVersion;
  int get entitlementVersion => _entitlementVersion;
  int get notificationsVersion => _notificationsVersion;

  void notifyWatchProgressChanged() {
    _watchProgressVersion += 1;
    notifyListeners();
  }

  void notifyWatchlistChanged() {
    _watchlistVersion += 1;
    notifyListeners();
  }

  void notifySearchHistoryChanged() {
    _searchHistoryVersion += 1;
    notifyListeners();
  }

  void notifyEntitlementChanged() {
    _entitlementVersion += 1;
    notifyListeners();
  }

  void notifyNotificationsChanged() {
    _notificationsVersion += 1;
    notifyListeners();
  }

  void notifyAllSynced() {
    _watchProgressVersion += 1;
    _watchlistVersion += 1;
    _searchHistoryVersion += 1;
    _entitlementVersion += 1;
    _notificationsVersion += 1;
    notifyListeners();
  }
}
