import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

enum LiveChatPlatform {
  youtube,
  twitch,
  tiktok,
  webWidget,
  unknown,
}

extension LiveChatPlatformLabel on LiveChatPlatform {
  String get label => switch (this) {
        LiveChatPlatform.youtube => 'YOUTUBE LIVE',
        LiveChatPlatform.twitch => 'TWITCH LIVE',
        LiveChatPlatform.tiktok => 'TIKTOK LIVE',
        LiveChatPlatform.webWidget => 'CHAT WIDGET',
        LiveChatPlatform.unknown => 'LIVE LINK',
      };
}

class LiveChatMessage {
  const LiveChatMessage({
    required this.id,
    required this.author,
    required this.text,
    required this.timestamp,
    this.badge,
  });

  final String id;
  final String author;
  final String text;
  final DateTime timestamp;
  final String? badge;
}

/// Real-time Live Chat reader for Live Stage overlay:
/// - **YouTube Live URL**: native public `live_chat` reader (zero API key).
/// - **Twitch URL**: native anonymous read-only IRC WebSocket (`justinfan`).
/// - **Chat Widget URL** (TikFinity TikTok Live chat overlay, StreamElements,
///   Streamlabs, Social Stream Ninja, YouTube Popout): transparent native iOS
///   `WKWebView` overlay (`ar.remote/chat_webview`).
class LiveChatController {
  static const int maxBufferedMessages = 30;

  final List<LiveChatMessage> _messages = <LiveChatMessage>[];
  final Set<String> _seenIds = <String>{};
  final Random _rng = Random();

  LiveChatPlatform _platform = LiveChatPlatform.unknown;
  String? _activeUrl;
  String? _webViewUrl;
  String _status = 'OFFLINE';
  String? _infoNotice;
  bool _connecting = false;
  bool _connected = false;
  int _epoch = 0;

  WebSocket? _twitchSocket;
  StreamSubscription<dynamic>? _twitchSub;
  HttpClient? _httpClient;

  VoidCallback? onUpdated;

  List<LiveChatMessage> get messages => List.unmodifiable(_messages);
  LiveChatPlatform get platform => _platform;
  String? get activeUrl => _activeUrl;
  String? get webViewUrl => _webViewUrl;
  String get status => _status;
  String? get infoNotice => _infoNotice;
  bool get isConnecting => _connecting;
  bool get isConnected => _connected;
  bool get isWebViewMode => _webViewUrl != null && _webViewUrl!.isNotEmpty;
  bool get hasOverlayContent => isWebViewMode || _messages.isNotEmpty || _connected;

  void _notify() => onUpdated?.call();

  static String normalizeUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('@')) {
      return 'https://www.tiktok.com/$trimmed/live';
    }
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return 'https://$trimmed';
    }
    return trimmed;
  }

  static LiveChatPlatform detectPlatform(String raw) {
    final normalized = normalizeUrl(raw);
    if (normalized.isEmpty) return LiveChatPlatform.unknown;
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.host.isEmpty) return LiveChatPlatform.unknown;
    final host = uri.host.toLowerCase();

    if (host.contains('youtube.com') || host == 'youtu.be') {
      if (uri.path.toLowerCase().contains('live_chat')) {
        return LiveChatPlatform.webWidget;
      }
      return LiveChatPlatform.youtube;
    }
    if (host.contains('twitch.tv')) {
      if (uri.path.toLowerCase().contains('/popout/') &&
          uri.path.toLowerCase().contains('/chat')) {
        return LiveChatPlatform.webWidget;
      }
      return LiveChatPlatform.twitch;
    }
    if (host.contains('tiktok.com')) {
      return LiveChatPlatform.tiktok;
    }
    if (uri.scheme == 'https' || uri.scheme == 'http') {
      return LiveChatPlatform.webWidget;
    }
    return LiveChatPlatform.unknown;
  }

  static String? parseYoutubeVideoId(String raw) {
    final uri = Uri.tryParse(normalizeUrl(raw));
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    if (host == 'youtu.be' && uri.pathSegments.isNotEmpty) {
      return uri.pathSegments.first;
    }
    if (host.contains('youtube.com')) {
      final v = uri.queryParameters['v'];
      if (v != null && v.isNotEmpty) return v;
      final segs = uri.pathSegments;
      if (segs.length >= 2 && (segs[0] == 'live' || segs[0] == 'embed' || segs[0] == 'shorts')) {
        return segs[1];
      }
    }
    return null;
  }

  static String? parseTwitchChannel(String raw) {
    final uri = Uri.tryParse(normalizeUrl(raw));
    if (uri == null || !uri.host.toLowerCase().contains('twitch.tv')) {
      return null;
    }
    for (final seg in uri.pathSegments) {
      final clean = seg.trim().toLowerCase();
      if (clean.isNotEmpty && clean != 'popout' && clean != 'chat') {
        return clean;
      }
    }
    return null;
  }

  static String? parseTikTokHandle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('@')) {
      return trimmed.substring(1).split('/').first;
    }
    final uri = Uri.tryParse(normalizeUrl(raw));
    if (uri == null) return null;
    for (final seg in uri.pathSegments) {
      if (seg.startsWith('@') && seg.length > 1) {
        return seg.substring(1);
      }
    }
    return null;
  }

  /// Parse a single Twitch IRCv3 `PRIVMSG` line into a [LiveChatMessage].
  static LiveChatMessage? parseTwitchIrcLine(String line) {
    if (!line.contains(' PRIVMSG #')) return null;
    String? author;
    String? badge;
    String? msgId;

    var rest = line.trim();
    if (rest.startsWith('@')) {
      final spaceIdx = rest.indexOf(' ');
      if (spaceIdx > 1) {
        final tagsRaw = rest.substring(1, spaceIdx);
        for (final pair in tagsRaw.split(';')) {
          final eq = pair.indexOf('=');
          if (eq <= 0) continue;
          final k = pair.substring(0, eq);
          final v = pair.substring(eq + 1);
          if (k == 'display-name' && v.isNotEmpty) author = v;
          if (k == 'id' && v.isNotEmpty) msgId = v;
          if (k == 'badges' && v.contains('broadcaster')) badge = 'HOST';
          if (k == 'badges' && badge == null && v.contains('moderator')) {
            badge = 'MOD';
          }
        }
        rest = rest.substring(spaceIdx + 1);
      }
    }

    if (author == null && rest.startsWith(':')) {
      final excl = rest.indexOf('!');
      if (excl > 1) {
        author = rest.substring(1, excl);
      }
    }
    final privIdx = rest.indexOf(' PRIVMSG #');
    if (privIdx < 0) return null;
    final msgSep = rest.indexOf(' :', privIdx);
    if (msgSep < 0) return null;
    final text = rest.substring(msgSep + 2).trim();
    if (text.isEmpty) return null;

    return LiveChatMessage(
      id: msgId ?? 'tw-${DateTime.now().microsecondsSinceEpoch}-${text.hashCode}',
      author: author ?? 'viewer',
      text: text,
      timestamp: DateTime.now(),
      badge: badge ?? 'TWITCH',
    );
  }

  /// Extract messages & next continuation token from YouTube `get_live_chat` JSON.
  static ({List<LiveChatMessage> messages, String? nextContinuation, int delayMs})
      parseYoutubeChatResponse(Map<String, dynamic> decoded) {
    final out = <LiveChatMessage>[];
    String? nextCont;
    var delayMs = 2000;

    final liveChat = (decoded['continuationContents'] as Map<String, dynamic>?)?[
            'liveChatContinuation'] as Map<String, dynamic>?;
    if (liveChat == null) {
      return (messages: out, nextContinuation: null, delayMs: delayMs);
    }

    final continuations = liveChat['continuations'] as List<dynamic>? ?? const [];
    for (final entry in continuations) {
      if (entry is! Map<String, dynamic>) continue;
      for (final key in const [
        'invalidationContinuationData',
        'timedContinuationData',
        'reloadContinuationData',
      ]) {
        final data = entry[key];
        if (data is Map<String, dynamic> && data['continuation'] is String) {
          nextCont = data['continuation'] as String;
          final rawTimeout = (data['timeoutMs'] as num?)?.toInt();
          if (rawTimeout != null) {
            delayMs = rawTimeout.clamp(1500, 5000);
          }
          break;
        }
      }
      if (nextCont != null) break;
    }

    final actions = liveChat['actions'] as List<dynamic>? ?? const [];
    for (final action in actions) {
      if (action is! Map<String, dynamic>) continue;
      final item = (action['addChatItemAction'] as Map<String, dynamic>?)?['item']
          as Map<String, dynamic>?;
      if (item == null) continue;

      final textRenderer = item['liveChatTextMessageRenderer'] as Map<String, dynamic>?;
      final paidRenderer = item['liveChatPaidMessageRenderer'] as Map<String, dynamic>?;
      final renderer = textRenderer ?? paidRenderer;
      if (renderer == null) continue;

      final id = '${renderer['id'] ?? 'yt-${DateTime.now().microsecondsSinceEpoch}'}';
      final author =
          '${(renderer['authorName'] as Map<String, dynamic>?)?['simpleText'] ?? 'viewer'}';
      final runs = (renderer['message'] as Map<String, dynamic>?)?['runs']
              as List<dynamic>? ??
          const [];
      final buffer = StringBuffer();
      for (final run in runs) {
        if (run is! Map<String, dynamic>) continue;
        if (run['text'] is String) {
          buffer.write(run['text']);
        } else if (run['emoji'] is Map<String, dynamic>) {
          final shortcuts = (run['emoji'] as Map<String, dynamic>)['shortcuts']
              as List<dynamic>?;
          if (shortcuts != null && shortcuts.isNotEmpty) {
            buffer.write(shortcuts.first);
          }
        }
      }
      final msgText = buffer.toString().trim();
      final amount =
          (paidRenderer?['purchaseAmountText'] as Map<String, dynamic>?)?['simpleText']
              as String?;
      if (msgText.isEmpty && amount == null) continue;

      out.add(LiveChatMessage(
        id: id,
        author: author,
        text: msgText.isEmpty ? 'Sent Super Chat!' : msgText,
        timestamp: DateTime.now(),
        badge: amount ?? 'YT',
      ));
    }

    return (messages: out, nextContinuation: nextCont, delayMs: delayMs);
  }

  void _pushMessage(LiveChatMessage msg) {
    if (_seenIds.contains(msg.id)) return;
    _seenIds.add(msg.id);
    if (_seenIds.length > 400) {
      _seenIds.clear();
    }
    _messages.add(msg);
    while (_messages.length > maxBufferedMessages) {
      _messages.removeAt(0);
    }
    _notify();
  }

  void pushTestMessage() {
    const samples = <(String, String, String)>[
      ('budi_gaming', 'Gokil banget gameplay-nya mulus parah!', 'LIVE'),
      ('rina_live', 'Bang coba split-screen sama facecam dong', 'CHAT'),
      ('pro_player99', 'Suara game + mic udah pas banget nih!', 'MOD'),
      ('warga_tiktok', 'Halo bang!! Lagi main apa nih?', 'TOP'),
    ];
    final pick = samples[_messages.length % samples.length];
    _pushMessage(LiveChatMessage(
      id: 'test-${DateTime.now().microsecondsSinceEpoch}',
      author: pick.$1,
      text: pick.$2,
      timestamp: DateTime.now(),
      badge: pick.$3,
    ));
  }

  Future<void> connect(String rawInput, {bool forceWebView = false}) async {
    await disconnect();
    final epoch = ++_epoch;
    final normalized = normalizeUrl(rawInput);
    if (normalized.isEmpty) {
      _status = 'URL KOSONG';
      _infoNotice = 'Tempel link YouTube Live, Twitch, atau Chat Widget URL.';
      _notify();
      return;
    }

    _activeUrl = normalized;
    _platform = detectPlatform(normalized);
    _infoNotice = null;

    if (forceWebView || _platform == LiveChatPlatform.webWidget) {
      _webViewUrl = normalized;
      _connected = true;
      _connecting = false;
      _status = 'WIDGET LIVE';
      _infoNotice =
          'Menampilkan overlay chat transparan (TikFinity / StreamElements / Widget URL).';
      _notify();
      return;
    }

    switch (_platform) {
      case LiveChatPlatform.youtube:
        await _connectYouTube(normalized, epoch);
      case LiveChatPlatform.twitch:
        await _connectTwitch(normalized, epoch);
      case LiveChatPlatform.tiktok:
        final handle = parseTikTokHandle(rawInput) ?? 'username';
        _connecting = false;
        _connected = false;
        _status = 'TIKTOK WIDGET';
        _infoNotice =
            'TikTok membatasi baca chat langsung tanpa sign-server. Untuk overlay komentar TikTok Live transparan & anti-blokir, tempel Chat Widget URL dari TikFinity (tikfinity.zerody.one untuk @$handle), atau tekan BUKA WEBVIEW di bawah.';
        _notify();
      case LiveChatPlatform.webWidget:
      case LiveChatPlatform.unknown:
        _status = 'URL TIDAK VALID';
        _infoNotice = 'Gunakan link https:// YouTube Live, Twitch, atau Chat Widget.';
        _notify();
    }
  }

  Future<void> _connectTwitch(String url, int epoch) async {
    final channel = parseTwitchChannel(url);
    if (channel == null) {
      _status = 'CHANNEL INVALID';
      _infoNotice = 'Format link Twitch: https://twitch.tv/nama_channel';
      _notify();
      return;
    }

    _connecting = true;
    _status = 'CONNECTING TWITCH...';
    _notify();

    try {
      final ws = await WebSocket.connect('wss://irc-ws.chat.twitch.tv:443')
          .timeout(const Duration(seconds: 8));
      if (epoch != _epoch) {
        await ws.close();
        return;
      }
      _twitchSocket = ws;
      final nick = 'justinfan${10000 + _rng.nextInt(89999)}';
      ws.add('CAP REQ :twitch.tv/tags');
      ws.add('PASS SCHMOOPIIE');
      ws.add('NICK $nick');
      ws.add('JOIN #$channel');

      _connecting = false;
      _connected = true;
      _status = 'TWITCH #$channel';
      _notify();

      _twitchSub = ws.listen(
        (dynamic data) {
          if (epoch != _epoch) return;
          final raw = '$data';
          for (final line in raw.split('\r\n')) {
            if (line.startsWith('PING')) {
              ws.add(line.replaceFirst('PING', 'PONG'));
              continue;
            }
            final parsed = parseTwitchIrcLine(line);
            if (parsed != null) {
              _pushMessage(parsed);
            }
          }
        },
        onError: (Object err) {
          if (epoch != _epoch) return;
          _connected = false;
          _status = 'TWITCH ERROR';
          _infoNotice = '$err';
          _notify();
        },
        onDone: () {
          if (epoch != _epoch) return;
          _connected = false;
          _status = 'DISCONNECTED';
          _notify();
        },
      );
    } catch (err) {
      if (epoch != _epoch) return;
      _connecting = false;
      _connected = false;
      _status = 'TWITCH FAILED';
      _infoNotice = 'Gagal konek Twitch chat: $err';
      _notify();
    }
  }

  Future<void> _connectYouTube(String url, int epoch) async {
    final videoId = parseYoutubeVideoId(url);
    if (videoId == null) {
      _status = 'LINK YT INVALID';
      _infoNotice =
          'Format link YouTube Live: youtube.com/live/ID atau youtube.com/watch?v=ID';
      _notify();
      return;
    }

    _connecting = true;
    _status = 'CONNECTING YT...';
    _notify();

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    _httpClient = client;

    try {
      final watchUri = Uri.parse('https://www.youtube.com/watch?v=$videoId');
      final req = await client.getUrl(watchUri);
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      );
      req.headers.set(HttpHeaders.acceptLanguageHeader, 'en-US,en;q=0.9');
      final resp = await req.close();
      final html = await resp.transform(utf8.decoder).join();
      if (epoch != _epoch) return;

      final apiKeyMatch =
          RegExp(r'"INNERTUBE_API_KEY"\s*:\s*"([^"]+)"').firstMatch(html);
      final clientVerMatch =
          RegExp(r'"INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)"').firstMatch(html);
      final contMatch = RegExp(
        r'"(?:invalidationContinuationData|timedContinuationData|reloadContinuationData)"\s*:\s*\{[^}]*"continuation"\s*:\s*"([^"]+)"',
      ).firstMatch(html);

      final apiKey = apiKeyMatch?.group(1);
      var continuation = contMatch?.group(1);
      final clientVersion = clientVerMatch?.group(1) ?? '2.20250101.00.00';

      if (apiKey == null || continuation == null) {
        _connecting = false;
        _connected = false;
        _status = 'CHAT TIDAK DITEMUKAN';
        _infoNotice =
            'Live chat YouTube belum aktif atau stream sudah berakhir. Pastikan link adalah YouTube Live yang sedang berlangsung.';
        _notify();
        return;
      }

      _connecting = false;
      _connected = true;
      _status = 'YOUTUBE LIVE';
      _notify();

      // Background polling loop using YouTube's server-guided timeoutMs.
      unawaited(Future<void>(() async {
        final endpoint = Uri.parse(
          'https://www.youtube.com/youtubei/v1/live_chat/get_live_chat?key=$apiKey',
        );
        while (epoch == _epoch && continuation != null) {
          try {
            final post = await client.postUrl(endpoint);
            post.headers.contentType = ContentType.json;
            post.headers.set(
              HttpHeaders.userAgentHeader,
              'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36',
            );
            post.write(jsonEncode(<String, dynamic>{
              'context': <String, dynamic>{
                'client': <String, dynamic>{
                  'clientName': 'WEB',
                  'clientVersion': clientVersion,
                },
              },
              'continuation': continuation,
            }));
            final res = await post.close();
            final body = await res.transform(utf8.decoder).join();
            if (epoch != _epoch) break;
            final decoded = jsonDecode(body) as Map<String, dynamic>;
            final parsed = parseYoutubeChatResponse(decoded);
            for (final msg in parsed.messages) {
              _pushMessage(msg);
            }
            continuation = parsed.nextContinuation;
            await Future<void>.delayed(Duration(milliseconds: parsed.delayMs));
          } catch (err) {
            if (epoch != _epoch) break;
            debugPrint('[LiveChat] YouTube poll error: $err');
            await Future<void>.delayed(const Duration(seconds: 3));
          }
        }
        if (epoch == _epoch) {
          _connected = false;
          _status = 'LIVE ENDED';
          _notify();
        }
      }));
    } catch (err) {
      if (epoch != _epoch) return;
      _connecting = false;
      _connected = false;
      _status = 'YT CONNECT ERR';
      _infoNotice = 'Gagal membuka YouTube Live: $err';
      _notify();
    }
  }

  Future<void> disconnect() async {
    _epoch += 1;
    _connecting = false;
    _connected = false;
    _webViewUrl = null;
    _status = 'OFFLINE';
    _infoNotice = null;
    await _twitchSub?.cancel();
    _twitchSub = null;
    await _twitchSocket?.close();
    _twitchSocket = null;
    _httpClient?.close(force: true);
    _httpClient = null;
    _notify();
  }

  void clearMessages() {
    _messages.clear();
    _seenIds.clear();
    _notify();
  }

  Future<void> dispose() async {
    onUpdated = null;
    await disconnect();
  }
}
