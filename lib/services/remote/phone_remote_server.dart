import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../session/session_input_source.dart';
import '../session/session_models.dart';
import 'lan_discovery_helper.dart';

/// Connection details displayed as a QR code and manual fallback on the PC.
class PhoneRemoteServerInfo {
  const PhoneRemoteServerInfo({
    required this.hosts,
    required this.port,
    required this.token,
  });

  final List<String> hosts;
  final int port;
  final String token;

  String get primaryHost => hosts.isNotEmpty ? hosts.first : '127.0.0.1';

  String pairingUri([String? hostOverride]) {
    final host = hostOverride ?? primaryHost;
    return 'pagelit://remote?host=$host&port=$port&token=$token';
  }
}

/// Local LAN WebSocket server implementing [SessionInputSource] so a mobile
/// Pagelit app on the same Wi-Fi can control the active PC presentation.
class PhoneRemoteServer implements SessionInputSource {
  PhoneRemoteServer._();

  static final PhoneRemoteServer instance = PhoneRemoteServer._();

  static const int preferredPort = 45678;

  @override
  String get id => 'phone_remote';

  @override
  String get displayName => 'Phone Remote';

  final ValueNotifier<PhoneRemoteServerInfo?> serverInfo = ValueNotifier(null);
  final ValueNotifier<int> connectedClients = ValueNotifier(0);
  final ValueNotifier<String?> lastError = ValueNotifier(null);

  HttpServer? _server;
  final Set<WebSocket> _clients = {};
  SessionCommandSink? _sink;
  SessionStateSnapshot? _latestSnapshot;
  String _sessionTitle = '';
  String _hostId = '';
  bool _discoveryActive = false;

  bool get isRunning => _server != null;

  void setSessionTitle(String title) {
    _sessionTitle = title;
    final info = serverInfo.value;
    if (_discoveryActive && info != null) {
      RemoteDiscoveryService.instance.updateAnnouncedSession(
        presentationTitle: _sessionTitle,
        serverPort: info.port,
        token: info.token,
      );
    }
  }

  @override
  void attach(SessionCommandSink onCommand) {
    _sink = onCommand;
  }

  @override
  void detach() {
    _sink = null;
  }

  /// Starts listening on all IPv4 interfaces if not already running.
  Future<PhoneRemoteServerInfo?> start({
    String sessionTitle = '',
    bool enableDiscovery = true,
  }) async {
    if (sessionTitle.isNotEmpty) {
      _sessionTitle = sessionTitle;
    }
    if (_server != null) {
      final existing = serverInfo.value;
      if (existing != null && enableDiscovery && !_discoveryActive) {
        _discoveryActive = true;
        unawaited(
          RemoteDiscoveryService.instance.startAnnouncing(
            hostId: _hostId,
            pcName: _safeHostname(),
            presentationTitle: _sessionTitle,
            serverPort: existing.port,
            token: existing.token,
          ),
        );
      } else if (existing != null && _discoveryActive) {
        RemoteDiscoveryService.instance.updateAnnouncedSession(
          presentationTitle: _sessionTitle,
          serverPort: existing.port,
          token: existing.token,
        );
      }
      return existing;
    }
    lastError.value = null;

    try {
      HttpServer server;
      try {
        server = await HttpServer.bind(
          InternetAddress.anyIPv4,
          preferredPort,
          shared: true,
        );
      } on SocketException {
        server = await HttpServer.bind(
          InternetAddress.anyIPv4,
          0,
          shared: true,
        );
      }

      _server = server;
      final token = _generatePin();
      _hostId = 'pc_${DateTime.now().microsecondsSinceEpoch}';
      final hosts = await _discoverLanIps();
      final info = PhoneRemoteServerInfo(
        hosts: hosts,
        port: server.port,
        token: token,
      );
      serverInfo.value = info;

      server.listen(
        (req) => _handleHttpRequest(req, token),
        onError: (Object err) {
          lastError.value = err.toString();
        },
        onDone: () {
          if (_server == server) {
            _cleanupServerState();
          }
        },
      );

      if (enableDiscovery) {
        _discoveryActive = true;
        unawaited(
          RemoteDiscoveryService.instance.startAnnouncing(
            hostId: _hostId,
            pcName: _safeHostname(),
            presentationTitle: _sessionTitle,
            serverPort: info.port,
            token: info.token,
          ),
        );
      }
      return info;
    } catch (e) {
      lastError.value = e.toString();
      return null;
    }
  }

  /// Pushes the latest [SessionStateSnapshot] to all connected phones.
  void broadcastState(SessionStateSnapshot snapshot) {
    _latestSnapshot = snapshot;
    if (_clients.isEmpty) return;
    final payload = snapshot.toJson();
    for (final ws in List<WebSocket>.from(_clients)) {
      if (ws.readyState == WebSocket.open) {
        try {
          ws.add(payload);
        } catch (_) {}
      }
    }
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    if (_discoveryActive) {
      _discoveryActive = false;
      await RemoteDiscoveryService.instance.stop();
    }
    for (final ws in List<WebSocket>.from(_clients)) {
      try {
        await ws.close();
      } catch (_) {}
    }
    _clients.clear();
    connectedClients.value = 0;
    serverInfo.value = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  @override
  Future<void> dispose() async {
    detach();
    await stop();
  }

  void _cleanupServerState() {
    _server = null;
    _clients.clear();
    connectedClients.value = 0;
    serverInfo.value = null;
  }

  Future<void> _handleHttpRequest(HttpRequest req, String expectedToken) async {
    if (req.uri.path == '/ping') {
      req.response
        ..statusCode = HttpStatus.ok
        ..write('pagelit-remote')
        ..close();
      return;
    }

    if (req.uri.path == '/discover') {
      final info = serverInfo.value;
      final payload = jsonEncode({
        'protocol': RemoteDiscoveryService.protocolTag,
        'id': _hostId,
        'pcName': _safeHostname(),
        'title': _sessionTitle,
        'host': info?.primaryHost ?? '',
        'port': info?.port ?? _server?.port ?? preferredPort,
        'token': expectedToken,
      });
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(payload)
        ..close();
      return;
    }

    if (req.uri.path != '/ws' || !WebSocketTransformer.isUpgradeRequest(req)) {
      req.response
        ..statusCode = HttpStatus.notFound
        ..write('Not found')
        ..close();
      return;
    }

    final token = req.uri.queryParameters['token'] ?? '';
    if (token != expectedToken) {
      req.response
        ..statusCode = HttpStatus.unauthorized
        ..write('Invalid pairing PIN')
        ..close();
      return;
    }

    final ws = await WebSocketTransformer.upgrade(req);
    ws.pingInterval = const Duration(seconds: 10);
    _clients.add(ws);
    connectedClients.value = _clients.length;

    final latest = _latestSnapshot;
    if (latest != null) {
      try {
        ws.add(latest.toJson());
      } catch (_) {}
    }

    ws.listen(
      (dynamic data) {
        if (data is! String) return;
        final cmd = SessionCommand.fromJson(data);
        if (cmd == null) return;
        _sink?.call(_withPhoneSource(cmd));
      },
      onDone: () => _removeClient(ws),
      onError: (_) => _removeClient(ws),
      cancelOnError: true,
    );
  }

  void _removeClient(WebSocket ws) {
    if (_clients.remove(ws)) {
      connectedClients.value = _clients.length;
    }
  }

  static SessionCommand _withPhoneSource(SessionCommand cmd) {
    return switch (cmd) {
      NextStepCommand() => const NextStepCommand(sourceId: 'phone_remote'),
      PrevStepCommand() => const PrevStepCommand(sourceId: 'phone_remote'),
      NextItemCommand() => const NextItemCommand(sourceId: 'phone_remote'),
      PrevItemCommand() => const PrevItemCommand(sourceId: 'phone_remote'),
      JumpToIndexCommand(:final index) =>
        JumpToIndexCommand(index, sourceId: 'phone_remote'),
      ReplayAnimationsCommand() =>
        const ReplayAnimationsCommand(sourceId: 'phone_remote'),
      ToggleBlackoutCommand(:final mode) =>
        ToggleBlackoutCommand(mode, sourceId: 'phone_remote'),
      SetBlackoutCommand(:final mode) =>
        SetBlackoutCommand(mode, sourceId: 'phone_remote'),
      ToggleAutoPlayCommand() =>
        const ToggleAutoPlayCommand(sourceId: 'phone_remote'),
      ToggleTimerPauseCommand() =>
        const ToggleTimerPauseCommand(sourceId: 'phone_remote'),
      ResetTimerCommand() => const ResetTimerCommand(sourceId: 'phone_remote'),
    };
  }

  static String _generatePin() {
    final rng = Random.secure();
    final n = 1000 + rng.nextInt(9000);
    return n.toString();
  }

  static String _safeHostname() {
    try {
      final h = Platform.localHostname.trim();
      if (h.isNotEmpty) return h;
    } catch (_) {}
    return 'Pagelit PC';
  }

  static Future<List<String>> _discoverLanIps() async {
    final filtered = await LanNetworkHelper.getLocalIpAddresses(
      forceRefresh: true,
    );
    if (filtered.isNotEmpty) return filtered;
    return ['127.0.0.1'];
  }
}
