import 'package:customer/utils/DarkThemePreference.dart';
import 'package:flutter/foundation.dart';

class DarkThemeProvider with ChangeNotifier {
  DarkThemePreference darkThemePreference = DarkThemePreference();
  int _darkTheme = 1; // Default to Light mode

  int get darkTheme => _darkTheme;

  // The theme is fixed to Light. Notifying on every call (main.dart calls this
  // on each app lifecycle change) rebuilt every screen in the stack and re-ran
  // the Firestore reads created inside their build methods.
  set darkTheme(int value) {
    const int lightMode = 1;
    if (_darkTheme == lightMode) return;
    _darkTheme = lightMode;
    darkThemePreference.setDarkTheme(lightMode);
    notifyListeners();
  }

  bool getThem() {
    // Always return false for Light mode (white and green theme)
    return false;
  }

  bool getSystemThem() {
    // Always return false for Light mode
    return false;
  }
}
