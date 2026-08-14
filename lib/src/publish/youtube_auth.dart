import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/logger.dart';
import '../core/retry.dart';

/// Long-lived credentials for one YouTube channel.
class YoutubeTokens {
  YoutubeTokens({
    required this.refreshToken,
    required this.accessToken,
    required this.expiresAt,
  });

  /// Survives restarts; this is the credential worth guarding.
  final String refreshToken;

  final String accessToken;
  final DateTime expiresAt;

  bool get isExpired => DateTime.now().isAfter(
        expiresAt.subtract(const Duration(minutes: 2)),
      );

  Map<String, dynamic> toJson() => {
        'refresh_token': refreshToken,
        'access_token': accessToken,
        'expires_at': expiresAt.toIso8601String(),
      };

  static YoutubeTokens fromJson(Map<String, dynamic> json) => YoutubeTokens(
        refreshToken: json['refresh_token']?.toString() ?? '',
        accessToken: json['access_token']?.toString() ?? '',
        expiresAt:
            DateTime.tryParse(json['expires_at']?.toString() ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0),
      );
}

/// Signs in to a YouTube channel and keeps the session alive.
///
/// Uploading is done on the user's behalf, so an API key is not enough —
/// Google requires OAuth consent given in a browser. This runs the installed
/// application flow: a local server catches the redirect, so nothing has to be
/// copied out of the browser by hand. The out-of-band flow that used to make
/// people paste a code was withdrawn by Google in 2022.
class YoutubeAuth {
  YoutubeAuth({
    required this.clientId,
    required this.clientSecret,
    required this.tokenFile,
    required this.log,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  final String clientId;
  final String clientSecret;

  /// Where the refresh token is stored. Must never be committed.
  final String tokenFile;

  final Logger log;
  final http.Client _http;

  /// Enough to upload, and nothing else. A narrower scope is a smaller
  /// blast radius if the token leaks.
  static const scope = 'https://www.googleapis.com/auth/youtube.upload';

  static const _authEndpoint = 'https://accounts.google.com/o/oauth2/v2/auth';
  static const _tokenEndpoint = 'https://oauth2.googleapis.com/token';

  /// Opens the consent screen and stores the resulting tokens.
  Future<YoutubeTokens> signIn() async {
    _requireCredentials();

    // Port 0 lets the OS pick a free one; the redirect URI is built from it.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://localhost:${server.port}';

    final authUrl = Uri.parse(_authEndpoint).replace(queryParameters: {
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'response_type': 'code',
      'scope': scope,
      // Without these two Google returns no refresh token on repeat sign-ins,
      // and the session would die in an hour.
      'access_type': 'offline',
      'prompt': 'consent',
    });

    log.say('');
    log.say('Opening the Google consent screen. If it does not open, '
        'paste this into a browser:');
    log.say('');
    log.say(authUrl.toString());
    log.say('');
    await Process.run('open', [authUrl.toString()]);

    final code = await _waitForCode(server);
    final tokens = await _exchange(code: code, redirectUri: redirectUri);
    save(tokens);

    log.say('Signed in. Token stored at $tokenFile');
    return tokens;
  }

  /// Waits for Google to redirect back with the authorization code.
  Future<String> _waitForCode(HttpServer server) async {
    final completer = Completer<String>();

    final subscription = server.listen((request) async {
      final code = request.uri.queryParameters['code'];
      final error = request.uri.queryParameters['error'];

      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write(
          '<!doctype html><meta charset="utf-8">'
          '<body style="font:16px system-ui;padding:3rem;max-width:32rem">'
          '<h1 style="font-size:1.25rem">'
          '${code != null ? 'Signed in' : 'Sign-in failed'}</h1>'
          '<p>${code != null ? 'You can close this tab and go back to the '
              'terminal.' : 'Google said: ${error ?? 'unknown error'}'}</p>',
        );
      await request.response.close();

      if (completer.isCompleted) return;
      if (code != null) {
        completer.complete(code);
      } else {
        completer.completeError(
          PermanentFailure('Google refused the sign-in: ${error ?? 'unknown'}'),
        );
      }
    });

    try {
      return await completer.future.timeout(
        const Duration(minutes: 5),
        onTimeout: () => throw PermanentFailure(
          'No response from the browser within 5 minutes.',
        ),
      );
    } finally {
      await subscription.cancel();
      await server.close(force: true);
    }
  }

  Future<YoutubeTokens> _exchange({
    required String code,
    required String redirectUri,
  }) async {
    final response = await _http.post(
      Uri.parse(_tokenEndpoint),
      body: {
        'code': code,
        'client_id': clientId,
        'client_secret': clientSecret,
        'redirect_uri': redirectUri,
        'grant_type': 'authorization_code',
      },
    );

    if (response.statusCode != 200) {
      throw PermanentFailure(
        'Token exchange failed (${response.statusCode}): ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final refresh = json['refresh_token']?.toString();
    if (refresh == null || refresh.isEmpty) {
      throw PermanentFailure(
        'Google returned no refresh token. Revoke this app at '
        'https://myaccount.google.com/permissions and sign in again.',
      );
    }

    return YoutubeTokens(
      refreshToken: refresh,
      accessToken: json['access_token'].toString(),
      expiresAt: DateTime.now()
          .add(Duration(seconds: (json['expires_in'] as num).toInt())),
    );
  }

  /// Returns a usable access token, refreshing it when it has aged out.
  Future<String> accessToken() async {
    final stored = load();
    if (stored == null) {
      throw PermanentFailure(
        'Not signed in to YouTube. Run: '
        'dart run :shorts_factory --youtube-login',
      );
    }
    if (!stored.isExpired) return stored.accessToken;

    _requireCredentials();
    final response = await _http.post(
      Uri.parse(_tokenEndpoint),
      body: {
        'refresh_token': stored.refreshToken,
        'client_id': clientId,
        'client_secret': clientSecret,
        'grant_type': 'refresh_token',
      },
    );

    if (response.statusCode != 200) {
      throw PermanentFailure(
        'Could not refresh the YouTube token (${response.statusCode}): '
        '${response.body}. Sign in again with --youtube-login.',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final refreshed = YoutubeTokens(
      // A refresh response usually omits the refresh token; keep the old one.
      refreshToken: json['refresh_token']?.toString() ?? stored.refreshToken,
      accessToken: json['access_token'].toString(),
      expiresAt: DateTime.now()
          .add(Duration(seconds: (json['expires_in'] as num).toInt())),
    );
    save(refreshed);
    return refreshed.accessToken;
  }

  void _requireCredentials() {
    if (clientId.isEmpty || clientSecret.isEmpty) {
      throw PermanentFailure(
        'Missing GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET in .env. '
        'Create an OAuth client of type "Desktop app" in Google Cloud '
        'Console, enable the YouTube Data API v3, and paste the two values.',
      );
    }
  }

  YoutubeTokens? load() {
    final file = File(tokenFile);
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) return null;
      final tokens = YoutubeTokens.fromJson(decoded);
      return tokens.refreshToken.isEmpty ? null : tokens;
    } on FormatException {
      return null;
    }
  }

  void save(YoutubeTokens tokens) {
    final file = File(tokenFile);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(tokens.toJson()),
    );
    // The refresh token is a standing key to the channel.
    file.setLastModifiedSync(DateTime.now());
  }

  void close() => _http.close();
}
