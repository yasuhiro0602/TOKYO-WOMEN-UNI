import type { CapacitorConfig } from '@capacitor/cli';

// ---------------------------------------------------------------------------
// 東女生のミカタ (Tokyo Woman's Christian University) — Capacitor wrapper.
// Built from ~/workspace/custom-skills/mikata-flight-checklist/SKILL.md
// (2026-12-13), NOT by copying a sibling university's native folder.
//
// appId `com.tokyowomens.mikata` is a PROPOSAL (要確認): it follows the
// series shape (com.<university>.mikata) but has NOT been registered in
// the Apple Developer portal yet. A bundle ID cannot be changed after
// store submission, so confirm before creating the App ID / Services ID
// (com.tokyowomens.mikata.service) / Firebase iOS app.
//
// Theme colour: enji #9B1B30 (current web theme; official HEX unconfirmed,
// see ../RESEARCH-OPEN-ITEMS.md).
// ---------------------------------------------------------------------------
const config: CapacitorConfig = {
  appId: 'com.tokyowomens.mikata',
  appName: '東女生のミカタ',
  webDir: 'www',
  // WebView background = theme colour, so no black/solid flash between
  // the launch illustration and the first web paint.
  backgroundColor: '#9B1B30',
  plugins: {
    // Splash hold: keep the native launch illustration up until the web
    // splash releases it (SplashScreen.hide, fadeOutDuration 0). No
    // minimum display time, no solid-colour frame, no caption text on
    // the launch image (checklist item 11). JS failsafes bound the hold
    // (hide path + 4s timer), so the app always opens.
    SplashScreen: {
      launchAutoHide: false,
      backgroundColor: '#9B1B30',
      showSpinner: false,
    },
    // Native sign-in: the plugin only fetches the provider credential
    // natively; the app finishes sign-in with the Firebase JS SDK
    // (signInWithCredential) so web and native share one auth state.
    // Web side already has initializeAuth + browserLocalPersistence and
    // the native Google/Apple branch (master3 index.html).
    FirebaseAuthentication: {
      skipNativeAuth: true,
      providers: ['google.com', 'apple.com'],
    },
    // CapacitorHttp global patch INTENTIONALLY NOT ENABLED.
    // Enabling it turns on a global fetch/XHR patch that broke Firebase
    // Auth signInWithCredential (Komazawa build 11, Aoyama build 24).
    // iCal import calls the CapacitorHttp plugin API directly
    // (window.Capacitor.Plugins.CapacitorHttp), which needs no config
    // entry. Do not add a CapacitorHttp block here. (LOGIN NEVER-BREAK)
  },
};

export default config;
